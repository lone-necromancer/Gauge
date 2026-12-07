import SwiftUI
import AppKit

/// `Gauge --snapshot <dir>`: samples for a few seconds, renders the main views to PNG and exits.
/// Used to check layout without clicking through the UI.
enum Snapshot {
    static var outputDirectory: URL? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[index + 1])
    }

    /// `Gauge --profile <seconds> <dashboard|menubar|hud|none>`: shows one view, then prints Gauge's own CPU use.
    static func profileIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--profile"), index + 2 < args.count,
              let seconds = Double(args[index + 1]) else { return }
        let mode = args[index + 2]
        var window: NSWindow?
        func show<V: View>(_ view: V, _ size: CGSize) {
            let hosting = NSHostingView(rootView: view.environmentObject(Monitor.shared).environmentObject(UIState.shared))
            let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            w.contentView = hosting
            w.orderFrontRegardless()
            window = w
        }
        switch mode {
        case "dashboard": show(DashboardView(), CGSize(width: 1180, height: 780))
        case "app":
            UIState.shared.selectedAppID = Monitor.shared.sorted(.memory, scope: .apps, search: "").first?.id
            show(DashboardView(), CGSize(width: 1180, height: 780))
        case "menubar": show(MenuBarView(), CGSize(width: 360, height: 470))
        case "hud": show(HUDView(), CGSize(width: 260, height: 210))
        default: break
        }
        // Warm up, then measure.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            let start = cpuSeconds(), wall = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                let used = cpuSeconds() - start
                let elapsed = Date().timeIntervalSince(wall)
                print(String(format: "PROFILE %@: %.1f%% CPU (%.2fs CPU over %.0fs)", mode, used / elapsed * 100, used, elapsed))
                _ = window
                exit(0)
            }
        }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    static func runIfRequested() {
        profileIfRequested()
        guard let directory = outputDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            let monitor = Monitor.shared
            let ui = UIState.shared
            let busiest = monitor.sorted(.cpu, scope: .apps, search: "").first
            let report = monitor.sorted(.cpu, scope: .all, search: "").prefix(25).map { app in
                "\(app.id)\t\(app.name)\tprocs=\(app.processes.count)\tcpu=\(Format.percent(app.cpu))\tgpu=\(Format.percent(app.gpu))\t" +
                    app.processes.prefix(3).map { "\($0.pid):\($0.name):\($0.path ?? "nil"):resp=\($0.responsiblePID):uid=\($0.uid)" }.joined(separator: " | ")
            }.joined(separator: "\n")
            try? report.write(to: directory.appendingPathComponent("groups.txt"), atomically: true, encoding: .utf8)
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let suffix = appearance == .darkAqua ? "dark" : "light"
                ui.selectedAppID = nil
                render(DashboardView(), size: CGSize(width: 1180, height: 820), name: "dashboard-\(suffix)", in: directory, appearance: appearance)
                ui.selectedAppID = busiest?.id
                render(DashboardView(), size: CGSize(width: 1180, height: 1300), name: "app-\(suffix)", in: directory, appearance: appearance)
                render(MenuBarView(), size: CGSize(width: 360, height: 470), name: "menubar-\(suffix)", in: directory, appearance: appearance)
                render(HUDView(), size: CGSize(width: 260, height: 210), name: "hud-\(suffix)", in: directory, appearance: appearance)
                render(OptimizerView(preset: sampleSuggestions), size: CGSize(width: 620, height: 560), name: "optimize-\(suffix)", in: directory, appearance: appearance)
            }
            exit(0)
        }
    }

    /// Illustrative suggestions so the Optimize sheet can be checked without real stale processes.
    private static var sampleSuggestions: [Suggestion] {
        let chrome = "/Applications/Google Chrome.app"
        return [
            Suggestion(id: "1", kind: .orphaned, title: "6 leftover Electron helpers", detail: "The app isn't running, but these are still holding 412 MB.",
                       appName: "Electron", bundlePath: nil, memory: 432_013_312, action: .terminate([1, 2, 3, 4, 5, 6]), recommended: true),
            Suggestion(id: "2", kind: .runaway, title: "mds_stores (Spotlight)", detail: "Using 98% CPU for 4 min.",
                       appName: "mds", bundlePath: nil, memory: 88_000_000, action: .terminate([7]), recommended: false),
            Suggestion(id: "3", kind: .idleRenderer, title: "Google Chrome renderer (PID 4120)", detail: "1.1 GB, idle for 42 min. Its tabs will show a reload page.",
                       appName: "Google Chrome", bundlePath: chrome, memory: 1_181_116_006, action: .terminate([8]), recommended: false),
            Suggestion(id: "4", kind: .idleRenderer, title: "Google Chrome renderer (PID 3377)", detail: "640 MB, idle for 25 min. Its tabs will show a reload page.",
                       appName: "Google Chrome", bundlePath: chrome, memory: 671_088_640, action: .terminate([9]), recommended: false),
            Suggestion(id: "5", kind: .windowless, title: "Preview", detail: "No windows open, idle for 1 h 5 min, using 310 MB.",
                       appName: "Preview", bundlePath: "/System/Applications/Preview.app", memory: 325_058_560, action: .quitApp(10), recommended: false)
        ]
    }

    private static func render<V: View>(_ view: V, size: CGSize, name: String, in directory: URL, appearance: NSAppearance.Name) {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let root = view
            .environmentObject(Monitor.shared)
            .environmentObject(UIState.shared)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.96))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: appearance)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
