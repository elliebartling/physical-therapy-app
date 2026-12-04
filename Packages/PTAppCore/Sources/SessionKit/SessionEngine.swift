import Foundation
import DataKit

@MainActor
public final class SessionEngine {
    private let routine: Routine
    private let clock: Clock
    /// Exercises left out, e.g. ones another workout already covered today.
    private let skipping: Set<UUID>
    /// What happens between exercises.
    private let transition: SessionTransition
    /// Seconds to change sides before the second side of a timed hold; 0 goes straight on.
    private let sideSwitchSeconds: Int
    /// Seconds of count-in before a timed hold, unless a rest, side switch or timed
    /// transition has just counted down to it; 0 for none.
    private let countInSeconds: Int
    /// The step just finished counted down to what comes next, so a hold needs no count-in.
    private var countedDown = false
    private var exercises: [Exercise] {
        routine.exercises.filter { !skipping.contains($0.id) }.sorted { $0.order < $1.order }
    }

    public let events: AsyncStream<PhaseEvent>
    private let continuation: AsyncStream<PhaseEvent>.Continuation

    private var currentExerciseIndex = 0
    private var currentSetIndex = 0
    private var setCompletion: CheckedContinuation<Void, Never>?
    /// Signals the hold or rest currently being timed to end early.
    private var skipCurrentWait: AsyncStream<Void>.Continuation?

    private var isPaused = false
    private var pauseContinuation: CheckedContinuation<Void, Never>?
    /// Interrupts the hold or rest currently being timed so it stops counting while paused.
    private var pauseCurrentWait: AsyncStream<Void>.Continuation?
    /// A skip pressed while a timed hold or rest is paused; it ends that wait on resume.
    private var skipWhilePaused = false
    private var isTiming = false
    /// Set by `skipCurrentExercise()`; the rest of the current exercise is left out.
    private var skippingExercise = false

    public init(routine: Routine, clock: Clock = SystemClock(), skipping: Set<UUID> = [],
                transition: SessionTransition = .none, sideSwitchSeconds: Int = 0, countInSeconds: Int = 0) {
        self.routine = routine
        self.clock = clock
        self.skipping = skipping
        self.transition = transition
        self.sideSwitchSeconds = max(0, sideSwitchSeconds)
        self.countInSeconds = max(0, countInSeconds)
        var cont: AsyncStream<PhaseEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    public func start() async throws {
        continuation.yield(.sessionStarted)
        for (idx, exercise) in exercises.enumerated() {
            currentExerciseIndex = idx
            continuation.yield(.exerciseStarted(
                exerciseID: exercise.id, index: idx, totalExercises: exercises.count
            ))
            skippingExercise = false
            try await runExercise(exercise)
            continuation.yield(skippingExercise ? .exerciseSkipped(exerciseID: exercise.id)
                                                : .exerciseCompleted(exerciseID: exercise.id))
            if exercises.indices.contains(idx + 1) {
                try await runTransition(to: exercises[idx + 1])
            }
        }
        continuation.yield(.sessionCompleted)
        continuation.finish()
    }

    public func completeCurrentSet() async throws {
        setCompletion?.resume()
        setCompletion = nil
    }

    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        pauseCurrentWait?.yield()
        continuation.yield(.paused)
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        pauseContinuation?.resume(); pauseContinuation = nil
        continuation.yield(.resumed)
    }

    /// Moves to the next step: ends a reps set, a timed hold, or a rest early.
    public func skipCurrentSet() async throws {
        setCompletion?.resume()
        setCompletion = nil
        if isTiming, isPaused { skipWhilePaused = true }
        skipCurrentWait?.yield()
    }

    /// The pause before `next`: a countdown, or a wait for `completeCurrentSet()`. Skippable.
    private func runTransition(to next: Exercise) async throws {
        await Task.yield()
        await awaitIfPaused()
        switch transition {
        case .none:
            return
        case .timed(let seconds):
            continuation.yield(.transition(nextExerciseID: next.id, seconds: seconds))
            try await timedWait(seconds: Double(seconds))
            countedDown = true
        case .manual:
            continuation.yield(.transition(nextExerciseID: next.id, seconds: nil))
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                setCompletion = cont
            }
        }
    }

    /// Leaves out the rest of the current exercise, e.g. an optional one, and moves on.
    public func skipCurrentExercise() async throws {
        skippingExercise = true
        try await skipCurrentSet()
    }

    private enum WaitOutcome: Sendable { case elapsed, skipped, paused }

    /// Times a hold or rest on the clock. Pausing stops the count and resuming carries on
    /// with what was left; `skipCurrentSet()` ends it early. Still throws if the session's
    /// own task is cancelled.
    private func timedWait(seconds: Double) async throws {
        isTiming = true
        defer { isTiming = false; skipWhilePaused = false }
        var remaining = seconds
        while remaining > 0 {
            await awaitIfPaused()
            if skipWhilePaused { return }
            let started = clock.now
            switch try await sleepUntilInterrupted(seconds: remaining) {
            case .elapsed, .skipped: return
            case .paused: remaining -= clock.now.timeIntervalSince(started)
            }
        }
    }

    /// One uninterrupted stretch of a timed wait: ends when the time is up, on a skip or on a pause.
    private func sleepUntilInterrupted(seconds: Double) async throws -> WaitOutcome {
        let (skips, skipSignal) = AsyncStream<Void>.makeStream()
        let (pauses, pauseSignal) = AsyncStream<Void>.makeStream()
        skipCurrentWait = skipSignal
        pauseCurrentWait = pauseSignal
        defer {
            skipCurrentWait = nil
            pauseCurrentWait = nil
            skipSignal.finish()
            pauseSignal.finish()
        }
        let clock = self.clock
        let outcome = try await withThrowingTaskGroup(of: WaitOutcome.self) { group in
            group.addTask { try await clock.sleep(seconds: seconds); return .elapsed }
            group.addTask { for await _ in skips { return .skipped }; return .skipped }
            group.addTask { for await _ in pauses { return .paused }; return .paused }
            let first = try await group.next() ?? .elapsed
            group.cancelAll()
            return first
        }
        try Task.checkCancellation()
        return outcome
    }

    private func awaitIfPaused() async {
        guard isPaused else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            pauseContinuation = cont
        }
    }

    /// An alternating exercise does each set on the left and then the right, so "3 sets"
    /// means three per side; rest comes between full sets. A timed hold gets a pause to
    /// change sides before its second side, and a count-in when nothing counted down to it.
    private func runExercise(_ exercise: Exercise) async throws {
        let totalSets = exercise.target.totalSets
        let sides: [Side] = exercise.side == .alternating ? [.left, .right] : [exercise.side]
        let isTimed = if case .timeSets = exercise.target { true } else { false }
        for setIndex in 0..<totalSets {
            currentSetIndex = setIndex
            for (sideIndex, side) in sides.enumerated() {
                await Task.yield()
                await awaitIfPaused()
                if skippingExercise { return }
                if isTimed, sideIndex > 0, sideSwitchSeconds > 0 {
                    continuation.yield(.switchSides(to: side, seconds: sideSwitchSeconds))
                    try await timedWait(seconds: Double(sideSwitchSeconds))
                    countedDown = true
                    await Task.yield()
                    await awaitIfPaused()
                    if skippingExercise { return }
                }
                if isTimed, !countedDown, countInSeconds > 0 {
                    continuation.yield(.getReady(seconds: countInSeconds))
                    try await timedWait(seconds: Double(countInSeconds))
                    await Task.yield()
                    await awaitIfPaused()
                    if skippingExercise { return }
                }
                countedDown = false
                continuation.yield(.setStarted(setIndex: setIndex, totalSets: totalSets, side: side))
                if sideIndex > 0 {
                    continuation.yield(.sideSwitch(to: side))
                }

                switch exercise.target {
                case .repsSets:
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        setCompletion = cont
                    }
                case .timeSets(let seconds, _):
                    try await timedWait(seconds: Double(seconds))
                }
            }

            await Task.yield()
            await awaitIfPaused()
            if skippingExercise { return }

            let isLastSet = setIndex == totalSets - 1
            if !isLastSet, exercise.restSeconds > 0 {
                continuation.yield(.rest(seconds: exercise.restSeconds))
                try await timedWait(seconds: Double(exercise.restSeconds))
                countedDown = true
            }
        }
    }
}
