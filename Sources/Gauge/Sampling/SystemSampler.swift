import Foundation
import Darwin
import IOKit.ps

/// Machine-wide metrics: CPU (per core), memory, network, battery, thermal state.
final class SystemSampler {
    private var previousTicks: [[UInt32]] = []
    private var previousNet: (UInt64, UInt64) = (0, 0)
    private var previousNetTime: UInt64 = 0

    func fill(_ snapshot: inout SystemSnapshot) {
        sampleCPU(&snapshot)
        sampleMemory(&snapshot)
        sampleNetwork(&snapshot)
        snapshot.battery = Self.battery()
        snapshot.thermal = ProcessInfo.processInfo.thermalState
        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) == 3 { snapshot.loadAverage = load }
    }

    // MARK: CPU

    private func sampleCPU(_ snapshot: inout SystemSnapshot) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        var ticks: [[UInt32]] = []
        for core in 0..<Int(count) {
            let base = core * Int(CPU_STATE_MAX)
            ticks.append([
                UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ])
        }
        defer { previousTicks = ticks }
        guard previousTicks.count == ticks.count else { return }

        var perCore: [Double] = []
        var user = 0.0, system = 0.0, total = 0.0
        for (now, before) in zip(ticks, previousTicks) {
            let u = Double(now[0] &- before[0]) + Double(now[3] &- before[3])
            let s = Double(now[1] &- before[1])
            let i = Double(now[2] &- before[2])
            let t = u + s + i
            perCore.append(t > 0 ? (u + s) / t * 100 : 0)
            user += u; system += s; total += t
        }
        snapshot.perCore = perCore
        snapshot.cores = ticks.count
        if total > 0 {
            snapshot.cpuUser = user / total * 100
            snapshot.cpuSystem = system / total * 100
        }
    }

    // MARK: Memory

    private func sampleMemory(_ snapshot: inout SystemSnapshot) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
            snapshot.memApp = app * page
            snapshot.memWired = UInt64(stats.wire_count) * page
            snapshot.memCompressed = UInt64(stats.compressor_page_count) * page
            snapshot.memUsed = snapshot.memApp + snapshot.memWired + snapshot.memCompressed
        }

        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            snapshot.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }

        var swap = xsw_usage()
        size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            snapshot.swapUsed = swap.xsu_used
        }
    }

    // MARK: Network

    private func sampleNetwork(_ snapshot: inout SystemSnapshot) {
        // NET_RT_IFLIST2 returns 64-bit counters (what `netstat -ib` reads); getifaddrs' 32-bit ones are unreliable.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return }

        var input: UInt64 = 0, output: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.load(fromByteOffset: offset, as: if_msghdr.self)
                if Int32(header.ifm_type) == RTM_IFINFO2 {
                    let message = raw.load(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_data.ifi_type != UInt8(IFT_LOOP) {
                        input &+= message.ifm_data.ifi_ibytes
                        output &+= message.ifm_data.ifi_obytes
                    }
                }
                guard header.ifm_msglen > 0 else { break }
                offset += Int(header.ifm_msglen)
            }
        }

        let now = DispatchTime.now().uptimeNanoseconds
        if previousNetTime > 0, now > previousNetTime, input >= previousNet.0, output >= previousNet.1 {
            let seconds = Double(now - previousNetTime) / 1_000_000_000
            snapshot.netIn = Double(input - previousNet.0) / seconds
            snapshot.netOut = Double(output - previousNet.1) / seconds
        }
        previousNet = (input, output)
        previousNetTime = now
    }

    // MARK: Battery

    static func battery() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let capacity = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let onAC = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let key = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            let minutes = (description[key] as? Int).flatMap { $0 > 0 ? $0 : nil }
            return BatteryInfo(percent: Double(capacity) / Double(max) * 100, isCharging: charging, onAC: onAC, minutesRemaining: minutes)
        }
        return nil
    }
}
