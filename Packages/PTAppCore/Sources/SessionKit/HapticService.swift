import AudioToolbox
import UIKit

/// Taps at moments that matter. In the foreground these are the system's light and firm
/// taps; while a session carries on in the background, where those don't play, a
/// vibration stands in so countdowns and changes of step can still be felt.
@MainActor
public final class HapticService {
    public enum Pattern { case lightTick, mediumTick, success }

    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let notification = UINotificationFeedbackGenerator()

    public init() {
        light.prepare(); medium.prepare(); notification.prepare()
    }

    public func fire(_ pattern: Pattern) {
        guard UIApplication.shared.applicationState == .active else {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            return
        }
        switch pattern {
        case .lightTick: light.impactOccurred(); light.prepare()
        case .mediumTick: medium.impactOccurred(); medium.prepare()
        case .success: notification.notificationOccurred(.success); notification.prepare()
        }
    }
}
