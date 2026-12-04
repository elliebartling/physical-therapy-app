import Foundation
import HealthKit

/// Asks Apple Health for everything Mend's Health features need, in one request.
///
/// Saving sessions needs to write workouts; showing other workouts needs to read them.
/// Asking for one alone after the other was granted could leave saving refused ("Not
/// authorized") until saving was switched off and on again, so every request asks for
/// both of what's turned on, plus whatever the caller is turning on now.
enum HealthAuthorization {
    static let workouts = HKObjectType.workoutType()

    static func request(from store: HKHealthStore, sharing: Bool = false, reading: Bool = false,
                        defaults: UserDefaults = .standard) async throws {
        let wanted = asks(sharing: sharing, reading: reading, preferences: .load(from: defaults))
        guard wanted.share || wanted.read else { return }
        try await store.requestAuthorization(toShare: wanted.share ? [workouts] : [],
                                             read: wanted.read ? [workouts] : [])
    }

    /// What one request asks for: what's being turned on now, plus what already is.
    static func asks(sharing: Bool, reading: Bool, preferences: HealthPreferences) -> (share: Bool, read: Bool) {
        (sharing || preferences.isEnabled, reading || preferences.readsWorkouts)
    }

    static func canSave(in store: HKHealthStore) -> Bool {
        store.authorizationStatus(for: workouts) == .sharingAuthorized
    }

    /// Makes sure Mend may save workouts, asking again if Health says it may not.
    /// Asking again shows nothing once the person has answered; it only brings Health's
    /// answer up to date.
    static func ensureCanSave(in store: HKHealthStore) async throws {
        if canSave(in: store) { return }
        try await request(from: store, sharing: true)
        guard canSave(in: store) else { throw HealthSaveError.notAllowed }
    }
}

enum HealthSaveError: LocalizedError {
    case notAllowed

    var errorDescription: String? {
        switch self {
        case .notAllowed:
            "Mend isn't allowed to save workouts. Allow it in Settings › Privacy & Security › Health › Mend."
        }
    }
}
