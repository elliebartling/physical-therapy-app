import Foundation
import os

private let logger = Logger(subsystem: "PTAppCore", category: "health")

/// Saves finished sessions to Apple Health when the person has turned that on.
///
/// The session is already saved in Mend by the time this runs, so a Health
/// failure is logged and otherwise ignored: there's nothing the person can do
/// about it mid-workout. How it went is kept for Settings to show.
@MainActor
public final class HealthRecorder {
    private let store: any WorkoutStore
    private let preferences: @MainActor () -> HealthPreferences
    private let defaults: UserDefaults

    public init(store: any WorkoutStore = HealthKitWorkoutStore(),
                preferences: @escaping @MainActor () -> HealthPreferences = { .load() },
                defaults: UserDefaults = .standard) {
        self.store = store
        self.preferences = preferences
        self.defaults = defaults
    }

    /// Saving to Health is turned on and Health is there to save to.
    public var isOn: Bool { preferences().isEnabled && store.isAvailable }

    /// How the last save went.
    public var lastStatus: HealthSaveStatus? { HealthSaveStatus.load(from: defaults) }

    /// Notes a session that reached Health another way: its workout session.
    public func noteSaved(at end: Date) {
        HealthSaveStatus(date: end, outcome: .saved).save(to: defaults)
    }

    /// Saves one workout. Returns whether it reached Health.
    @discardableResult
    public func record(start: Date, end: Date, wasLoggedLater: Bool) async -> Bool {
        let prefs = preferences()
        guard prefs.isEnabled, store.isAvailable, end > start else { return false }
        let sample = WorkoutSample(kind: prefs.kind, start: start, end: end, wasLoggedLater: wasLoggedLater)
        do {
            try await store.save(sample)
            HealthSaveStatus(date: end, outcome: .saved).save(to: defaults)
            return true
        } catch {
            logger.error("Saving a workout to Health failed: \(String(describing: error), privacy: .public)")
            HealthSaveStatus(date: end, outcome: .failed(error.localizedDescription)).save(to: defaults)
            return false
        }
    }
}
