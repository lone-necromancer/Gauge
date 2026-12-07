import Foundation
import UserNotifications

/// Per-app memory limits.
///
/// macOS has no way for a normal app to hard-cap another app's memory (RLIMIT_RSS isn't
/// enforced, and the kernel's memorystatus limits are root-only), so Gauge enforces limits
/// itself: every refresh it compares the app's memory footprint with its rule and, when the
/// app is over, notifies you, ends its largest process (a browser tab's renderer, for example),
/// suspends it or quits it.
final class MemoryGuard {
    static let shared = MemoryGuard()

    private static let defaultsKey = "memoryRules"
    private(set) var rules: [String: MemoryRule]
    private var lastAction: [String: Date] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: MemoryRule].self, from: data) {
            rules = decoded
        } else {
            rules = [:]
        }
    }

    func setRule(_ rule: MemoryRule?, for appID: String) {
        rules[appID] = rule
        lastAction[appID] = nil
        if let data = try? JSONEncoder().encode(rules) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        if rule != nil { Self.requestNotificationPermission() }
    }

    /// Checks every app with a rule; returns a message for each action taken.
    func evaluate(_ apps: [AppGroup], now: Date = Date()) -> [String] {
        guard !rules.isEmpty else { return [] }
        var messages: [String] = []
        for app in apps {
            guard let rule = rules[app.id], app.memory > rule.limit else { continue }
            let cooldown: TimeInterval = rule.action == .notify ? 300 : 20
            if let last = lastAction[app.id], now.timeIntervalSince(last) < cooldown { continue }
            if let message = enforce(rule, on: app) {
                lastAction[app.id] = now
                messages.append(message)
                Self.notify(title: "\(app.name) is over its memory limit", body: message)
            }
        }
        return messages
    }

    private func enforce(_ rule: MemoryRule, on app: AppGroup) -> String? {
        let usage = "\(Format.bytes(app.memory)) of \(Format.bytes(rule.limit))"
        switch rule.action {
        case .notify:
            return "\(app.name) is using \(usage)."
        case .endLargest:
            guard let victim = Self.largestHelper(of: app) else {
                return "\(app.name) is using \(usage), and has no helper process to end."
            }
            guard (try? ProcessControl.terminate([victim])) != nil else { return nil }
            return "Ended \(victim.name) (\(Format.bytes(victim.memory))): \(app.name) was using \(usage)."
        case .suspend:
            guard !app.isSuspended, (try? ProcessControl.suspend(app.processes)) != nil else { return nil }
            return "Suspended \(app.name): it was using \(usage)."
        case .quit:
            guard (try? ProcessControl.quit(app, force: false)) != nil else { return nil }
            return "Quit \(app.name): it was using \(usage)."
        }
    }

    /// The biggest process that isn't the app's main process, e.g. the heaviest browser tab renderer.
    static func largestHelper(of app: AppGroup) -> ProcessSample? {
        app.processes
            .filter { $0.pid != app.mainPID && ProcessControl.canControl($0) }
            .max { $0.memory < $1.memory }
    }

    // MARK: Notifications

    /// Notifications need a real app bundle (they crash a bare command-line binary).
    private static var canNotify: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private static func requestNotificationPermission() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func notify(title: String, body: String) {
        guard canNotify else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
