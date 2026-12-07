import SwiftUI
import Combine

enum SortKey: String, CaseIterable, Identifiable {
    case cpu = "CPU", gpu = "GPU", memory = "Memory", energy = "Energy", processes = "Processes", name = "Name"
    var id: String { rawValue }
}

enum Scope: String, CaseIterable, Identifiable {
    case apps = "Apps", all = "Everything"
    var id: String { rawValue }
}

/// One slice of the stacked "who is using the CPU" chart.
struct TopAppSlice: Identifiable {
    let date: Date
    let app: String
    let value: Double
    var id: String { "\(app)-\(date.timeIntervalSince1970)" }
}

/// The single source of truth the UI observes. Sampling happens off the main thread.
///
/// Performance notes: data properties aren't `@Published`. `apply` sends one `objectWillChange`
/// per refresh, so views redraw once instead of once per property. When no Gauge window is
/// visible, refreshes slow down because only the menu bar text needs them.
final class Monitor: ObservableObject {
    static let shared = Monitor()
    static let historyLength = 90

    private(set) var system = SystemSnapshot()
    private(set) var apps: [AppGroup] = []
    private(set) var cpuHistory: [SeriesPoint] = []
    private(set) var cpuSystemHistory: [SeriesPoint] = []
    private(set) var gpuHistory: [SeriesPoint] = []
    private(set) var memoryHistory: [SeriesPoint] = []
    private(set) var netInHistory: [SeriesPoint] = []
    private(set) var netOutHistory: [SeriesPoint] = []
    private(set) var powerHistory: [SeriesPoint] = []
    private(set) var appHistory: [String: [AppHistoryPoint]] = [:]
    private(set) var topSlices: [TopAppSlice] = []
    private(set) var topNames: [String] = []
    private(set) var topColors: [Color] = []

    @Published private(set) var limits: [String: Double] = [:]
    @Published private(set) var backgrounded: Set<String> = []
    @Published private(set) var memoryRules: [String: MemoryRule] = MemoryGuard.shared.rules
    @Published var lastError: String?
    @Published var notices: [Notice] = []

    @Published var interval: Double = UserDefaults.standard.object(forKey: "sampleInterval") as? Double ?? 2 {
        didSet {
            UserDefaults.standard.set(interval, forKey: "sampleInterval")
            schedule()
        }
    }

    /// While true (pointer over the app list) rows keep their position.
    var freezeOrder = false

    /// Stable color slot per app for the "top apps" chart, so a color always means the same app.
    private(set) var colorSlots: [String: Int] = [:]

    private let collector = Collector()
    private let queue = DispatchQueue(label: "gauge.sampler", qos: .utility)
    private var timer: Timer?
    private var inFlight = false
    private var lastTick = Date.distantPast
    private var order = StableOrder()
    private(set) var activity = ActivityTracker()

    private init() {
        schedule()
        tick()
    }

    // MARK: - Scheduling

    /// Called by views when they appear or disappear, so we refresh quickly only when someone is looking.
    func visibilityChanged() {
        schedule()
        if UIState.shared.isAnythingVisible, Date().timeIntervalSince(lastTick) > 0.5 { tick() }
    }

    private var effectiveInterval: Double {
        let base = max(0.5, interval)
        return UIState.shared.isAnythingVisible ? base : max(base * 2, 4)
    }

    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: effectiveInterval, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = effectiveInterval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func tick() {
        guard !inFlight else { return }
        inFlight = true
        lastTick = Date()
        queue.async { [collector] in
            let output = collector.collect()
            DispatchQueue.main.async { [weak self] in
                self?.apply(output)
                self?.inFlight = false
            }
        }
    }

    private func apply(_ output: Collector.Output) {
        objectWillChange.send()
        let now = output.system.date
        system = output.system
        apps = output.apps

        func push(_ series: inout [SeriesPoint], _ value: Double) {
            series.append(SeriesPoint(date: now, value: value))
            if series.count > Self.historyLength { series.removeFirst(series.count - Self.historyLength) }
        }
        push(&cpuHistory, output.system.cpuTotal)
        push(&cpuSystemHistory, output.system.cpuSystem)
        push(&gpuHistory, output.system.gpu ?? 0)
        push(&memoryHistory, output.system.memFraction * 100)
        push(&netInHistory, output.system.netIn)
        push(&netOutHistory, output.system.netOut)
        push(&powerHistory, output.system.totalPower)

        let cutoff = now.addingTimeInterval(-Double(Self.historyLength) * effectiveInterval)
        for app in output.apps {
            var points = appHistory[app.id] ?? []
            points.append(AppHistoryPoint(date: now, cpu: app.rawCPU, gpu: app.rawGPU, memory: app.memory))
            if points.count > Self.historyLength { points.removeFirst(points.count - Self.historyLength) }
            appHistory[app.id] = points
        }
        appHistory = appHistory.filter { ($0.value.last?.date ?? .distantPast) > cutoff }

        // Keep throttled apps' pid lists current.
        let limited = Throttler.shared.limits
        for app in output.apps where limited[app.id] != nil {
            Throttler.shared.updatePIDs(for: app.id, pids: app.processes.filter(ProcessControl.canControl).map(\.pid))
        }
        if limited != limits { limits = limited }

        for message in MemoryGuard.shared.evaluate(output.apps) { post(message) }
        activity.update(output.apps.flatMap(\.processes), now: now)

        if UIState.shared.dashboardVisible { rebuildTopSlices() }
    }

    // MARK: - Derived data

    func sorted(_ key: SortKey, scope: Scope, search: String) -> [AppGroup] {
        var list = apps
        if scope == .apps { list = list.filter(\.isUserApp) }
        if !search.isEmpty {
            list = list.filter { app in
                app.name.localizedCaseInsensitiveContains(search)
                    || app.processes.contains { $0.name.localizedCaseInsensitiveContains(search) || String($0.pid) == search }
            }
        }
        switch key {
        case .cpu: list.sort { $0.cpu > $1.cpu }
        case .gpu: list.sort { $0.gpu == $1.gpu ? $0.cpu > $1.cpu : $0.gpu > $1.gpu }
        case .memory: list.sort { $0.memory > $1.memory }
        case .energy: list.sort { $0.power > $1.power }
        case .processes: list.sort { $0.processes.count > $1.processes.count }
        case .name: list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return list
    }

    /// Like `sorted`, but rows only change position every few seconds (never while frozen),
    /// so the list doesn't reshuffle under your pointer every refresh.
    func stableSorted(_ key: SortKey, scope: Scope, search: String, context: String, hold: TimeInterval = 5) -> [AppGroup] {
        let fresh = sorted(key, scope: scope, search: search)
        return order.apply(fresh, id: \.id, signature: "\(key)|\(scope)|\(search)", context: context,
                           hold: hold, frozen: freezeOrder && context == "list")
    }

    /// Processes of an app in a stable order (by CPU, re-sorted every few seconds).
    func stableProcesses(of app: AppGroup) -> [ProcessSample] {
        let fresh = app.processes.sorted { $0.cpu == $1.cpu ? $0.memory > $1.memory : $0.cpu > $1.cpu }
        return order.apply(fresh, id: { String($0.pid) }, signature: app.id, context: "processes", hold: 5, frozen: freezeOrder)
    }

    func app(_ id: String?) -> AppGroup? {
        guard let id else { return nil }
        return apps.first { $0.id == id }
    }

    /// Top apps by average CPU over the visible window, used by the stacked chart.
    var topAppIDs: [String] {
        appHistory
            .map { (id: $0.key, avg: $0.value.reduce(0) { $0 + $1.cpu } / Double(max($0.value.count, 1))) }
            .sorted { $0.avg > $1.avg }
            .prefix(5)
            .map(\.id)
    }

    /// Precomputes the stacked chart once per refresh (instead of on every redraw/hover).
    private func rebuildTopSlices() {
        let top = topAppIDs
        var used = Set(top.compactMap { colorSlots[$0] })
        for id in top where colorSlots[id] == nil || !used.contains(colorSlots[id]!) {
            let slot = (0..<Palette.series.count).first { !used.contains($0) } ?? 0
            colorSlots[id] = slot
            used.insert(slot)
        }

        let names = top.map(name(for:))
        let cores = Double(max(system.cores, 1))
        var slices: [TopAppSlice] = []
        var topByDate: [Date: Double] = [:]
        for (index, id) in top.enumerated() {
            for point in appHistory[id] ?? [] {
                let share = point.cpu / cores
                topByDate[point.date, default: 0] += share
                slices.append(TopAppSlice(date: point.date, app: names[index], value: share))
            }
        }
        for point in cpuHistory {
            slices.append(TopAppSlice(date: point.date, app: "Everything else", value: max(0, point.value - (topByDate[point.date] ?? 0))))
        }
        topSlices = slices.sorted { $0.date < $1.date }
        topNames = names + ["Everything else"]
        topColors = top.map { Palette.series[colorSlots[$0] ?? 0] } + [Palette.other]
    }

    func name(for id: String) -> String {
        if let app = apps.first(where: { $0.id == id }) { return app.name }
        return id.hasPrefix("proc:") ? String(id.dropFirst(5)) : id
    }

    /// What the Optimize sheet offers right now.
    func optimizerSuggestions() -> [Suggestion] {
        var context = Optimizer.Context()
        context.activity = activity
        context.windowOwners = Optimizer.pidsWithWindows()
        context.regularApps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        context.throttled = Set(limits.keys)
        return Optimizer.suggestions(for: apps, context: context)
    }

    // MARK: - Actions

    func perform(_ action: () throws -> Void) {
        do {
            try action()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.tick() }
    }

    func post(_ message: String) {
        notices.insert(Notice(date: Date(), text: message), at: 0)
        if notices.count > 20 { notices.removeLast(notices.count - 20) }
    }

    func setLimit(_ limit: Double?, for app: AppGroup) {
        Throttler.shared.setLimit(limit, for: app.id, pids: app.processes.filter(ProcessControl.canControl).map(\.pid))
        limits = Throttler.shared.limits
    }

    func setBackground(_ on: Bool, for app: AppGroup) {
        perform {
            try ProcessControl.setBackground(on, app.processes)
            if on { backgrounded.insert(app.id) } else { backgrounded.remove(app.id) }
        }
    }

    func setMemoryRule(_ rule: MemoryRule?, for app: AppGroup) {
        MemoryGuard.shared.setRule(rule, for: app.id)
        memoryRules = MemoryGuard.shared.rules
    }

    func endLargestHelper(of app: AppGroup) {
        guard let victim = MemoryGuard.largestHelper(of: app) else {
            lastError = "\(app.name) has no helper process Gauge can end."
            return
        }
        perform { try ProcessControl.terminate([victim]) }
        post("Ended \(victim.name) (\(Format.bytes(victim.memory))) in \(app.name).")
    }
}

/// Keeps a list's order for a while, so rows don't reshuffle on every refresh.
/// New items are appended at the end and vanished ones dropped until the next re-sort.
struct StableOrder {
    private var caches: [String: (signature: String, ids: [String], date: Date)] = [:]

    mutating func apply<T>(_ fresh: [T], id: (T) -> String, signature: String, context: String,
                           hold: TimeInterval, frozen: Bool, now: Date = Date()) -> [T] {
        if let cache = caches[context], cache.signature == signature,
           frozen || now.timeIntervalSince(cache.date) < hold {
            var byID: [String: T] = [:]
            for item in fresh { byID[id(item)] = item }
            var result = cache.ids.compactMap { byID[$0] }
            let known = Set(cache.ids)
            let added = fresh.filter { !known.contains(id($0)) }
            result += added
            // Remember newcomers so they stay put too.
            caches[context]?.ids = result.map(id)
            return result
        }
        caches[context] = (signature, fresh.map(id), now)
        return fresh
    }
}
