import CoreGraphics
import Foundation

/// 使用者的偏好設定，存在 UserDefaults（鍵都以 taildesk. 開頭）。
/// 這裡只放操作手感的選項，不放主機位址、權杖這類東西。
enum PointerSpeed: Int, CaseIterable {
    case slow = 0
    case standard = 1
    case fast = 2

    var multiplier: CGFloat {
        switch self {
        case .slow:
            return 0.7
        case .standard:
            return 1.0
        case .fast:
            return 1.4
        }
    }

    var title: String {
        switch self {
        case .slow:
            return L("speed_slow")
        case .standard:
            return L("speed_normal")
        case .fast:
            return L("speed_fast")
        }
    }
}

final class AppSettings {
    static let shared = AppSettings()
    static let didChange = Notification.Name("taildesk.settings.didChange")

    private enum Key {
        static let pointerSpeed = "taildesk.pointerSpeed"
        static let reverseScroll = "taildesk.reverseScroll"
        static let hapticsEnabled = "taildesk.hapticsEnabled"
        static let keepScreenOn = "taildesk.keepScreenOn"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = UserDefaults.standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.pointerSpeed: PointerSpeed.standard.rawValue,
            Key.reverseScroll: false,
            Key.hapticsEnabled: true,
            Key.keepScreenOn: true,
        ])
    }

    var pointerSpeed: PointerSpeed {
        get { PointerSpeed(rawValue: defaults.integer(forKey: Key.pointerSpeed)) ?? .standard }
        set {
            defaults.set(newValue.rawValue, forKey: Key.pointerSpeed)
            announce()
        }
    }

    /// false = 自然（內容跟著手指走），true = 反向
    var reverseScroll: Bool {
        get { defaults.bool(forKey: Key.reverseScroll) }
        set {
            defaults.set(newValue, forKey: Key.reverseScroll)
            announce()
        }
    }

    var hapticsEnabled: Bool {
        get { defaults.bool(forKey: Key.hapticsEnabled) }
        set {
            defaults.set(newValue, forKey: Key.hapticsEnabled)
            announce()
        }
    }

    var keepScreenOn: Bool {
        get { defaults.bool(forKey: Key.keepScreenOn) }
        set {
            defaults.set(newValue, forKey: Key.keepScreenOn)
            announce()
        }
    }

    private func announce() {
        NotificationCenter.default.post(name: AppSettings.didChange, object: self)
    }
}
