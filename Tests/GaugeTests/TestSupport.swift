import Foundation
import XCTest
@testable import Gauge

/// Starts a throwaway child process (killed in tearDown by the caller).
func spawn(_ path: String, _ arguments: [String] = []) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

func isStopped(_ pid: pid_t) -> Bool {
    ProcessSampler.allProcesses().first { $0.kp_proc.p_pid == pid }.map { $0.kp_proc.p_stat == SSTOP } ?? false
}

func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 && !ProcessSampler.allProcesses().contains { $0.kp_proc.p_pid == pid && $0.kp_proc.p_stat == SZOMB }
}

/// Waits up to `timeout` for a condition.
func eventually(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return condition()
}

/// CPU time (seconds) a process has used, via proc_pid_rusage.
func cpuSeconds(of pid: pid_t) -> Double {
    guard let usage = ProcessSampler.rusage(pid) else { return 0 }
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let ticks = usage.ri_user_time + usage.ri_system_time
    return Double(ticks) * Double(info.numer) / Double(info.denom) / 1_000_000_000
}

func makeProcess(pid: pid_t, name: String = "Helper", path: String? = nil, kind: ProcessKind = .helper,
                 ppid: pid_t = 1, uid: uid_t = getuid(), cpu: Double = 0, memory: UInt64 = 0,
                 suspended: Bool = false) -> ProcessSample {
    var process = ProcessSample(pid: pid, ppid: ppid, uid: uid, name: name, path: path, responsiblePID: pid)
    process.kind = kind
    process.cpu = cpu
    process.memory = memory
    process.isSuspended = suspended
    return process
}

func makeApp(id: String, name: String = "App", bundlePath: String? = nil, mainPID: pid_t,
             processes: [ProcessSample]) -> AppGroup {
    var app = AppGroup(id: id, name: name, bundlePath: bundlePath, bundleID: id, mainPID: mainPID, processes: processes)
    app.memory = processes.reduce(0) { $0 + $1.memory }
    app.cpu = processes.reduce(0) { $0 + $1.cpu }
    return app
}
