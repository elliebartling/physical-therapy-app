import Foundation
import HealthKit
import os

private let logger = Logger(subsystem: "PTAppCore", category: "workout-session")

/// Runs a guided session as an Apple Health workout session, which is what lets iOS
/// keep Mend running, timer and all, when the person switches apps.
///
/// The workout is saved at the end only when saving to Health is on; otherwise it's
/// discarded. Needs permission to record workouts; without it, nothing starts and the
/// session pauses in the background as before.
public final class WorkoutSessionKeeper: NSObject, HKWorkoutSessionDelegate, @unchecked Sendable {
    // HKHealthStore is documented as thread-safe. The session and builder are only
    // touched from `start` and `end`, which the one running session calls in order.
    // The delegate only yields to `ended`, which never changes and is safe from any thread.
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private let ended = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    /// How long to wait for Health to say the session has ended before finishing anyway.
    static let endTimeout: Duration = .seconds(5)

    public override init() {}

    /// Starts the workout session. Returns whether it's running.
    public func start(kind: HealthWorkoutKind) async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let workouts = HKObjectType.workoutType()
        do {
            if store.authorizationStatus(for: workouts) == .notDetermined {
                try await store.requestAuthorization(toShare: [workouts], read: [])
            }
            guard store.authorizationStatus(for: workouts) == .sharingAuthorized else { return false }

            let configuration = HKWorkoutConfiguration()
            configuration.activityType = kind.activityType
            configuration.locationType = .indoor
            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            // No live data source: Mend only asks to save workouts, and collecting heart
            // rate or energy would need permissions it doesn't have.
            let builder = session.associatedWorkoutBuilder()
            session.delegate = self
            let start = Date.now
            session.startActivity(with: start)
            do {
                try await builder.beginCollection(at: start)
            } catch {
                session.end()
                throw error
            }
            self.session = session
            self.builder = builder
            return true
        } catch {
            logger.error("Starting a workout session failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Ends the workout session, saving the workout to Health or throwing it away.
    /// Returns whether the workout was saved.
    public func end(at end: Date, save: Bool) async -> Bool {
        guard let session, let builder else { return false }
        self.session = nil
        self.builder = nil
        session.end()
        // Health wants the session ended before the builder stops collecting.
        if session.state != .ended { await Self.waitForEnd(ended.stream) }
        do {
            try await builder.endCollection(at: end)
            guard save else {
                builder.discardWorkout()
                return false
            }
            _ = try await builder.finishWorkout()
            return true
        } catch {
            logger.error("Ending a workout session failed: \(String(describing: error), privacy: .public)")
            if !save { builder.discardWorkout() }
            return false
        }
    }

    private static func waitForEnd(_ stream: AsyncStream<Void>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in stream { return } }
            group.addTask { try? await Task.sleep(for: endTimeout) }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: HKWorkoutSessionDelegate

    public func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                               from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .ended { ended.continuation.yield() }
    }

    public func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        logger.error("The workout session failed: \(String(describing: error), privacy: .public)")
        ended.continuation.yield()
    }
}
