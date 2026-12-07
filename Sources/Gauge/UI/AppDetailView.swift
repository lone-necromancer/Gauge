import SwiftUI
import Charts

struct AppDetailView: View {
    @EnvironmentObject private var monitor: Monitor
    @EnvironmentObject private var ui: UIState
    var app: AppGroup

    var body: some View {
        let history = monitor.appHistory[app.id] ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                ControlsCard(app: app)
                HStack(spacing: 12) {
                    Card {
                        HistoryChart(title: "CPU · % of one core", points: history.map { SeriesPoint(date: $0.date, value: $0.cpu) },
                                     color: Palette.cpu, format: Format.percent, maxValue: nil, height: 90)
                    }
                    Card {
                        HistoryChart(title: "GPU", points: history.map { SeriesPoint(date: $0.date, value: $0.gpu) },
                                     color: Palette.gpu, format: Format.percent, maxValue: nil, height: 90)
                    }
                }
                Card {
                    HistoryChart(title: "Memory footprint", points: history.map { SeriesPoint(date: $0.date, value: Double($0.memory)) },
                                 color: Palette.memory, format: { Format.bytes(UInt64(max($0, 0))) }, maxValue: nil, height: 70)
                }
                ProcessBreakdown(app: app)
                ProcessTable(app: app)
                if BrowserTabs.supports(app.bundleID), let bundleID = app.bundleID {
                    TabsCard(bundleID: bundleID, appName: app.name)
                }
            }
            .padding(.leading, 6)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppIcon(path: app.bundlePath, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title3.weight(.semibold))
                Text(app.bundleID ?? app.processes.first?.path ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text("\(app.processes.count) processes · \(app.threads) threads · PID \(app.mainPID)")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button { ui.selectedAppID = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Back to system overview")
        }
    }
}

// MARK: - Controls

private struct ControlsCard: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup
    @State private var limit: Double = 0.5

    var body: some View {
        let controllable = ProcessControl.canControl(app)
        let current = monitor.limits[app.id]
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button { monitor.perform { try ProcessControl.quit(app, force: false) } } label: {
                        Label("Quit", systemImage: "xmark.circle")
                    }
                    Button(role: .destructive) { monitor.perform { try ProcessControl.quit(app, force: true) } } label: {
                        Label("Force Quit", systemImage: "bolt.slash")
                    }
                    if app.isSuspended {
                        Button { monitor.perform { try ProcessControl.resume(app.processes) } } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                    } else {
                        Button {
                            monitor.setLimit(nil, for: app)
                            monitor.perform { try ProcessControl.suspend(app.processes) }
                        } label: {
                            Label("Suspend", systemImage: "pause.fill")
                        }
                        .help("Freeze every process of the app (SIGSTOP). It uses no CPU or GPU until resumed, but keeps its memory.")
                    }
                    if MemoryGuard.largestHelper(of: app) != nil {
                        Button { monitor.endLargestHelper(of: app) } label: {
                            Label("End largest process", systemImage: "scissors")
                        }
                        .help("Ends the helper process using the most memory, e.g. the heaviest browser tab. The app itself keeps running.")
                    }
                    Spacer()
                }
                .disabled(!controllable)

                if app.isSuspended {
                    Label("Suspending frees CPU and GPU, not memory: the app's memory stays allocated (macOS compresses it first when memory runs low). To free memory, end its largest process or quit it.",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                HStack(spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { current != nil },
                        set: { on in monitor.setLimit(on ? limit : nil, for: app) }
                    )) {
                        Label("Limit CPU", systemImage: "speedometer")
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    Slider(value: Binding(get: { limit }, set: { limit = ($0 * 20).rounded() / 20 }), in: 0.1...0.9) { editing in
                        if !editing, current != nil { monitor.setLimit(limit, for: app) }
                    }
                    .frame(maxWidth: 180)
                    Text("\(Int(limit * 100))% duty").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                }
                .disabled(!controllable)
                Text("Runs the app only part of each 100 ms. Lowers CPU, and GPU work with it, at the cost of responsiveness.")
                    .font(.caption2).foregroundStyle(.tertiary)

                Toggle(isOn: Binding(
                    get: { monitor.backgrounded.contains(app.id) },
                    set: { monitor.setBackground($0, for: app) }
                )) {
                    Label("Background priority", systemImage: "tortoise")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!controllable)
                Text("Moves the app to efficiency cores and throttles its disk and network I/O, like `taskpolicy -b`.")
                    .font(.caption2).foregroundStyle(.tertiary)

                Divider()
                MemoryLimitControl(app: app)

                if !controllable {
                    Label("Owned by the system or another user. Gauge can show it but not change it.", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { limit = current ?? 0.5 }
    }
}

// MARK: - Memory limit

private struct MemoryLimitControl: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup
    @State private var gigabytes: Double = 2
    @State private var action: MemoryAction = .endLargest

    private static let gb = 1_073_741_824.0
    private var maxGB: Double { (Double(ProcessInfo.processInfo.physicalMemory) / Self.gb).rounded(.up) }

    var body: some View {
        let rule = monitor.memoryRules[app.id]
        let limit = UInt64(gigabytes * Self.gb)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { rule != nil },
                    set: { on in monitor.setMemoryRule(on ? MemoryRule(limit: limit, action: action) : nil, for: app) }
                )) {
                    Label("Memory limit", systemImage: "memorychip")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                Slider(value: Binding(get: { gigabytes }, set: { gigabytes = ($0 * 4).rounded() / 4 }), in: 0.25...maxGB) { editing in
                    if !editing, rule != nil { monitor.setMemoryRule(MemoryRule(limit: limit, action: action), for: app) }
                }
                .frame(maxWidth: 160)
                Text(Format.bytes(limit)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                Picker("then", selection: $action) {
                    ForEach(MemoryAction.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: action) { newValue in
                    if rule != nil { monitor.setMemoryRule(MemoryRule(limit: limit, action: newValue), for: app) }
                }
            }
            HStack(spacing: 8) {
                Meter(value: Double(app.memory) / Double(max(limit, 1)), color: app.memory > limit ? Palette.critical : Palette.memory, height: 5)
                Text("\(Format.bytes(app.memory)) now").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            Text(caption).font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            if let rule {
                gigabytes = (Double(rule.limit) / Self.gb * 4).rounded() / 4
                action = rule.action
            } else {
                // Suggest a limit a bit above current use.
                gigabytes = min(maxGB, max(0.5, ((Double(app.memory) / Self.gb) * 1.25 * 4).rounded(.up) / 4))
            }
        }
    }

    private var caption: String {
        switch action {
        case .notify: return "Sends a notification when the app goes over (at most every 5 minutes)."
        case .endLargest: return "When the app goes over, Gauge ends its biggest helper process, e.g. the heaviest browser tab, which then shows a reload page. Checks every refresh."
        case .suspend: return "When the app goes over, Gauge freezes it. This stops it growing, but doesn't free what it already uses."
        case .quit: return "When the app goes over, Gauge quits it, which frees all of its memory."
        }
    }
}

// MARK: - Breakdown by process type

private struct ProcessBreakdown: View {
    var app: AppGroup

    var body: some View {
        let groups = Dictionary(grouping: app.processes, by: \.kind)
        if groups.count > 1 {
            let rows = groups.map { kind, list in
                (kind: kind, count: list.count, cpu: list.reduce(0) { $0 + $1.cpu }, memory: list.reduce(UInt64(0)) { $0 + $1.memory })
            }
            .sorted { $0.memory > $1.memory }
            let maxMemory = Double(rows.map(\.memory).max() ?? 1)
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Where the resources go").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(rows, id: \.kind) { row in
                        HStack(spacing: 8) {
                            Label(row.kind.rawValue, systemImage: row.kind.symbol)
                                .font(.callout).frame(width: 150, alignment: .leading)
                            Text("×\(row.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
                            Meter(value: Double(row.memory) / max(maxMemory, 1), color: Palette.memory, height: 6)
                            Text(Format.bytes(row.memory)).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                            Text(Format.percent(row.cpu)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Processes

private struct ProcessTable: View {
    @EnvironmentObject private var monitor: Monitor
    var app: AppGroup
    @State private var showAll = false

    var body: some View {
        let ordered = monitor.stableProcesses(of: app)
        let processes = showAll ? ordered : Array(ordered.prefix(15))
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Processes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text("Ending a renderer closes (crashes) the tabs it hosts").font(.caption2).foregroundStyle(.tertiary)
                }
                HStack(spacing: 0) {
                    Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                    Text("PID").frame(width: 56, alignment: .trailing)
                    Text("CPU").frame(width: 56, alignment: .trailing)
                    Text("GPU").frame(width: 50, alignment: .trailing)
                    Text("Memory").frame(width: 72, alignment: .trailing)
                    Text("").frame(width: 70)
                }
                .font(.caption2).foregroundStyle(.tertiary)
                VStack(spacing: 0) {
                    ForEach(processes) { process in
                        ProcessRow(process: process)
                        Divider().opacity(0.4)
                    }
                }
                .onHover { monitor.freezeOrder = $0 }
                if app.processes.count > 15 {
                    Button(showAll ? "Show fewer" : "Show all \(app.processes.count)") { showAll.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}

private struct ProcessRow: View {
    @EnvironmentObject private var monitor: Monitor
    var process: ProcessSample
    @State private var hovering = false

    var body: some View {
        let controllable = ProcessControl.canControl(process)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(process.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    if process.isSuspended {
                        Image(systemName: "pause.circle.fill").foregroundStyle(.secondary).help("Suspended")
                    }
                }
                KindBadge(kind: process.kind, detail: process.detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(process.pid)").frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
            Text(process.restricted ? "—" : Format.percent(process.cpu)).frame(width: 56, alignment: .trailing)
            Text(process.gpu > 0 ? Format.percent(process.gpu) : "—").frame(width: 50, alignment: .trailing)
                .foregroundStyle(process.gpu > 0 ? .primary : .tertiary)
            Text(process.memory > 0 ? Format.bytes(process.memory) : "—").frame(width: 72, alignment: .trailing)
            HStack(spacing: 6) {
                if controllable && (hovering || process.isSuspended) {
                    if process.isSuspended {
                        iconButton("play.fill", "Resume") { try ProcessControl.resume([process]) }
                    } else {
                        iconButton("pause.fill", "Suspend this process") { try ProcessControl.suspend([process]) }
                    }
                    iconButton("xmark", "End this process") { try ProcessControl.terminate([process]) }
                    iconButton("bolt.slash.fill", "Force kill this process") { try ProcessControl.forceKill([process]) }
                }
            }
            .frame(width: 70, alignment: .trailing)
        }
        .font(.callout.monospacedDigit())
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("End process") { monitor.perform { try ProcessControl.terminate([process]) } }.disabled(!controllable)
            Button("Force kill") { monitor.perform { try ProcessControl.forceKill([process]) } }.disabled(!controllable)
            Button(process.isSuspended ? "Resume" : "Suspend") {
                monitor.perform { try process.isSuspended ? ProcessControl.resume([process]) : ProcessControl.suspend([process]) }
            }
            .disabled(!controllable)
            Divider()
            Button("Copy PID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(process.pid), forType: .string)
            }
            if let path = process.path {
                Button("Reveal in Finder") { NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
            }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () throws -> Void) -> some View {
        Button { monitor.perform(action) } label: {
            Image(systemName: symbol).font(.caption)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

// MARK: - Browser tabs

private struct TabsCard: View {
    @EnvironmentObject private var monitor: Monitor
    let bundleID: String
    let appName: String
    @State private var tabs: [BrowserTab] = []
    @State private var loading = false
    @State private var error: String?
    @State private var filter = ""

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("\(appName) tabs", systemImage: "square.on.square").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if !tabs.isEmpty {
                        Text("\(tabs.count) open in \(Set(tabs.map(\.windowID)).count) windows").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    Button(tabs.isEmpty ? "Load tabs" : "Refresh") { Task { await load() } }
                        .controlSize(.small)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(Palette.critical)
                }
                if tabs.count > 8 {
                    TextField("Filter tabs", text: $filter).textFieldStyle(.roundedBorder).controlSize(.small)
                }
                let windows = Dictionary(grouping: filtered, by: \.windowID).sorted { $0.key < $1.key }
                ForEach(windows, id: \.key) { windowID, windowTabs in
                    HStack {
                        Text("Window · \(windowTabs.count) tabs").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        Spacer()
                        Button("Close window") { act { try await BrowserTabs.closeWindow(windowID, bundleID: bundleID) } }
                            .buttonStyle(.link).font(.caption2)
                    }
                    .padding(.top, 4)
                    ForEach(windowTabs) { tab in
                        TabRow(tab: tab,
                               focus: { act(reload: false) { try await BrowserTabs.focus(tab, bundleID: bundleID) } },
                               close: { act { try await BrowserTabs.close(tab, bundleID: bundleID) } })
                    }
                }
            }
        }
    }

    private var filtered: [BrowserTab] {
        guard !filter.isEmpty else { return tabs }
        return tabs.filter { $0.title.localizedCaseInsensitiveContains(filter) || $0.url.localizedCaseInsensitiveContains(filter) }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            tabs = try await BrowserTabs.tabs(bundleID: bundleID)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func act(reload: Bool = true, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                if reload { await load() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct TabRow: View {
    var tab: BrowserTab
    var focus: () -> Void
    var close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tab.isActive ? Palette.cpu : Color.clear).frame(width: 5, height: 5)
            VStack(alignment: .leading, spacing: 0) {
                Text(tab.title).font(.callout).lineLimit(1)
                Text(tab.host).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
            if hovering {
                Button("Show", action: focus).buttonStyle(.link).font(.caption)
            }
            Button(action: close) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(hovering ? .primary : .tertiary)
                .help("Close this tab")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
