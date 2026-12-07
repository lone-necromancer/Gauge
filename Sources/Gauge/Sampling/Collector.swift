import Foundation
import AppKit

/// Runs all samplers (on a background queue) and folds processes into apps.
final class Collector {
    private let processes = ProcessSampler()
    private let gpu = GPUSampler()
    private let system = SystemSampler()
    private var bundleNames: [String: (String, String?, path: String)] = [:]
    private let myUID = getuid()

    /// Exponential smoothing for what lists display, so numbers settle instead of flickering.
    /// Charts keep the raw values.
    private let alpha = 0.35
    private var smoothApp: [String: (cpu: Double, gpu: Double, power: Double)] = [:]
    private var smoothPID: [pid_t: (cpu: Double, gpu: Double)] = [:]

    private func smooth(_ previous: Double?, _ value: Double) -> Double {
        guard let previous else { return value }
        let next = previous + alpha * (value - previous)
        return next < 0.05 && value == 0 ? 0 : next
    }

    struct Output {
        var system: SystemSnapshot
        var apps: [AppGroup]
    }

    func collect() -> Output {
        var snapshot = SystemSnapshot()
        system.fill(&snapshot)
        let gpuResult = gpu.sample()
        snapshot.gpu = gpuResult.utilization
        snapshot.gpuMemory = gpuResult.inUseMemory
        snapshot.gpuName = gpuResult.name

        let raw = processes.sample()
        snapshot.diskRead = raw.diskRead
        snapshot.diskWrite = raw.diskWrite
        snapshot.processCount = raw.processes.count

        let byPID = Dictionary(uniqueKeysWithValues: raw.processes.map { ($0.pid, $0) })
        var groups: [String: AppGroup] = [:]

        for var process in raw.processes {
            process.gpu = gpuResult.perPID[process.pid] ?? 0
            snapshot.threadCount += process.threads
            snapshot.totalPower += process.power

            let root = byPID[process.responsiblePID] ?? process
            let rawBundle = Self.bundlePath(root.path) ?? Self.bundlePath(process.path)
            let info = rawBundle.map(bundleInfo(for:))
            let bundle = info?.path
            // Key by bundle ID so copies of one app (e.g. Chrome's code-sign clone) stay one row.
            let key = info?.id ?? bundle ?? "proc:\(root.name)"

            if groups[key] == nil {
                let name = info?.name ?? root.name
                let bundleID = info?.id
                let isUserApp = bundle != nil
                    && root.uid == myUID
                    && !(bundle!.hasPrefix("/System/Library/") && !bundle!.hasPrefix("/System/Applications"))
                groups[key] = AppGroup(id: key, name: name, bundlePath: bundle, bundleID: bundleID,
                                       mainPID: root.pid, processes: [], isUserApp: isUserApp)
            }
            groups[key]!.processes.append(process)
        }

        var apps: [AppGroup] = []
        apps.reserveCapacity(groups.count)
        var nextApp: [String: (cpu: Double, gpu: Double, power: Double)] = [:]
        var nextPID: [pid_t: (cpu: Double, gpu: Double)] = [:]
        for var group in groups.values {
            // The "main" process is the responsible root if present, else the first one launched.
            if !group.processes.contains(where: { $0.pid == group.mainPID }) {
                group.mainPID = group.processes.map(\.pid).min() ?? group.mainPID
            }
            group.processes = group.processes.map { process in
                var process = process
                let (kind, detail) = processes.classify(process, isMain: process.pid == group.mainPID)
                process.kind = kind
                process.detail = detail
                return process
            }

            for p in group.processes {
                group.rawCPU += p.cpu
                group.rawGPU += p.gpu
                group.memory += p.memory
                group.power += p.power
                group.threads += p.threads
                group.diskRead += p.diskRead
                group.diskWrite += p.diskWrite
            }
            group.rawGPU = min(group.rawGPU, 100)
            let previous = smoothApp[group.id]
            group.cpu = smooth(previous?.cpu, group.rawCPU)
            group.gpu = smooth(previous?.gpu, group.rawGPU)
            group.power = smooth(previous?.power, group.power)
            nextApp[group.id] = (group.cpu, group.gpu, group.power)
            group.processes = group.processes.map { process in
                var process = process
                let before = smoothPID[process.pid]
                process.cpu = smooth(before?.cpu, process.cpu)
                process.gpu = smooth(before?.gpu, process.gpu)
                nextPID[process.pid] = (process.cpu, process.gpu)
                return process
            }
            group.restricted = group.processes.allSatisfy(\.restricted)
            apps.append(group)
        }
        smoothApp = nextApp
        smoothPID = nextPID
        return Output(system: snapshot, apps: apps)
    }

    /// "/Applications/Google Chrome.app/Contents/Frameworks/…/Helper.app/…" -> "/Applications/Google Chrome.app"
    /// Also handles Chrome's "…/Google Chrome.app.bundle/Contents/…" code-sign clones.
    static func bundlePath(_ path: String?) -> String? {
        guard let path else { return nil }
        for marker in [".app/", ".app.bundle/"] {
            if let range = path.range(of: marker) {
                return String(path[..<range.lowerBound]) + String(marker.dropLast())
            }
        }
        return nil
    }

    private struct BundleInfo { let path: String; let name: String; let id: String? }

    private func bundleInfo(for path: String) -> BundleInfo {
        if let cached = bundleNames[path] { return BundleInfo(path: cached.path, name: cached.0, id: cached.1) }
        let bundle = Bundle(path: path)
        let info = bundle?.infoDictionary
        let id = bundle?.bundleIdentifier
        var canonical = path
        // A temporary copy (under /private/var/folders) maps back to the installed app for its icon.
        if path.contains("/var/folders/"), let id, let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            canonical = installed.path
        }
        let name = (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? ((canonical as NSString).lastPathComponent as NSString).deletingPathExtension
        bundleNames[path] = (name, id, canonical)
        return BundleInfo(path: canonical, name: name, id: id)
    }
}
