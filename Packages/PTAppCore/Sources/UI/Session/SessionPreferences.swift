import Foundation

/// Choices about how a guided session feels, set in Settings.
public enum SessionPreferences {
    public static let countdownHapticsKey = "countdownHaptics"
    public static let transitionSecondsKey = "transitionSeconds"
    public static let announceNextKey = "announceNext"
    public static let backgroundKey = "keepsRunningInBackground"
    public static let countdownVoiceKey = "countdownVoice"
    public static let sideSwitchSecondsKey = "sideSwitchSeconds"
    /// Ten seconds to get into position, unless changed.
    public static let defaultTransitionSeconds = 10
    /// Five seconds to change sides, unless changed.
    public static let defaultSideSwitchSeconds = 5
    /// The pauses offered for changing sides; 0 goes straight on.
    public static let sideSwitchChoices = [0, 3, 5, 10, 15]
    /// A hold that nothing counted down to gets a 3, 2, 1 first.
    public static let countInSeconds = 3

    public static func sideSwitchTitle(for seconds: Int) -> String {
        seconds <= 0 ? "No pause" : "\(seconds) seconds"
    }

    /// Say 3, 2, 1 aloud as each countdown runs out. On unless turned off.
    public static func countdownVoice(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: countdownVoiceKey) as? Bool ?? true
    }

    /// The pause to change sides between the sides of a timed hold.
    public static func sideSwitchSeconds(in defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: sideSwitchSecondsKey) as? Int ?? defaultSideSwitchSeconds
    }

    /// A light tap on each of the last three seconds of a countdown. On unless turned off.
    public static func countdownHaptics(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: countdownHapticsKey) as? Bool ?? true
    }

    /// The pause between exercises: see `SessionTransition(seconds:)`.
    public static func transitionSeconds(in defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: transitionSecondsKey) as? Int ?? defaultTransitionSeconds
    }

    /// Say what's next aloud. On unless turned off.
    public static func announcesNext(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: announceNextKey) as? Bool ?? true
    }

    /// Run sessions as a Health workout so the timer carries on in the background.
    /// On unless turned off.
    public static func keepsRunningInBackground(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: backgroundKey) as? Bool ?? true
    }
}
