import Foundation

/// How the last attempt to save a session to Apple Health went, so Settings can say.
///
/// A failed save can't be fixed mid-workout, so it isn't shown then; but without this
/// the only trace would be a log line nobody sees.
public struct HealthSaveStatus: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case saved
        /// Health's own description of what went wrong.
        case failed(String)
    }

    public let date: Date
    public let outcome: Outcome

    public init(date: Date, outcome: Outcome) {
        self.date = date
        self.outcome = outcome
    }

    static let dateKey = "healthLastSaveDate"
    static let errorKey = "healthLastSaveError"

    public static func load(from defaults: UserDefaults = .standard) -> HealthSaveStatus? {
        guard let date = defaults.object(forKey: dateKey) as? Date else { return nil }
        let outcome: Outcome = defaults.string(forKey: errorKey).map(Outcome.failed) ?? .saved
        return HealthSaveStatus(date: date, outcome: outcome)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: Self.dateKey)
        switch outcome {
        case .saved: defaults.removeObject(forKey: Self.errorKey)
        case .failed(let message): defaults.set(message, forKey: Self.errorKey)
        }
    }

    /// A line for under the Health switch, e.g. "Last saved today at 9:14 AM."
    public func summary(now: Date = .now, calendar: Calendar = .current) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            day = "yesterday"
        } else {
            day = "on " + date.formatted(.dateTime.month(.abbreviated).day())
        }
        let time = date.formatted(date: .omitted, time: .shortened)
        switch outcome {
        case .saved:
            return "Last saved \(day) at \(time)."
        case .failed(let message):
            return "The session \(day) at \(time) didn't save to Health: \(message)"
        }
    }
}
