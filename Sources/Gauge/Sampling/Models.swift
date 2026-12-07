import Foundation

/// What role a process plays inside its app (mostly meaningful for browsers / Electron apps).
enum ProcessKind: String, CaseIterable {
    case main = "Main"
    case renderer = "Tab / Renderer"
    case extensionProcess = "Extension"
    case gpu = "GPU"
    case network = "Network"
    case utility = "Utility"
    case plugin = "Plugin"
    case helper = "Helper"

    var symbol: String {
        switch self {
        case .main: return "app.fill"
        case .renderer: return "macwindow"
        case .extensionProcess: return "puzzlepiece.extension.fill"
        case .gpu: return "cpu"
        case .network: return "network"
        case .utility: return "wrench.and.screwdriver.fill"
        case .plugin: return "powerplug.fill"
        case .helper: return "gearshape.fill"
        }
    }
}

struct ProcessSample: Identifiable, Hashable {
    let pid: pid_t
    var id: pid_t { pid }
    let ppid: pid_t
    let uid: uid_t
    let name: String
    let path: String?
    let responsiblePID: pid_t
    /// Percent of one core (Activity Monitor convention: can exceed 100).
    var cpu: Double = 0
    /// Percent of total GPU time.
    var gpu: Double = 0
    /// Physical footprint in bytes.
    var memory: UInt64 = 0
    var threads: Int = 0
    var diskRead: Double = 0   // bytes / s
    var diskWrite: Double = 0  // bytes / s
    var power: Double = 0      // watts (estimated by the kernel)
    var isSuspended = false
    /// Stats could not be read (process belongs to another user / root).
    var restricted = false
    var kind: ProcessKind = .helper
    var detail: String?
}

struct AppGroup: Identifiable, Hashable {
    let id: String              // grouping key
    var name: String
    var bundlePath: String?
    var bundleID: String?
    var mainPID: pid_t
    var processes: [ProcessSample]
    /// Smoothed values for display.
    var cpu: Double = 0
    var gpu: Double = 0
    /// This sample's raw values, for charts.
    var rawCPU: Double = 0
    var rawGPU: Double = 0
    var memory: UInt64 = 0
    var power: Double = 0
    var threads: Int = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var isUserApp = false
    var restricted = false

    var isSuspended: Bool { !processes.isEmpty && processes.allSatisfy(\.isSuspended) }
}

struct BatteryInfo: Hashable {
    var percent: Double
    var isCharging: Bool
    var onAC: Bool
    var minutesRemaining: Int?
}

struct SystemSnapshot {
    var date = Date()
    var cpuUser: Double = 0      // 0...100 of the whole machine
    var cpuSystem: Double = 0
    var perCore: [Double] = []
    var gpu: Double?
    var gpuMemory: UInt64?
    var gpuName: String?
    var memUsed: UInt64 = 0
    var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var memCompressed: UInt64 = 0
    var memWired: UInt64 = 0
    var memApp: UInt64 = 0
    var swapUsed: UInt64 = 0
    var pressure: MemoryPressure = .normal
    var thermal: ProcessInfo.ThermalState = .nominal
    var netIn: Double = 0
    var netOut: Double = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var loadAverage: [Double] = [0, 0, 0]
    var battery: BatteryInfo?
    var processCount = 0
    var threadCount = 0
    var totalPower: Double = 0
    var cores: Int = ProcessInfo.processInfo.activeProcessorCount

    var cpuTotal: Double { cpuUser + cpuSystem }
    var memFraction: Double { memTotal == 0 ? 0 : Double(memUsed) / Double(memTotal) }
}

enum MemoryPressure: Int {
    case normal = 1, warning = 2, critical = 4
    var label: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Elevated"
        case .critical: return "Critical"
        }
    }
}

struct SeriesPoint: Identifiable, Hashable {
    let date: Date
    let value: Double
    var id: Date { date }
}

struct AppHistoryPoint: Hashable {
    let date: Date
    let cpu: Double
    let gpu: Double
    let memory: UInt64
}

enum MemoryAction: String, Codable, CaseIterable, Identifiable {
    case notify = "Notify me"
    case endLargest = "End largest process"
    case suspend = "Suspend app"
    case quit = "Quit app"
    var id: String { rawValue }
}

struct MemoryRule: Codable, Equatable {
    var limit: UInt64
    var action: MemoryAction
}

struct Notice: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let text: String
}
