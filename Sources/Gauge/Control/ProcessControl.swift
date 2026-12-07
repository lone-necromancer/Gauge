import AppKit
import Darwin

enum ControlError: LocalizedError {
    case protected(String)
    case failed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .protected(let name): return "\(name) is a protected system process."
        case .failed(let what, let code): return "\(what) failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Everything that changes another process: signals, priority, quitting apps.
enum ProcessControl {
    private static let protectedNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "logind", "Gauge"
    ]

    static func canControl(_ process: ProcessSample) -> Bool {
        process.pid > 1
            && process.pid != getpid()
            && process.uid == getuid()
            && !protectedNames.contains(process.name)
    }

    static func canControl(_ app: AppGroup) -> Bool {
        app.processes.contains(where: canControl)
    }

    static func terminate(_ processes: [ProcessSample]) throws { try signal(SIGTERM, processes, "Quit") }
    static func forceKill(_ processes: [ProcessSample]) throws { try signal(SIGKILL, processes, "Force quit") }
    static func suspend(_ processes: [ProcessSample]) throws { try signal(SIGSTOP, processes, "Suspend") }
    static func resume(_ processes: [ProcessSample]) throws { try signal(SIGCONT, processes, "Resume") }

    /// Darwin "background" policy: the scheduler runs the process on efficiency cores with
    /// throttled CPU, disk and network I/O. This is what `taskpolicy -b` does.
    static func setBackground(_ enabled: Bool, _ processes: [ProcessSample]) throws {
        let PRIO_DARWIN_PROCESS: Int32 = 4
        let PRIO_DARWIN_BG: Int32 = 0x1000
        for process in processes where canControl(process) {
            if setpriority(PRIO_DARWIN_PROCESS, id_t(process.pid), enabled ? PRIO_DARWIN_BG : 0) != 0 {
                throw ControlError.failed("Changing priority of \(process.name)", errno)
            }
        }
    }

    /// Quit a whole app the polite way (lets it save state), falling back to SIGTERM.
    static func quit(_ app: AppGroup, force: Bool) throws {
        if let running = runningApplication(for: app) {
            let ok = force ? running.forceTerminate() : running.terminate()
            if ok { return }
        }
        let targets = app.processes.filter(canControl)
        if force { try forceKill(targets) } else { try terminate(targets) }
    }

    static func runningApplication(for app: AppGroup) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.processIdentifier == app.mainPID }
            ?? app.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
    }

    private static func signal(_ sig: Int32, _ processes: [ProcessSample], _ what: String) throws {
        if let blocked = processes.first(where: { protectedNames.contains($0.name) }) {
            throw ControlError.protected(blocked.name)
        }
        var firstError: ControlError?
        for process in processes where canControl(process) {
            if kill(process.pid, sig) != 0, errno != ESRCH, firstError == nil {
                firstError = .failed("\(what) \(process.name)", errno)
            }
        }
        if let firstError { throw firstError }
    }
}
