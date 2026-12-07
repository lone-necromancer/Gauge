import SwiftUI
import Charts

struct DashboardView: View {
    @EnvironmentObject private var monitor: Monitor
    @EnvironmentObject private var ui: UIState

    var body: some View {
        VStack(spacing: 14) {
            header
            OverviewCards()
            HSplitView {
                AppListView()
                    .frame(minWidth: 430, idealWidth: 520)
                Group {
                    if let app = monitor.app(ui.selectedAppID) {
                        AppDetailView(app: app)
                    } else {
                        SystemDetailView()
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(minWidth: 960, minHeight: 640)
        .background(.regularMaterial)
        .background(WindowFloater(floating: ui.pinDashboard))
        .onDisappear { ui.dashboardVisible = false }
        .sheet(isPresented: $ui.showOptimizer) {
            OptimizerView().environmentObject(monitor)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.title2).foregroundStyle(Palette.cpu)
            Text("Gauge").font(.title2.weight(.semibold))
            if let gpu = monitor.system.gpuName {
                Text("\(gpu) · \(monitor.system.cores) cores · \(Format.bytes(monitor.system.memTotal))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let error = monitor.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Palette.critical).lineLimit(1)
                    .onTapGesture { monitor.lastError = nil }
            } else if let notice = monitor.notices.first, Date().timeIntervalSince(notice.date) < 60 {
                Label(notice.text, systemImage: "memorychip")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(notice.text)
            }
            Button { ui.showOptimizer = true } label: { Label("Optimize", systemImage: "wand.and.stars") }
                .help("Find stale processes to end. You review the list before anything happens.")
            Toggle(isOn: $ui.showHUD) { Label("HUD", systemImage: "pip") }
                .toggleStyle(.button)
                .help("Show a small floating stats panel over all apps")
            Toggle(isOn: $ui.pinDashboard) { Label("Float", systemImage: ui.pinDashboard ? "pin.fill" : "pin") }
                .toggleStyle(.button)
                .help("Keep this window above other apps, on every Space")
        }
        .padding(.leading, 64) // clear the traffic lights
    }
}

// MARK: - Overview cards

private struct OverviewCards: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        let s = monitor.system
        HStack(spacing: 12) {
            StatCard(title: "CPU", value: Format.percent(s.cpuTotal), color: Palette.cpu, points: monitor.cpuHistory, maxValue: 100) {
                Text("user \(Format.percent(s.cpuUser)) · system \(Format.percent(s.cpuSystem))")
                Text(String(format: "load %.2f  %.2f  %.2f", s.loadAverage[0], s.loadAverage[1], s.loadAverage[2]))
            }
            StatCard(title: "GPU", value: Format.percent(s.gpu ?? 0), color: Palette.gpu, points: monitor.gpuHistory, maxValue: 100) {
                Text("top: \(topGPU)")
                Text(s.gpuMemory.map { "\(Format.bytes($0)) in use" } ?? "—")
            }
            StatCard(title: "Memory", value: "\(Format.bytes(s.memUsed))", color: Palette.memory, points: monitor.memoryHistory, maxValue: 100) {
                Text("of \(Format.bytes(s.memTotal)) · compressed \(Format.bytes(s.memCompressed))")
                HStack(spacing: 4) {
                    StatusPill(level: s.pressure.status, text: s.pressure.label)
                    if s.swapUsed > 0 { Text("swap \(Format.bytes(s.swapUsed))") }
                }
            }
            StatCard(title: "App power · est.", value: Format.watts(s.totalPower), color: Palette.energy, points: monitor.powerHistory, maxValue: nil) {
                Text("↓ \(Format.rate(s.netIn))  ↑ \(Format.rate(s.netOut))")
                HStack(spacing: 4) {
                    let thermal = s.thermal.status
                    StatusPill(level: thermal.0, text: thermal.1)
                    if let b = s.battery {
                        Text("\(Int(b.percent))%\(b.isCharging ? " ⚡︎" : "")")
                    }
                }
            }
        }
        .frame(height: 140)
    }

    private var topGPU: String {
        guard let app = monitor.apps.max(by: { $0.gpu < $1.gpu }), app.gpu >= 0.5 else { return "idle" }
        return "\(app.name) \(Format.percent(app.gpu))"
    }
}

private struct StatCard<Details: View>: View {
    var title: String
    var value: String
    var color: Color
    var points: [SeriesPoint]
    var maxValue: Double?
    @ViewBuilder var details: Details

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(value).font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                VStack(alignment: .leading, spacing: 2) { details }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Sparkline(points: points, color: color, maxValue: maxValue)
                    .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - App list

private struct AppListView: View {
    @EnvironmentObject private var monitor: Monitor
    @EnvironmentObject private var ui: UIState
    @AppStorage("sortKey") private var sort: SortKey = .cpu
    @AppStorage("scope") private var scope: Scope = .apps
    @State private var search = ""
    @State private var hovering = false

    var body: some View {
        let apps = monitor.stableSorted(sort, scope: scope, search: search, context: "list")
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                    TextField("Search apps, processes or PID", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                Picker("", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }

            HStack(spacing: 0) {
                header("App", .name).frame(maxWidth: .infinity, alignment: .leading)
                header("Procs", .processes).frame(width: 48, alignment: .trailing)
                header("CPU", .cpu).frame(width: 92, alignment: .trailing)
                header("GPU", .gpu).frame(width: 60, alignment: .trailing)
                header("Memory", .memory).frame(width: 76, alignment: .trailing)
                header("Energy", .energy).frame(width: 64, alignment: .trailing)
            }
            .padding(.horizontal, 10)

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(apps) { app in
                        AppRow(app: app, selected: ui.selectedAppID == app.id, limited: monitor.limits[app.id])
                            .onTapGesture { ui.selectedAppID = ui.selectedAppID == app.id ? nil : app.id }
                    }
                }
            }
            .onHover { inside in
                hovering = inside
                monitor.freezeOrder = inside
            }
            HStack {
                Text("\(apps.count) \(scope == .apps ? "apps" : "groups") · \(monitor.system.processCount) processes · \(monitor.system.threadCount) threads")
                Spacer()
                if hovering {
                    Label("Order paused", systemImage: "pause.circle").help("Rows keep their place while the pointer is over the list")
                } else {
                    Text("CPU is % of one core, like Activity Monitor")
                }
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(.background.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.trailing, 6)
    }

    private func header(_ title: String, _ key: SortKey) -> some View {
        Button {
            sort = key
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if sort == key { Image(systemName: key == .name ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .font(.caption.weight(sort == key ? .semibold : .regular))
            .foregroundStyle(sort == key ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

private struct AppRow: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup
    var selected: Bool
    var limited: Double?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                AppIcon(path: app.bundlePath, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.callout).lineLimit(1)
                    if app.isSuspended || limited != nil || app.restricted || monitor.memoryRules[app.id] != nil {
                        HStack(spacing: 4) {
                            if app.isSuspended { tag("Suspended", "pause.fill") }
                            if let rule = monitor.memoryRules[app.id] { tag("≤ \(Format.bytes(rule.limit))", "memorychip") }
                            if let limited { tag("Limited \(Int(limited * 100))%", "speedometer") }
                            if app.restricted { tag("System", "lock.fill") }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(app.processes.count)").frame(width: 48, alignment: .trailing).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Meter(value: app.cpu / 100, color: Palette.cpu, height: 3).frame(width: 30)
                Text(app.restricted ? "—" : Format.percent(app.cpu))
            }
            .frame(width: 92, alignment: .trailing)
            Text(app.gpu > 0 ? Format.percent(app.gpu) : "—").frame(width: 60, alignment: .trailing)
                .foregroundStyle(app.gpu > 0 ? .primary : .tertiary)
            Text(app.memory > 0 ? Format.bytes(app.memory) : "—").frame(width: 76, alignment: .trailing)
            Text(app.power > 0 ? Format.watts(app.power) : "—").frame(width: 64, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Palette.cpu.opacity(0.18) : (hovering ? Color.primary.opacity(0.05) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { AppActionsMenu(app: app) }
    }

    private func tag(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.caption2).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
    }
}

struct AppActionsMenu: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup

    var body: some View {
        let controllable = ProcessControl.canControl(app)
        Button("Quit \(app.name)") { monitor.perform { try ProcessControl.quit(app, force: false) } }
            .disabled(!controllable)
        Button("Force Quit") { monitor.perform { try ProcessControl.quit(app, force: true) } }
            .disabled(!controllable)
        Divider()
        if app.isSuspended {
            Button("Resume") { monitor.perform { try ProcessControl.resume(app.processes) } }
        } else {
            Button("Suspend (freeze)") {
                monitor.setLimit(nil, for: app)
                monitor.perform { try ProcessControl.suspend(app.processes) }
            }
            .disabled(!controllable)
        }
        if MemoryGuard.largestHelper(of: app) != nil {
            Button("End Largest Process (free memory)") { monitor.endLargestHelper(of: app) }
        }
        Divider()
        Button("Copy PIDs") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(app.processes.map { String($0.pid) }.joined(separator: " "), forType: .string)
        }
    }
}

// MARK: - System detail (nothing selected)

private struct SystemDetailView: View {
    @EnvironmentObject private var monitor: Monitor

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card { TopAppsChart() }
                HStack(spacing: 12) {
                    Card {
                        HistoryChart(title: "CPU · total (dashed: system)", points: monitor.cpuHistory, color: Palette.cpu,
                                     format: Format.percent, secondary: monitor.cpuSystemHistory, secondaryLabel: "system")
                    }
                    Card {
                        HistoryChart(title: "GPU · device utilization", points: monitor.gpuHistory, color: Palette.gpu, format: Format.percent)
                    }
                }
                Card { CoreGrid(perCore: monitor.system.perCore) }
                HStack(spacing: 12) {
                    Card {
                        HistoryChart(title: "Network · download (dashed: upload)", points: monitor.netInHistory, color: Palette.network,
                                     format: Format.rate, maxValue: nil, secondary: monitor.netOutHistory, secondaryLabel: "up", height: 90)
                    }
                    Card {
                        HistoryChart(title: "Memory used", points: monitor.memoryHistory, color: Palette.memory,
                                     format: Format.percent, height: 90)
                    }
                }
                Text("Select an app on the left to see its processes, history and controls.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.leading, 6)
        }
    }
}

/// Stacked area: share of total machine CPU taken by the top 5 apps (+ everything else).
/// The slices are precomputed by Monitor once per refresh.
private struct TopAppsChart: View {
    @EnvironmentObject private var monitor: Monitor
    @State private var hover: Date?

    var body: some View {
        let slices = monitor.topSlices
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Who is using the CPU").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("share of total CPU, last \(Int(Double(Monitor.historyLength) * monitor.interval / 60)) min")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Chart(slices) { slice in
                AreaMark(x: .value("Time", slice.date), y: .value("CPU", slice.value), stacking: .standard)
                    .foregroundStyle(by: .value("App", slice.app))
                    .interpolationMethod(.monotone)
            }
            .chartForegroundStyleScale(domain: monitor.topNames, range: monitor.topColors)
            .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.quaternary)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(Format.percent(v)).font(.caption2) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.hour().minute().second()).font(.caption2)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                if case .active(let location) = phase {
                                    hover = proxy.value(atX: location.x - geometry[proxy.plotAreaFrame].origin.x, as: Date.self)
                                } else {
                                    hover = nil
                                }
                            }
                        if let date = nearest(hover, in: slices), let x = proxy.position(forX: date) {
                            Rectangle().fill(.secondary.opacity(0.5))
                                .frame(width: 1, height: geometry[proxy.plotAreaFrame].height)
                                .offset(x: geometry[proxy.plotAreaFrame].origin.x + x, y: geometry[proxy.plotAreaFrame].origin.y)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .frame(height: 170)

            if let date = nearest(hover, in: slices) {
                HStack(spacing: 12) {
                    Text(date, format: .dateTime.hour().minute().second()).foregroundStyle(.tertiary)
                    ForEach(slices.filter { $0.date == date }) { row in
                        Text("\(row.app) \(Format.percent(row.value))").lineLimit(1)
                    }
                }
                .font(.caption2.monospacedDigit())
            }
        }
    }

    private func nearest(_ date: Date?, in slices: [TopAppSlice]) -> Date? {
        guard let date else { return nil }
        return slices.last { $0.date <= date }?.date ?? slices.first?.date
    }
}

/// One cell per core, shaded by load (sequential, single hue).
private struct CoreGrid: View {
    var perCore: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per-core load").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(perCore.count) cores").font(.caption2).foregroundStyle(.tertiary)
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(perCore.enumerated()), id: \.offset) { index, load in
                    VStack(spacing: 3) {
                        GeometryReader { proxy in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Palette.cpu.opacity(0.25 + 0.75 * min(load, 100) / 100))
                                    .frame(height: max(2, proxy.size.height * min(load, 100) / 100))
                            }
                        }
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 3))
                        .help("Core \(index + 1): \(Format.percent(load))")
                        Text("\(index + 1)").font(.system(size: 9).monospacedDigit()).foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(height: 64)
        }
    }
}
