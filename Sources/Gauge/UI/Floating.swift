import SwiftUI
import AppKit

/// Gives a SwiftUI view access to its hosting NSWindow so we can float it above other apps.
struct WindowFloater: NSViewRepresentable {
    var floating: Bool

    final class Coordinator {
        var observers: [NSObjectProtocol] = []
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window)
            guard let window = view.window else { return }
            // Count the dashboard as visible only while some of it is actually on screen.
            let update = { UIState.shared.dashboardVisible = window.isVisible && window.occlusionState.contains(.visible) }
            let center = NotificationCenter.default
            context.coordinator.observers = [
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { _ in update() },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                    UIState.shared.dashboardVisible = false
                }
            ]
            update()
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.level = floating ? .floating : .normal
        window.collectionBehavior = floating
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .managed]
            : [.managed, .fullScreenPrimary]
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
    }
}

/// A small always-on-top glass panel that shows live stats over every app and Space.
final class HUDController {
    static let shared = HUDController()
    private var panel: NSPanel?

    func setVisible(_ visible: Bool) {
        if visible {
            if panel == nil { panel = makePanel() }
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 220),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .closable],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.setFrameAutosaveName("GaugeHUD")

        let root = HUDView()
            .environmentObject(Monitor.shared)
            .environmentObject(UIState.shared)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.preferredContentSize]
        panel.contentView = hosting

        if !panel.setFrameUsingName("GaugeHUD"), let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - 280, y: frame.maxY - 260))
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            if UIState.shared.showHUD { UIState.shared.showHUD = false }
        }
        return panel
    }
}

struct HUDView: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let system = monitor.system
        VStack(alignment: .leading, spacing: 10) {
            HUDRow(label: "CPU", value: Format.percent(system.cpuTotal), points: monitor.cpuHistory, color: Palette.cpu)
            HUDRow(label: "GPU", value: Format.percent(system.gpu ?? 0), points: monitor.gpuHistory, color: Palette.gpu)
            HUDRow(label: "MEM", value: Format.percent(system.memFraction * 100), points: monitor.memoryHistory, color: Palette.memory)
            Divider().opacity(0.5)
            ForEach(monitor.stableSorted(.cpu, scope: .all, search: "", context: "hud").prefix(3)) { app in
                HStack(spacing: 6) {
                    AppIcon(path: app.bundlePath, size: 14)
                    Text(app.name).font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.percent(app.cpu)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 12)
        .frame(width: 260)
        .background(.ultraThinMaterial)
    }
}

private struct HUDRow: View {
    var label: String
    var value: String
    var points: [SeriesPoint]
    var color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(width: 28, alignment: .leading)
            Sparkline(points: points, color: color, maxPoints: 40)
                .frame(height: 22)
            Text(value).font(.callout.monospacedDigit().weight(.semibold)).frame(width: 50, alignment: .trailing)
        }
    }
}
