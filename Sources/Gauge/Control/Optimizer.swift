import AppKit
import CoreGraphics

/// Remembers, per process, when Gauge first saw it, when it last did any work, and since when it's been pegging a core.
struct ActivityTracker {
    struct Entry: Equatable {
        var firstSeen: Date
        var lastActive: Date
        var busySince: Date?
    }

    static let idleThreshold = 1.0    // % of one core
    static let busyThreshold = 85.0

    private(set) var entries: [pid_t: Entry] = [:]

    mutating func update(_ processes: [ProcessSample], now: Date) {
        var next: [pid_t: Entry] = [:]
        next.reserveCapacity(processes.count)
        for process in processes {
            var entry = entries[process.pid] ?? Entry(firstSeen: now, lastActive: now, busySince: nil)
            if process.cpu >= Self.idleThreshold || process.gpu > 0.5 { entry.lastActive = now }
            if process.cpu >= Self.busyThreshold {
                entry.busySince = entry.busySince ?? now
            } else {
                entry.busySince = nil
            }
            next[process.pid] = entry
        }
        entries = next
    }

    /// How long the process has done (almost) nothing, as far as Gauge has seen.
    func idleTime(_ pid: pid_t, now: Date) -> TimeInterval {
        guard let entry = entries[pid] else { return 0 }
        return now.timeIntervalSince(entry.lastActive)
    }

    func busyTime(_ pid: pid_t, now: Date) -> TimeInterval {
        guard let since = entries[pid]?.busySince else { return 0 }
        return now.timeIntervalSince(since)
    }
}

struct Suggestion: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case orphaned = "Leftover helpers"
        case runaway = "Runaway processes"
        case idleRenderer = "Idle tabs & renderers"
        case suspended = "Suspended processes"
        case windowless = "Apps with no open windows"

        var symbol: String {
            switch self {
            case .orphaned: return "person.crop.circle.badge.questionmark"
            case .runaway: return "flame"
            case .idleRenderer: return "moon.zzz"
            case .suspended: return "pause.circle"
            case .windowless: return "macwindow.badge.plus"
            }
        }

        var explanation: String {
            switch self {
            case .orphaned: return "Helper processes whose app is no longer running, usually left behind by a crash. Safe to end."
            case .runaway: return "Processes using nearly a full CPU core for minutes. Ending one stops whatever it was doing."
            case .idleRenderer: return "Browser or Electron renderers holding a lot of memory without doing anything. Their tabs show a reload page afterwards."
            case .suspended: return "Frozen processes still holding memory. Ending them frees it."
            case .windowless: return "Apps that have been idle with no windows open. Quitting asks them to save first."
            }
        }
    }

    enum Action: Equatable {
        case terminate([pid_t])
        case quitApp(pid_t)
    }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    let appName: String
    let bundlePath: String?
    let memory: UInt64
    let action: Action
    /// Pre-ticked in the review sheet. Only for suggestions that are safe in practice.
    let recommended: Bool

    var processCount: Int {
        switch action {
        case .terminate(let pids): return pids.count
        case .quitApp: return 1
        }
    }
}

/// Finds processes worth ending. Never acts on its own: the user reviews and confirms every suggestion.
enum Optimizer {
    struct Context {
        var now = Date()
        var activity = ActivityTracker()
        /// PIDs that own at least one real window.
        var windowOwners: Set<pid_t> = []
        /// PIDs of regular (Dock) apps.
        var regularApps: Set<pid_t> = []
        /// App IDs Gauge is throttling, whose processes are stopped on purpose.
        var throttled: Set<String> = []
        var idleRendererMinutes = 10.0
        var idleRendererMemory: UInt64 = 200 * 1_048_576
        var windowlessMinutes = 10.0
        var windowlessMemory: UInt64 = 100 * 1_048_576
        var runawayMinutes = 2.0
    }

    private static let neverQuit: Set<String> = ["com.apple.finder", "com.gauge.monitor", "com.apple.dock", "com.apple.systemuiserver"]

    static func suggestions(for apps: [AppGroup], context: Context) -> [Suggestion] {
        var result: [Suggestion] = []
        let now = context.now

        for app in apps {
            let controllable = app.processes.filter(ProcessControl.canControl)
            guard !controllable.isEmpty else { continue }

            // 1. Chromium/Electron helpers whose app's main executable is gone.
            if let bundle = app.bundlePath {
                let mainRunning = app.processes.contains { $0.path?.hasPrefix(bundle + "/Contents/MacOS/") == true }
                let orphans = controllable.filter { $0.kind != .main && $0.kind != .helper && $0.ppid == 1 }
                if !mainRunning, !orphans.isEmpty, orphans.count == controllable.count {
                    let memory = orphans.reduce(UInt64(0)) { $0 + $1.memory }
                    result.append(Suggestion(
                        id: "orphan-\(app.id)", kind: .orphaned,
                        title: "\(orphans.count) leftover \(app.name) helper\(orphans.count == 1 ? "" : "s")",
                        detail: "\(app.name) isn't running, but these are still holding \(Format.bytes(memory)).",
                        appName: app.name, bundlePath: app.bundlePath, memory: memory,
                        action: .terminate(orphans.map(\.pid)), recommended: true))
                    continue
                }
            }

            for process in controllable {
                // 2. Runaway: pegged a core for minutes.
                let busy = context.activity.busyTime(process.pid, now: now)
                if busy >= context.runawayMinutes * 60 {
                    result.append(Suggestion(
                        id: "runaway-\(process.pid)", kind: .runaway,
                        title: "\(process.name) (\(app.name))",
                        detail: "Using \(Format.percent(process.cpu)) CPU for \(minutes(busy)).",
                        appName: app.name, bundlePath: app.bundlePath, memory: process.memory,
                        action: .terminate([process.pid]), recommended: false))
                    continue
                }

                // 3. Idle renderers holding lots of memory.
                let idle = context.activity.idleTime(process.pid, now: now)
                if process.kind == .renderer, !process.isSuspended,
                   idle >= context.idleRendererMinutes * 60, process.memory >= context.idleRendererMemory {
                    result.append(Suggestion(
                        id: "idle-\(process.pid)", kind: .idleRenderer,
                        title: "\(app.name) renderer (PID \(process.pid))",
                        detail: "\(Format.bytes(process.memory)), idle for \(minutes(idle)). Its tabs will show a reload page.",
                        appName: app.name, bundlePath: app.bundlePath, memory: process.memory,
                        action: .terminate([process.pid]), recommended: false))
                    continue
                }

                // 4. Suspended (not by Gauge's CPU limiter).
                if process.isSuspended, !context.throttled.contains(app.id) {
                    result.append(Suggestion(
                        id: "suspended-\(process.pid)", kind: .suspended,
                        title: "\(process.name) (\(app.name))",
                        detail: "Suspended, still holding \(Format.bytes(process.memory)).",
                        appName: app.name, bundlePath: app.bundlePath, memory: process.memory,
                        action: .terminate([process.pid]), recommended: false))
                }
            }

            // 5. Regular apps idle with no windows.
            if context.regularApps.contains(app.mainPID),
               !neverQuit.contains(app.bundleID ?? ""),
               !app.processes.contains(where: { context.windowOwners.contains($0.pid) }),
               app.memory >= context.windowlessMemory {
                let idle = app.processes.map { context.activity.idleTime($0.pid, now: now) }.min() ?? 0
                if idle >= context.windowlessMinutes * 60 {
                    result.append(Suggestion(
                        id: "windowless-\(app.id)", kind: .windowless,
                        title: app.name,
                        detail: "No windows open, idle for \(minutes(idle)), using \(Format.bytes(app.memory)).",
                        appName: app.name, bundlePath: app.bundlePath, memory: app.memory,
                        action: .quitApp(app.mainPID), recommended: false))
                }
            }
        }

        let order = Suggestion.Kind.allCases
        return result.sorted {
            let a = order.firstIndex(of: $0.kind)!, b = order.firstIndex(of: $1.kind)!
            return a == b ? $0.memory > $1.memory : a < b
        }
    }

    /// Carries out the chosen suggestions. Returns how many processes or apps it acted on.
    @discardableResult
    static func perform(_ suggestions: [Suggestion]) -> Int {
        var count = 0
        for suggestion in suggestions {
            switch suggestion.action {
            case .terminate(let pids):
                for pid in pids where pid > 1 && pid != getpid() {
                    if kill(pid, SIGTERM) == 0 { count += 1 }
                    kill(pid, SIGCONT) // a stopped process only handles SIGTERM once resumed
                }
            case .quitApp(let pid):
                if NSRunningApplication(processIdentifier: pid)?.terminate() == true { count += 1 }
            }
        }
        return count
    }

    /// PIDs owning at least one normal, reasonably sized window (minimized and other-Space windows included).
    /// Window owners are readable without Screen Recording permission.
    static func pidsWithWindows() -> Set<pid_t> {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var owners: Set<pid_t> = []
        for window in list {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 120, (bounds["Height"] ?? 0) >= 80,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            owners.insert(pid)
        }
        return owners
    }

    static func minutes(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(max(m, 1)) min"
    }
}
