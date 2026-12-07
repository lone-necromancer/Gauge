import SwiftUI
import AppKit

final class UIState: ObservableObject {
    static let shared = UIState()

    @Published var selectedAppID: String?
    @Published var showOptimizer = false
    @Published var pinDashboard: Bool = UserDefaults.standard.bool(forKey: "pinDashboard") {
        didSet { UserDefaults.standard.set(pinDashboard, forKey: "pinDashboard") }
    }
    @Published var showHUD: Bool = UserDefaults.standard.bool(forKey: "showHUD") {
        didSet {
            UserDefaults.standard.set(showHUD, forKey: "showHUD")
            HUDController.shared.setVisible(showHUD)
            Monitor.shared.visibilityChanged()
        }
    }

    // Which Gauge surfaces are on screen. Not @Published: the sampler reads them to pick its pace.
    var dashboardVisible = false { didSet { if dashboardVisible != oldValue { Monitor.shared.visibilityChanged() } } }
    var popoverVisible = false { didSet { if popoverVisible != oldValue { Monitor.shared.visibilityChanged() } } }
    var isAnythingVisible: Bool { dashboardVisible || popoverVisible || showHUD }
}

@main
struct GaugeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor = Monitor.shared
    @StateObject private var ui = UIState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(monitor)
                .environmentObject(ui)
        } label: {
            MenuBarLabel()
                .environmentObject(monitor)
        }
        .menuBarExtraStyle(.window)

        Window("Gauge", id: "dashboard") {
            DashboardView()
                .environmentObject(monitor)
                .environmentObject(ui)
        }
        .defaultSize(width: 1180, height: 780)
        .windowStyle(.hiddenTitleBar)
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject private var monitor: Monitor
    @AppStorage("menuBarStyle") private var style = "cpuGpu"

    var body: some View {
        let cpu = Int(monitor.system.cpuTotal.rounded())
        let gpu = Int((monitor.system.gpu ?? 0).rounded())
        switch style {
        case "icon":
            Image(systemName: "gauge.with.dots.needle.33percent")
        case "cpu":
            Text("CPU \(cpu)%").monospacedDigit()
        default:
            Text("C \(cpu)%  G \(gpu)%").monospacedDigit()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Monitor.shared
        Snapshot.runIfRequested()
        if UIState.shared.showHUD { HUDController.shared.setVisible(true) }

        // Never leave throttled apps frozen if we're asked to quit.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                Throttler.shared.releaseAll()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Throttler.shared.releaseAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
