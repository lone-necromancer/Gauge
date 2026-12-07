import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var monitor: Monitor
    @EnvironmentObject private var ui: UIState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuBarStyle") private var menuBarStyle = "cpuGpu"
    @State private var sort: SortKey = .cpu

    var body: some View {
        let system = monitor.system
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MiniStat(label: "CPU", value: Format.percent(system.cpuTotal), points: monitor.cpuHistory, color: Palette.cpu)
                MiniStat(label: "GPU", value: Format.percent(system.gpu ?? 0), points: monitor.gpuHistory, color: Palette.gpu)
                MiniStat(label: "Memory", value: Format.percent(system.memFraction * 100), points: monitor.memoryHistory, color: Palette.memory)
            }

            HStack(spacing: 6) {
                let thermal = system.thermal.status
                StatusPill(level: thermal.0, text: thermal.1)
                StatusPill(level: system.pressure.status, text: "Memory \(system.pressure.label.lowercased())")
                Spacer()
                if let battery = system.battery {
                    Label("\(Int(battery.percent))%", systemImage: battery.isCharging ? "battery.100.bolt" : "battery.75")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            Picker("", selection: $sort) {
                Text("CPU").tag(SortKey.cpu)
                Text("GPU").tag(SortKey.gpu)
                Text("Memory").tag(SortKey.memory)
                Text("Energy").tag(SortKey.energy)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(spacing: 2) {
                ForEach(monitor.stableSorted(sort, scope: .all, search: "", context: "menubar").prefix(7)) { app in
                    TopAppRow(app: app, sort: sort, cores: system.cores) {
                        ui.selectedAppID = app.id
                        openDashboard()
                    }
                }
            }

            if let error = monitor.lastError {
                Text(error).font(.caption).foregroundStyle(Palette.critical).lineLimit(2)
            }

            Divider()

            HStack {
                Button { openDashboard() } label: { Label("Dashboard", systemImage: "rectangle.3.group") }
                Button {
                    ui.showOptimizer = true
                    openDashboard()
                } label: { Label("Optimize", systemImage: "wand.and.stars") }
                Toggle(isOn: $ui.showHUD) { Label("Float HUD", systemImage: "pip") }
                    .toggleStyle(.button)
                Spacer()
                Menu {
                    Picker("Menu bar shows", selection: $menuBarStyle) {
                        Text("CPU and GPU").tag("cpuGpu")
                        Text("CPU only").tag("cpu")
                        Text("Icon only").tag("icon")
                    }
                    Picker("Refresh every", selection: $monitor.interval) {
                        Text("1 second").tag(1.0)
                        Text("2 seconds").tag(2.0)
                        Text("3 seconds").tag(3.0)
                        Text("5 seconds").tag(5.0)
                    }
                    Divider()
                    Button("Quit Gauge") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { ui.popoverVisible = true }
        .onDisappear { ui.popoverVisible = false }
    }

    private func openDashboard() {
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MiniStat: View {
    var label: String
    var value: String
    var points: [SeriesPoint]
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(value).font(.title3.monospacedDigit().weight(.semibold))
            Sparkline(points: points, color: color, maxPoints: 40)
                .frame(height: 28)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct TopAppRow: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup
    var sort: SortKey
    var cores: Int
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        let (value, fraction, color) = metric
        HStack(spacing: 8) {
            AppIcon(path: app.bundlePath, size: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(app.name).font(.callout).lineLimit(1)
                    if app.processes.count > 1 {
                        Text("\(app.processes.count)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    Text(value).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Meter(value: fraction, color: color, height: 3)
            }
            if hovering && ProcessControl.canControl(app) {
                Button {
                    monitor.perform { try ProcessControl.quit(app, force: false) }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Quit \(app.name)")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
    }

    private var metric: (String, Double, Color) {
        switch sort {
        case .gpu: return (Format.percent(app.gpu), app.gpu / 100, Palette.gpu)
        case .memory:
            let total = Double(ProcessInfo.processInfo.physicalMemory)
            return (Format.bytes(app.memory), Double(app.memory) / total, Palette.memory)
        case .energy: return (Format.watts(app.power), app.power / 20, Palette.energy)
        default: return (Format.percent(app.cpu), app.cpu / 100, Palette.cpu)
        }
    }
}
