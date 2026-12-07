import Foundation
import Darwin
import CLibproc

@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibility_get_pid_responsible_for_pid(_ pid: pid_t) -> pid_t

/// Samples every process on the machine: CPU time, memory footprint, disk I/O, energy, threads.
final class ProcessSampler {
    private struct Previous {
        let startTime: UInt64
        let cpuNanos: UInt64
        let diskRead: UInt64
        let diskWrite: UInt64
        let energy: UInt64
    }

    private var previous: [pid_t: Previous] = [:]
    private var previousTime: UInt64 = 0
    private var argsCache: [String: (ProcessKind, String?)] = [:]
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    struct Raw {
        var processes: [ProcessSample]
        var diskRead: Double
        var diskWrite: Double
    }

    func sample() -> Raw {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousTime > 0 && now > previousTime ? Double(now - previousTime) : 0
        var next: [pid_t: Previous] = [:]
        var result: [ProcessSample] = []
        var totalRead = 0.0, totalWrite = 0.0

        for kp in Self.allProcesses() {
            let pid = kp.kp_proc.p_pid
            if pid == 0 { continue } // kernel_task is not readable as a normal process
            let path = Self.path(of: pid)
            let name = path.map { ($0 as NSString).lastPathComponent } ?? Self.name(of: kp)
            var responsible = responsibility_get_pid_responsible_for_pid(pid)
            if responsible <= 0 { responsible = pid }

            var sample = ProcessSample(
                pid: pid,
                ppid: kp.kp_eproc.e_ppid,
                uid: kp.kp_eproc.e_ucred.cr_uid,
                name: name,
                path: path,
                responsiblePID: responsible
            )
            sample.isSuspended = kp.kp_proc.p_stat == SSTOP

            if let usage = Self.rusage(pid) {
                let cpuTicks = usage.ri_user_time &+ usage.ri_system_time
                let cpuNanos = cpuTicks &* timebase.numer / timebase.denom
                let energy = usage.ri_energy_nj > 0 ? usage.ri_energy_nj : usage.ri_billed_energy
                sample.memory = usage.ri_phys_footprint

                if elapsed > 0, let before = previous[pid], before.startTime == usage.ri_proc_start_abstime {
                    if cpuNanos >= before.cpuNanos {
                        sample.cpu = Double(cpuNanos - before.cpuNanos) / elapsed * 100
                    }
                    let seconds = elapsed / 1_000_000_000
                    if usage.ri_diskio_bytesread >= before.diskRead {
                        sample.diskRead = Double(usage.ri_diskio_bytesread - before.diskRead) / seconds
                    }
                    if usage.ri_diskio_byteswritten >= before.diskWrite {
                        sample.diskWrite = Double(usage.ri_diskio_byteswritten - before.diskWrite) / seconds
                    }
                    if energy >= before.energy {
                        sample.power = Double(energy - before.energy) / 1_000_000_000 / seconds
                    }
                }
                next[pid] = Previous(
                    startTime: usage.ri_proc_start_abstime,
                    cpuNanos: cpuNanos,
                    diskRead: usage.ri_diskio_bytesread,
                    diskWrite: usage.ri_diskio_byteswritten,
                    energy: energy
                )
                totalRead += sample.diskRead
                totalWrite += sample.diskWrite
            } else {
                sample.restricted = true
            }

            var task = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size {
                sample.threads = Int(task.pti_threadnum)
            }

            result.append(sample)
        }

        previous = next
        previousTime = now
        return Raw(processes: result, diskRead: totalRead, diskWrite: totalWrite)
    }

    // MARK: - Classification (browser / Electron helpers)

    func classify(_ process: ProcessSample, isMain: Bool) -> (ProcessKind, String?) {
        if isMain { return (.main, nil) }
        let name = process.name
        if name.contains("WebContent") { return (.renderer, "Web Content") }
        if name.contains("WebKit.GPU") { return (.gpu, nil) }
        if name.contains("WebKit.Networking") { return (.network, nil) }
        guard name.localizedCaseInsensitiveContains("helper") || name.localizedCaseInsensitiveContains("renderer") else {
            return (.helper, nil)
        }
        let key = "\(process.pid):\(process.name)"
        if let cached = argsCache[key] { return cached }
        let value = Self.kind(fromArguments: Self.arguments(of: process.pid) ?? [])
        argsCache[key] = value
        if argsCache.count > 4000 { argsCache.removeAll() }
        return value
    }

    static func kind(fromArguments args: [String]) -> (ProcessKind, String?) {
        func value(_ flag: String) -> String? {
            args.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
        }
        guard let type = value("--type") else { return (.helper, nil) }
        switch type {
        case "renderer":
            if args.contains("--extension-process") { return (.extensionProcess, nil) }
            return (.renderer, nil)
        case "gpu-process":
            return (.gpu, nil)
        case "utility":
            let sub = value("--utility-sub-type") ?? ""
            if sub.lowercased().contains("network") { return (.network, nil) }
            let pretty = sub.split(separator: ".").first.map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
            return (.utility, pretty)
        case "ppapi", "plugin":
            return (.plugin, nil)
        default:
            return (.helper, type)
        }
    }

    // MARK: - Low level

    static func allProcesses() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return Array(procs.prefix(size / stride))
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    static func name(of kp: kinfo_proc) -> String {
        var comm = kp.kp_proc.p_comm
        return withUnsafeBytes(of: &comm) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    static func rusage(_ pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return status == 0 ? info : nil
    }

    /// Full argv of a process (works for processes owned by the current user).
    static func arguments(of pid: pid_t) -> [String]? {
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mibMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mibMax, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: Int(argmax))
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size && buffer[index] != 0 { index += 1 }   // exec path
        while index < size && buffer[index] == 0 { index += 1 }   // padding

        var args: [String] = []
        var start = index
        while index < size && args.count < Int(argc) {
            if buffer[index] == 0 {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args
    }
}
