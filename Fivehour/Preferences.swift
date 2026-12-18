import Foundation
import ServiceManagement
import UserNotifications

/// The user's settings (Settings → General), kept in UserDefaults.
@MainActor
final class Preferences: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Usage of either window at which auto-switch switches.
    @Published var threshold: Double { didSet { defaults.set(threshold, forKey: "autoswitch.threshold") } }
    @Published var mode: AutoSwitch.Mode { didSet { defaults.set(mode.rawValue, forKey: "autoswitch.mode") } }
    /// Switch before the threshold when usage is on course to pass 100% within two minutes.
    @Published var switchEarly: Bool { didSet { defaults.set(switchEarly, forKey: "autoswitch.early") } }
    @Published var notifications: Bool {
        didSet {
            defaults.set(notifications, forKey: "notifications")
            if notifications { Notifier.requestPermission() }
        }
    }

    init() {
        defaults.register(defaults: ["autoswitch.threshold": 95.0, "autoswitch.mode": AutoSwitch.Mode.onRequest.rawValue,
                                     "autoswitch.early": true, "notifications": true])
        threshold = defaults.double(forKey: "autoswitch.threshold")
        mode = AutoSwitch.Mode(rawValue: defaults.string(forKey: "autoswitch.mode") ?? "") ?? .onRequest
        switchEarly = defaults.bool(forKey: "autoswitch.early")
        notifications = defaults.bool(forKey: "notifications")
    }
}

/// "Open at login", through the system's own login item list.
enum OpenAtLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an explanation when macOS refused.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on, SMAppService.mainApp.status == .requiresApproval {
                return "Allow it in System Settings → General → Login Items & Extensions."
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// macOS notifications for automatic switches and problems that need the user.
enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func send(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
