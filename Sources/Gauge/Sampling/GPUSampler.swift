import Foundation
import IOKit

/// Reads overall and per-process GPU usage from the IORegistry.
///
/// On Apple Silicon every process that talks to the GPU owns an `AGXDeviceUserClient`
/// under the `IOAccelerator` service. Each one carries `IOUserClientCreator` ("pid 422, WindowServer")
/// and `AppUsage`, a list of command queues with `accumulatedGPUTime` in nanoseconds.
/// Sampling the delta of that counter gives per-process GPU time, the same source Activity Monitor uses.
final class GPUSampler {
    struct Result {
        var utilization: Double?
        var inUseMemory: UInt64?
        var name: String?
        var perPID: [pid_t: Double] = [:]
    }

    private var previous: [pid_t: UInt64] = [:]
    private var previousTime: UInt64 = 0

    func sample() -> Result {
        var result = Result()
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iterator) }

        var totals: [pid_t: UInt64] = [:]
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let stats = property(service, "PerformanceStatistics") as? [String: Any] {
                let util = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                    ?? (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
                if let util { result.utilization = max(result.utilization ?? 0, util) }
                if let mem = (stats["In use system memory"] as? NSNumber)?.uint64Value {
                    result.inUseMemory = (result.inUseMemory ?? 0) + mem
                }
            }
            if result.name == nil {
                if let model = property(service, "model") as? String {
                    result.name = model
                } else if let data = property(service, "model") as? Data {
                    result.name = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
                }
            }

            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                while child != 0 {
                    if let creator = property(child, "IOUserClientCreator") as? String,
                       let pid = Self.parsePID(creator),
                       let usage = property(child, "AppUsage") as? [[String: Any]] {
                        let sum = usage.reduce(UInt64(0)) { acc, queue in
                            acc &+ ((queue["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0)
                        }
                        totals[pid, default: 0] &+= sum
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }

        let now = DispatchTime.now().uptimeNanoseconds
        if previousTime > 0, now > previousTime {
            let elapsed = Double(now - previousTime)
            for (pid, total) in totals {
                guard let before = previous[pid], total > before else { continue }
                result.perPID[pid] = min(100, Double(total - before) / elapsed * 100)
            }
        }
        previous = totals
        previousTime = now
        return result
    }

    private func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// "pid 422, WindowServer" -> 422
    static func parsePID(_ creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return pid_t(digits)
    }
}
