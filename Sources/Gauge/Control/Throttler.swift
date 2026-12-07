import Foundation
import Darwin

/// Caps how much CPU an app may use by duty-cycling it with SIGSTOP / SIGCONT
/// (the technique App Tamer and cputhrottle use). A 30 % limit means the app's
/// processes run for 30 ms out of every 100 ms. Because a stopped process can't
/// submit GPU work either, this also lowers its GPU load.
final class Throttler {
    static let shared = Throttler()

    private let lock = NSLock()
    private var targets: [String: (limit: Double, pids: [pid_t])] = [:]
    private var thread: Thread?
    private let period: TimeInterval = 0.1

    var limits: [String: Double] {
        lock.lock(); defer { lock.unlock() }
        return targets.mapValues(\.limit)
    }

    func setLimit(_ limit: Double?, for key: String, pids: [pid_t]) {
        lock.lock()
        let old = targets[key]?.pids ?? []
        if let limit {
            targets[key] = (min(max(limit, 0.05), 0.95), pids)
        } else {
            targets[key] = nil
        }
        lock.unlock()
        if limit == nil { resume(old) }
        startIfNeeded()
    }

    /// Keeps the pid list fresh as apps spawn and close processes.
    func updatePIDs(for key: String, pids: [pid_t]) {
        lock.lock(); defer { lock.unlock() }
        guard let current = targets[key] else { return }
        targets[key] = (current.limit, pids)
    }

    func releaseAll() {
        lock.lock()
        let all = targets.values.flatMap(\.pids)
        targets.removeAll()
        lock.unlock()
        all.forEach { kill($0, SIGCONT) }
        Thread.sleep(forTimeInterval: period * 1.5)   // outlast an in-flight cycle
        all.forEach { kill($0, SIGCONT) }
    }

    /// SIGCONT now and again after the current cycle, so an in-flight SIGSTOP can't win the race.
    private func resume(_ pids: [pid_t]) {
        pids.forEach { kill($0, SIGCONT) }
        DispatchQueue.global().asyncAfter(deadline: .now() + period * 1.5) {
            pids.forEach { kill($0, SIGCONT) }
        }
    }

    private func startIfNeeded() {
        guard thread == nil else { return }
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "Gauge.Throttler"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
    }

    private func loop() {
        while true {
            lock.lock()
            let snapshot = targets.map { (key: $0.key, limit: $0.value.limit, pids: $0.value.pids) }
                .sorted { $0.limit < $1.limit }
            lock.unlock()

            if snapshot.isEmpty {
                Thread.sleep(forTimeInterval: 0.25)
                continue
            }
            for target in snapshot { target.pids.forEach { kill($0, SIGCONT) } }
            var elapsed: TimeInterval = 0
            for target in snapshot {
                let on = period * target.limit
                if on > elapsed { Thread.sleep(forTimeInterval: on - elapsed); elapsed = on }
                lock.lock()
                let stillLimited = targets[target.key] != nil
                if stillLimited { target.pids.forEach { kill($0, SIGSTOP) } }
                lock.unlock()
            }
            if period > elapsed { Thread.sleep(forTimeInterval: period - elapsed) }
        }
    }
}
