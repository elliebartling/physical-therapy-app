import Foundation
import DataKit

/// When a past session ran, as Apple Health should see it.
struct HealthWorkoutTiming: Equatable {
    let start: Date
    let end: Date
    /// Logged afterwards, so the length is the routine's estimate rather than timed.
    let wasLoggedLater: Bool

    var minutes: Int { max(1, Int((end.timeIntervalSince(start) / 60).rounded())) }

    /// A guided session keeps its real start and end (for one ended early, the last exercise
    /// done). A logged one has no timing, so it gets the estimated length of what was done,
    /// ending when it was logged, as logging does. Exercises another workout covered are
    /// left out: that workout is already in Health. Nil when nothing was done.
    static func of(_ session: SessionRecord, exercises: [UUID: Exercise]) -> HealthWorkoutTiming? {
        let done = session.exerciseRecords.filter { $0.status == .completed && $0.coveredBy == nil }
        guard !done.isEmpty else { return nil }
        let timedEnd = session.completedAt ?? done.compactMap(\.completedAt).max()
        if let timedEnd, timedEnd.timeIntervalSince(session.startedAt) >= 30 {
            return HealthWorkoutTiming(start: session.startedAt, end: timedEnd, wasLoggedLater: false)
        }
        let end = session.completedAt ?? session.startedAt
        let minutes = max(1, SessionEstimate.minutes(for: done.compactMap { exercises[$0.exerciseID] }))
        return HealthWorkoutTiming(start: end.addingTimeInterval(-Double(minutes) * 60), end: end,
                                   wasLoggedLater: true)
    }
}
