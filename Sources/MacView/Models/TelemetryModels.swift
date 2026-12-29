import Foundation

// MARK: - Navigation

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case cpu = "CPU & Cores"
    case hardware = "Hardware & Caches"
    case gpuAne = "GPU & Neural Engine"
    case memory = "Memory & Bandwidth"
    case thermals = "Thermals, Fans & Power"
    case battery = "Battery"
    case mediaBuses = "Media, Buses & Audio"
    case disk = "Disk & Storage"
    case network = "Network"
    case kernel = "Kernel & IRQs"
    case processes = "Processes"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview:   return "gauge.with.dots.needle.67percent"
        case .cpu:        return "cpu"
        case .hardware:   return "memorychip"
        case .gpuAne:     return "sparkles.rectangle.stack"
        case .memory:     return "square.stack.3d.up"
        case .thermals:   return "thermometer.medium"
        case .battery:    return "battery.100percent"
        case .mediaBuses: return "film.stack"
        case .disk:       return "internaldrive"
        case .network:    return "network"
        case .kernel:     return "bolt.horizontal.circle"
        case .processes:  return "list.bullet.rectangle.portrait"
        }
    }

    private static let shortcutOrder: [Character] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "="]

    static func visibleCases(hasBattery: Bool) -> [SidebarSection] {
        allCases.filter { $0 != .battery || hasBattery }
    }

    static func shortcutKey(for section: SidebarSection, in sections: [SidebarSection]) -> Character? {
        guard let idx = sections.firstIndex(of: section), idx < shortcutOrder.count else { return nil }
        return shortcutOrder[idx]
    }

    static func forShortcutKey(_ key: Character, in sections: [SidebarSection]) -> SidebarSection? {
        guard let idx = shortcutOrder.firstIndex(of: key), idx < sections.count else { return nil }
        return sections[idx]
    }
}

enum PMUMode: Int32, CaseIterable, Identifiable {
    case allMux = 3
    case cache = 0
    case sources = 1
    case pipeline = 2
    case sme = 4

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .allMux:   return "All (Mux)"
        case .cache:    return "Caches"
        case .sources:  return "Load Sources"
        case .pipeline: return "Pipeline"
        case .sme:      return "Matrix (SME2)"
        }
    }

    var subtitle: String {
        switch self {
        case .allMux:   return "Round-robin across Caches, Load Sources, Pipeline & SME2"
        case .cache:    return "Dedicated L1I, L1D, L2, Writebacks & DRAM loads"
        case .sources:  return "Where load data comes from (Store, PL2, L2, Cluster, DRAM)"
        case .pipeline: return "Frontend/Backend stalls, Branches, TLB & Instruction mix"
        case .sme:      return "Apple Silicon SME2 matrix ALU, LD/ST, Streaming Mode & waits"
        }
    }
}

// MARK: - Static System Topology

struct PerfLevelInfo: Identifiable, Codable {
    let id: Int
    let name: String
    let physicalCPUs: Int
    let logicalCPUs: Int
    let l1iCacheBytes: UInt64
    let l1dCacheBytes: UInt64
    let l2CacheBytes: UInt64
    let cpusPerL2: Int
}

struct SystemHardwareInfo: Codable {
    var cpuBrand: String = "Apple Silicon"
    var modelID: String = ""
    var arch: String = "arm64"
    var osVersion: String = ""
    var gpuModel: String = ""
    var gpuCoreCount: Int = 0
    var totalMemoryBytes: UInt64 = 0
    var pageSizeBytes: UInt64 = 16384
    var cacheLineBytes: UInt64 = 128
    var physicalCPUCount: Int = 0
    var logicalCPUCount: Int = 0
    var perfLevels: [PerfLevelInfo] = []
    var hasSME: Bool = false
    var hasSME2: Bool = false
    var hasMTE: Bool = false
    var isAppleSilicon: Bool = true
    var kpepEventCount: Int = 0
    var kpepDBName: String = ""
}

// MARK: - CPU Telemetry

struct CoreCPUUsage: Identifiable, Codable {
    let id: Int
    let perfLevelName: String
    let userPercent: Double
    let systemPercent: Double
    let nicePercent: Double
    let idlePercent: Double

    var totalPercent: Double {
        min(100.0, max(0.0, userPercent + systemPercent + nicePercent))
    }
}

struct CPUClusterFrequency: Identifiable, Codable {
    var id: String { name }
    let name: String
    let frequencyMHz: Double
    let maxFrequencyMHz: Double
    let activeResidencyPercent: Double
}

struct CPUClusterStallMetric: Identifiable, Codable {
    var id: String { name }
    let name: String
    let mcacheStallPercent: Double
    let dramStallPercent: Double
    let coreBlockSlotPercent: Double
}

struct CPUMetrics: Codable {
    var totalPercent: Double = 0
    var userPercent: Double = 0
    var systemPercent: Double = 0
    var idlePercent: Double = 100
    var loadAvg1: Double = 0
    var loadAvg5: Double = 0
    var loadAvg15: Double = 0
    var uptimeSeconds: Double = 0
    var processCount: Int = 0
    var totalThreads: Int = 0
    var cores: [CoreCPUUsage] = []
    var clusters: [CPUClusterFrequency] = []
    var rootlessStalls: [CPUClusterStallMetric] = []
    // Non-root aggregate IPC from proc_pid_rusage across accessible processes
    var userProcessesIPC: Double = 0
    var userProcessesGIPS: Double = 0
    var userProcessesSampledCount: Int = 0
}

// MARK: - Memory & Bandwidth Telemetry

struct BandwidthChannelMetric: Identifiable, Codable {
    var id: String { "\(group)/\(subgroup)/\(name)" }
    let group: String
    let subgroup: String
    let name: String
    let unit: String
    let ratePerSec: Double
}

struct MemoryMetrics: Codable {
    var totalBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var inactiveBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var speculativeBytes: UInt64 = 0
    var compressorBytes: UInt64 = 0
    var compressedUncompressedBytes: UInt64 = 0
    var purgeableBytes: UInt64 = 0
    var externalBytes: UInt64 = 0 // File cache
    var internalBytes: UInt64 = 0 // App memory
    var freeBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var pressureLevel: Int = 1 // 1=Normal, 2=Warn, 4=Critical

    // Rates per second
    var pageinsPerSec: Double = 0
    var pageoutsPerSec: Double = 0
    var compressionsPerSec: Double = 0
    var decompressionsPerSec: Double = 0
    var faultsPerSec: Double = 0
    var cowFaultsPerSec: Double = 0
    var zeroFillsPerSec: Double = 0
    var swapinsPerSec: Double = 0
    var swapoutsPerSec: Double = 0

    // Hardware Memory Bandwidth (IOReport DCS/AMC/DRAM + PMU Cache-to-DRAM)
    var dramReadBytesPerSec: Double = 0
    var dramWriteBytesPerSec: Double = 0
    var dramTotalBytesPerSec: Double = 0
    var hasIOReportDramBW: Bool = false
    var pmuL1DMissBWBytesPerSec: Double = 0
    var pmuL1DWritebackBWBytesPerSec: Double = 0
    var pmuMemSysLoadBWBytesPerSec: Double = 0
    var bwChannels: [BandwidthChannelMetric] = []

    var usedBytes: UInt64 {
        internalBytes + wiredBytes + compressorBytes
    }

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, Double(usedBytes) * 100.0 / Double(totalBytes))
    }

    var compressionRatio: Double {
        guard compressorBytes > 0 else { return 0 }
        return Double(compressedUncompressedBytes) / Double(compressorBytes)
    }

    var pressureLabel: String {
        switch pressureLevel {
        case 1:  return "Nominal"
        case 2:  return "Warning"
        default: return "Critical"
        }
    }

    var effectiveBandwidthBytesPerSec: Double {
        if hasIOReportDramBW && dramTotalBytesPerSec > 0 {
            return dramTotalBytesPerSec
        }
        return pmuMemSysLoadBWBytesPerSec + pmuL1DWritebackBWBytesPerSec
    }
}

// MARK: - Disk & Storage Telemetry

struct DiskDeviceMetrics: Identifiable, Codable {
    var id: String { name }
    let name: String
    let readBytesPerSec: Double
    let writeBytesPerSec: Double
    let readIOPS: Double
    let writeIOPS: Double
    let avgReadLatencyMs: Double
    let avgWriteLatencyMs: Double
    let totalBytesRead: UInt64
    let totalBytesWritten: UInt64
    let errors: UInt64
}

struct VolumeMetrics: Identifiable, Codable {
    var id: String { mountPoint }
    let mountPoint: String
    let deviceName: String
    let fsType: String
    let totalBytes: UInt64
    let freeBytes: UInt64
    let availableBytes: UInt64

    var usedBytes: UInt64 {
        totalBytes > availableBytes ? (totalBytes - availableBytes) : 0
    }

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, Double(usedBytes) * 100.0 / Double(totalBytes))
    }
}

struct NVMeSmartMetric: Identifiable, Codable {
    var id: String { deviceName }
    let deviceName: String
    let temperatureC: Double
    let availableSparePercent: Int
    let availableSpareThresholdPercent: Int
    let percentageUsed: Int
    let bytesReadLifetime: UInt64
    let bytesWrittenLifetime: UInt64
    let hostReadCommands: UInt64
    let hostWriteCommands: UInt64
    let powerCycles: UInt64
    let powerOnHours: UInt64
    let unsafeShutdowns: UInt64
    let mediaErrors: UInt64
    let criticalWarning: UInt8
}

struct DiskMetrics: Codable {
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0
    var readIOPS: Double = 0
    var writeIOPS: Double = 0
    var avgReadLatencyMs: Double = 0
    var avgWriteLatencyMs: Double = 0
    var devices: [DiskDeviceMetrics] = []
    var volumes: [VolumeMetrics] = []
    var nvmeSmart: [NVMeSmartMetric] = []
    var purgeableBytes: UInt64 = 0
    var apfsSnapshots: [String] = []
}

// MARK: - Network Telemetry

struct NetworkInterfaceMetrics: Identifiable, Codable {
    var id: String { name }
    let name: String
    let ipv4: String
    let ipv6: String
    let isUp: Bool
    let isRunning: Bool
    let isLoopback: Bool
    let mtu: UInt32
    let baudrate: UInt64
    let rxBytesPerSec: Double
    let txBytesPerSec: Double
    let rxPacketsPerSec: Double
    let txPacketsPerSec: Double
    let totalRxBytes: UInt64
    let totalTxBytes: UInt64
    let errors: UInt64
    let drops: UInt64
}

struct NetworkProtocolMetrics: Codable {
    var valid: Bool = false
    var tcpTxPacketsPerSec: Double = 0
    var tcpRxPacketsPerSec: Double = 0
    var tcpRetransmitPacketsPerSec: Double = 0
    var tcpRetransmitPercent: Double = 0
    var tcpConnAttemptsPerSec: Double = 0
    var tcpDropsPerSec: Double = 0
    var udpRxPacketsPerSec: Double = 0
    var udpTxPacketsPerSec: Double = 0
    var udpDropsPerSec: Double = 0
    var ipRxPacketsPerSec: Double = 0
    var ipTxPacketsPerSec: Double = 0
    var totalTcpRetransmits: UInt64 = 0
    var totalTcpTxPackets: UInt64 = 0
}

struct WiFiStatusMetric: Codable {
    var connected: Bool = false
    var interfaceName: String = ""
    var ssid: String = ""
    var rssiDBm: Int = 0
    var noiseDBm: Int = 0
    var snrDB: Int = 0
    var txRateMbps: Double = 0
    var channel: Int = 0
    var band: String = ""
    var channelWidthMHz: Int = 0
}

struct NetProcessMetric: Identifiable, Codable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let rxBytesPerSec: Double
    let txBytesPerSec: Double
    let totalRxBytes: UInt64
    let totalTxBytes: UInt64
}

struct SocketMetric: Identifiable, Codable {
    var id: String { "\(pid)-\(proto)-\(localAddr):\(localPort)-\(remoteAddr):\(remotePort)-\(state)" }
    let pid: Int32
    let processName: String
    let proto: String
    let state: String
    let localAddr: String
    let localPort: UInt16
    let remoteAddr: String
    let remotePort: UInt16
}

struct WiFiAirtimeMetric: Codable {
    var valid: Bool = false
    var linkQuality: String = ""
    var phyMode: String = ""
    var nss: Int = 0
    var ccaTotalPercent: Double = 0
    var ccaIBSSPercent: Double = 0
    var ccaOBSSPercent: Double = 0
    var ccaInterferencePercent: Double = 0
    var linkOpenPercent: Double = 0
    var expectedLatencyMs: Double = 0
    var btCoexEnabled: Bool = false
    var btCoexTDM: Bool = false
}

struct NetworkMetrics: Codable {
    var rxBytesPerSec: Double = 0
    var txBytesPerSec: Double = 0
    var rxPacketsPerSec: Double = 0
    var txPacketsPerSec: Double = 0
    var totalRxBytes: UInt64 = 0
    var totalTxBytes: UInt64 = 0
    var interfaces: [NetworkInterfaceMetrics] = []
    var protocols: NetworkProtocolMetrics = NetworkProtocolMetrics()
    var wifi: WiFiStatusMetric = WiFiStatusMetric()
    var wifiAirtime: WiFiAirtimeMetric = WiFiAirtimeMetric()
    var topProcesses: [NetProcessMetric] = []
    var sockets: [SocketMetric] = []
}

// MARK: - GPU, Neural Engine & Power Telemetry

struct GPUProcessMetric: Identifiable, Codable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let api: String
    let gpuPercent: Double
    let totalGPUTimeSeconds: Double
}

struct GPUMetrics: Codable {
    var valid: Bool = false
    var model: String = ""
    var metalPlugin: String = ""
    var coreCount: Int = 0
    var deviceUtilizationPercent: Double = 0
    var rendererUtilizationPercent: Double = 0
    var tilerUtilizationPercent: Double = 0
    var frequencyMHz: Double = 0
    var maxFrequencyMHz: Double = 0
    var activeResidencyPercent: Double = 0
    var tempCelsius: Double = 0
    var agxWatts: Double = 0
    var afrWatts: Double = 0
    var inUseSystemMemoryBytes: UInt64 = 0
    var allocSystemMemoryBytes: UInt64 = 0
    var recommendedMaxWorkingSetBytes: UInt64 = 0
    var allocatedPBSizeBytes: UInt64 = 0
    var tiledSceneBytes: UInt64 = 0
    var splitSceneCount: UInt64 = 0
    var recoveryCount: UInt64 = 0

    // Fabric (AF BW) vs DRAM (DCS BW) Bandwidth
    var fabricReadBytesPerSec: Double = 0
    var fabricWriteBytesPerSec: Double = 0
    var fabricTotalBytesPerSec: Double = 0
    var dramReadBytesPerSec: Double = 0
    var dramWriteBytesPerSec: Double = 0
    var dramTotalBytesPerSec: Double = 0

    // Hardware Memory Latency (cycles) & Outstanding Transactions
    var memLatencyAvgCycles: Double = 0
    var memLatencyP95Cycles: Double = 0
    var memInFlightAvg: Double = 0
    var memInFlightP95: Double = 0

    // Per-Engine Queue Submission Rates (/sec)
    var computeCDMRate: Double = 0
    var geometryGTPRate: Double = 0
    var fragmentFRGRate: Double = 0
    var totalSubmissionsRate: Double = 0

    // Throttling, Health & Lost-Performance Reason
    var csThrottleDPERate: Double = 0
    var throttleTotalRate: Double = 0
    var lostPerfPercent: Double = 0
    var lostPerfReason: String = "NONE"
    var powerZone: String = "NO_ZONE"
    var uvWarnActive: Bool = false
    var restartsDelta: UInt64 = 0
    var killsDelta: UInt64 = 0
    var hasHWStats: Bool = false

    var topProcesses: [GPUProcessMetric] = []

    var totalWatts: Double { agxWatts + afrWatts }
    var slcAbsorptionPercent: Double {
        guard fabricTotalBytesPerSec > 0.05e9 else { return 0 }
        let ratio = 1.0 - (dramTotalBytesPerSec / fabricTotalBytesPerSec)
        return max(0, min(100, ratio * 100.0))
    }
}

struct ANEMetrics: Codable {
    var available: Bool = false
    var firmwareLoaded: Bool = false
    var isExclaveProxy: Bool = false
    var driverName: String = ""
    var matchedName: String = ""
    var hasHWStats: Bool = false

    // Dual-link Fabric & DRAM Bandwidth (bytes/sec)
    var fabricL0ReadBytesPerSec: Double = 0
    var fabricL0WriteBytesPerSec: Double = 0
    var fabricL1ReadBytesPerSec: Double = 0
    var fabricL1WriteBytesPerSec: Double = 0
    var dramL0ReadBytesPerSec: Double = 0
    var dramL0WriteBytesPerSec: Double = 0
    var dramL1ReadBytesPerSec: Double = 0
    var dramL1WriteBytesPerSec: Double = 0
    var socNIUplinkBytesPerSec: Double = 0

    var computeEngagementPercent: Double = 0
    var powerWatts: Double = 0

    // Voltage / Overdrive floor residency (%)
    var vminPercent: Double = 0
    var vnomPercent: Double = 0
    var vmaxPercent: Double = 0
    var vovdPercent: Double = 0

    // Hardware throttle active %
    var throttleHWPercent: Double = 0
    var throttlePPTPercent: Double = 0
    var throttleClkPercent: Double = 0
    var throttleSWPercent: Double = 0
    var powerThrottleRate: Double = 0

    var totalFabricBytesPerSec: Double {
        fabricL0ReadBytesPerSec + fabricL0WriteBytesPerSec + fabricL1ReadBytesPerSec + fabricL1WriteBytesPerSec
    }

    var totalDRAMBytesPerSec: Double {
        dramL0ReadBytesPerSec + dramL0WriteBytesPerSec + dramL1ReadBytesPerSec + dramL1WriteBytesPerSec
    }
}

struct PowerThermalMetrics: Codable {
    var hasPowerData: Bool = false
    var cpuWatts: Double = 0
    var gpuWatts: Double = 0
    var aneWatts: Double = 0
    var dramWatts: Double = 0
    var packageWatts: Double = 0
    var smcSystemWatts: Double = 0
    var smcDCInWatts: Double = 0
    var smcComputeWatts: Double = 0
    var powerSource: String = ""
    var hasBattery: Bool = false
    var isCharging: Bool = false
    var onACPower: Bool = true
    var batteryPercent: Int = 100
    var timeRemainingMinutes: Int = -1
    var thermalState: String = "Nominal"
    var thermalLevel: Int = 0
}

// MARK: - Hardware PMU Counters (kpc)

struct CorePMUMetric: Identifiable, Codable {
    let id: Int
    let perfLevelName: String
    let ipc: Double
    let effectiveGHz: Double
    let gips: Double
    let l1dHitRatePercent: Double
    let l1dMissMPKI: Double
    let l2HitRatePercent: Double
    let memsysLoadsPerSec: Double
    let branchMispredMPKI: Double
    let tlbDMissMPKI: Double
}

struct HardwarePMUMetrics: Codable {
    var isActive: Bool = false
    var isRootDirect: Bool = false
    var isHelperConnected: Bool = false
    var statusMessage: String = "Hardware PMU counters require Admin privileges"
    var dbName: String = ""
    var activeGroup: Int = 0
    var sampleDurationSec: Double = 1.0

    // Core Throughput
    var ipc: Double = 0
    var gips: Double = 0               // Billion instructions / sec
    var totalCyclesPerSec: Double = 0
    var effectiveAvgGHz: Double = 0

    // Cache Hierarchy
    var hasCacheGroup: Bool = false
    var l1dAccessesPerSec: Double = 0
    var l1dMissesPerSec: Double = 0
    var l1dHitRatePercent: Double = 0
    var l1dMissMPKI: Double = 0
    var l1dMissBandwidthBytesPerSec: Double = 0
    var l1dWritebacksPerSec: Double = 0
    var l1dWritebackBandwidthBytesPerSec: Double = 0

    var l1iAccessesPerSec: Double = 0
    var l1iMissesPerSec: Double = 0
    var l1iHitRatePercent: Double = 0
    var l1iMissMPKI: Double = 0

    var l2AccessesPerSec: Double = 0
    var l2MissesPerSec: Double = 0
    var l2HitRatePercent: Double = 0
    var l2MissMPKI: Double = 0

    // Load Data Sources & Coherency
    var hasSourcesGroup: Bool = false
    var ldSrcStoreFwdPerSec: Double = 0
    var ldSrcPL2PerSec: Double = 0
    var ldSrcSharedL2PerSec: Double = 0
    var ldSrcSameClusterPerSec: Double = 0
    var ldSrcOtherClusterPerSec: Double = 0
    var ldSrcMemsysDramPerSec: Double = 0
    var memsysLoadBandwidthBytesPerSec: Double = 0
    var atomicContentionFailsPerSec: Double = 0

    // Pipeline, Branches & TLB
    var hasPipelineGroup: Bool = false
    var branchesPerSec: Double = 0
    var branchMispredictsPerSec: Double = 0
    var branchAccuracyPercent: Double = 0
    var branchMispredMPKI: Double = 0
    var tlbDMissPerSec: Double = 0
    var tlbIMissPerSec: Double = 0
    var l2TlbDMissPerSec: Double = 0
    var tlbDMissMPKI: Double = 0
    var tlbIMissMPKI: Double = 0
    var frontendStallPercent: Double = 0
    var backendStallPercent: Double = 0
    var ldstSharePercent: Double = 0
    var simdSharePercent: Double = 0

    // SME2 Matrix Engine (Group 3)
    var hasSmeGroup: Bool = false
    var smeAluPerSec: Double = 0
    var smeLdPerSec: Double = 0
    var smeStPerSec: Double = 0
    var smeIntUopsPerSec: Double = 0
    var smeSmEnablesPerSec: Double = 0
    var smeCoreWaitPercent: Double = 0
    var smeLdBlockedPerSec: Double = 0
    var smeXpgPerSec: Double = 0
    var smeSharePercent: Double = 0

    var cores: [CorePMUMetric] = []
}

// MARK: - Thermals, Fans & Full SMC Power Rails

struct FanMetric: Identifiable, Codable {
    var id: Int { index }
    let index: Int
    let currentRPM: Double
    let targetRPM: Double
    let minRPM: Double
    let maxRPM: Double

    var speedPercent: Double {
        let range = max(1.0, maxRPM - minRPM)
        return max(0, min(100, ((currentRPM - minRPM) / range) * 100.0))
    }
}

struct TempSensorMetric: Identifiable, Codable {
    var id: String { key }
    let key: String
    let label: String
    let category: String
    let celsius: Double
}

struct PowerRailMetric: Identifiable, Codable {
    var id: String { key }
    let key: String
    let label: String
    let watts: Double
}

struct ThermalsAndFansMetrics: Codable {
    var valid: Bool = false
    var fans: [FanMetric] = []
    var temps: [TempSensorMetric] = []
    var rails: [PowerRailMetric] = []
    var cpuMaxTempC: Double = 0
    var gpuMaxTempC: Double = 0
    var nandMaxTempC: Double = 0
    var boardAvgTempC: Double = 0
    var cpuSpeedLimitPercent: Int = 100
    var cpuSchedulerLimitPercent: Int = 100
}

// MARK: - Battery & Charger Hardware Telemetry

struct BatteryCellMetric: Identifiable, Codable {
    var id: Int { bankIndex }
    let bankIndex: Int
    let voltageV: Double
    let qmaxMah: Int
    let presentDODPercent: Int
    let weightedRaMOhm: Int
    let cellCurrentMa: Int
    let hasCellCurrent: Bool
}

struct BatteryMetrics: Codable {
    var valid: Bool = false
    var hasBattery: Bool = false
    var externalConnected: Bool = false
    var externalChargeCapable: Bool = false
    var isCharging: Bool = false
    var fullyCharged: Bool = false
    var atCriticalLevel: Bool = false
    var optimizedChargingEngaged: Bool = false

    // Charge & Capacity
    var chargePercent: Int = 0
    var rawChargePercent: Double = 0
    var currentCapacityMah: Int = 0
    var maxCapacityMah: Int = 0
    var nominalCapacityMah: Int = 0
    var designCapacityMah: Int = 0
    var healthPercent: Double = 0
    var nominalHealthPercent: Double = 0
    var nominalPackVoltageV: Double = 0
    var currentEnergyWh: Double = 0
    var maxEnergyWh: Double = 0
    var designEnergyWh: Double = 0

    // Time Estimates (-1 if unknown / calculating)
    var timeRemainingMinutes: Int = -1
    var avgTimeToEmptyMinutes: Int = -1
    var avgTimeToFullMinutes: Int = -1

    // Live Electrical & Power Flow
    var voltageV: Double = 0
    var amperageMa: Int = 0
    var batteryPowerWatts: Double = 0
    var systemPowerInWatts: Double = 0
    var systemLoadWatts: Double = 0
    var systemVoltageInV: Double = 0
    var systemCurrentInMa: Double = 0
    var adapterEfficiencyLossWatts: Double = 0
    var hasPowerTelemetry: Bool = false

    // Thermal
    var temperatureC: Double = 0
    var virtualTemperatureC: Double = 0
    var lifetimeMinTempC: Double = 0
    var lifetimeMaxTempC: Double = 0
    var lifetimeAvgTempC: Double = 0

    // Lifecycle & Gas Gauge Diagnostics
    var cycleCount: Int = 0
    var designCycleCount: Int = 1000
    var permanentFailureStatus: Int = 0
    var dailyMinSoc: Int = 0
    var dailyMaxSoc: Int = 0
    var hasDailySoc: Bool = false
    var totalOperatingMinutes: UInt64 = 0
    var lifetimeMinVoltageV: Double = 0
    var lifetimeMaxVoltageV: Double = 0
    var lifetimeMaxChargeMa: Int = 0
    var lifetimeMaxDischargeMa: Int = 0
    var dataFlashWriteCount: UInt32 = 0
    var chemID: UInt32 = 0
    var gaugeFWVersion: UInt32 = 0
    var deviceName: String = ""
    var serial: String = ""
    var condition: String = "Normal"

    // Power Adapter & Charger
    var adapterConnected: Bool = false
    var adapterIsWireless: Bool = false
    var adapterWatts: Int = 0
    var adapterVoltageV: Double = 0
    var adapterCurrentMa: Int = 0
    var adapterID: Int = 0
    var adapterDescription: String = ""
    var chargerVoltageV: Double = 0
    var chargerCurrentMa: Int = 0
    var pmuConfiguredMa: Int = 0
    var pmuConfigurationMa: Int = 0
    var notChargingReason: Int = 0
    var slowChargingReason: Int = 0
    var chargerInhibitReason: Int = 0
    var timeThermallyLimitedSec: UInt32 = 0

    // Per-Cell / Per-Bank Diagnostics
    var cells: [BatteryCellMetric] = []
    var cellVoltageDeltaMv: Double = 0

    var effectiveHealthPercent: Double {
        nominalHealthPercent > 0 ? nominalHealthPercent : healthPercent
    }

    var stateLabel: String {
        if !hasBattery { return "AC Power" }
        if isCharging { return "Charging" }
        if fullyCharged && externalConnected { return "Fully Charged" }
        if externalConnected { return optimizedChargingEngaged ? "On Hold (Optimized)" : "AC Power (Not Charging)" }
        return "Discharging"
    }

    var shortBadge: String {
        if !hasBattery { return "AC" }
        if isCharging { return "CHARGING" }
        if fullyCharged && externalConnected { return "FULL" }
        if externalConnected { return "AC HOLD" }
        return "BATTERY"
    }

    var cycleLifePercent: Double {
        guard designCycleCount > 0 else { return 0 }
        return min(100.0, (Double(cycleCount) * 100.0) / Double(designCycleCount))
    }

    var operatingHours: Double {
        Double(totalOperatingMinutes) / 60.0
    }
}

// MARK: - Media Engines, Display, Buses & Audio

struct AudioDeviceMetric: Identifiable, Codable {
    var id: UInt32 { deviceID }
    let deviceID: UInt32
    let name: String
    let transport: String
    let isDefaultOutput: Bool
    let isDefaultInput: Bool
    let isRunning: Bool
    let hasOutput: Bool
    let hasInput: Bool
    let nominalSampleRateHz: Double
    let actualSampleRateHz: Double
    let channels: Int
    let bitsPerChannel: Int
    let bufferFrames: Int
    let latencyFrames: Int
    let safetyOffsetFrames: Int
    let totalLatencyMs: Double
    let pcmBitrateBps: Double
}

struct AudioProcessMetric: Identifiable, Codable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let isRunningOutput: Bool
    let isRunningInput: Bool
}

struct DisplayPipeMetric: Identifiable, Codable {
    var id: String { name }
    let name: String
    let liveFPS: Double
    let scanoutBytesPerSec: Double
    let aplAvg: Double
    let active: Bool
}

struct ConnectedDisplayMetric: Identifiable, Codable {
    var id: UInt32 { displayID }
    let displayID: UInt32
    var name: String
    let pixelWidth: Int
    let pixelHeight: Int
    var backingScale: Double
    let maxRefreshHz: Double
    var hdrHeadroom: Double
    var maxPotentialHDR: Double
    let isBuiltin: Bool
    let isMain: Bool
}

struct USBDeviceMetric: Identifiable, Codable {
    var id: String { "\(name)-\(locationID)" }
    let name: String
    let vendor: String
    let speedLabel: String
    let speedMbps: Double
    let locationID: UInt32
    let busPowerMa: Int
}

struct PCIeDeviceMetric: Identifiable, Codable {
    var id: String { "\(name)-\(vendorID)-\(deviceID)-\(linkGen)" }
    let name: String
    let vendorID: UInt16
    let deviceID: UInt16
    let linkGen: Int
    let linkWidth: Int
}

struct MediaBusAudioMetrics: Codable {
    var hasMediaStats: Bool = false
    var avdDecodeBytesPerSec: Double = 0
    var aveEncodeBytesPerSec: Double = 0
    var proResBytesPerSec: Double = 0
    var msrScalerBytesPerSec: Double = 0
    var scodecBytesPerSec: Double = 0
    var jpegBytesPerSec: Double = 0
    var displayInternalBytesPerSec: Double = 0
    var displayExternalBytesPerSec: Double = 0
    var displayPipes: [DisplayPipeMetric] = []
    var displays: [ConnectedDisplayMetric] = []

    var hasBusStats: Bool = false
    var tbATC0BytesPerSec: Double = 0
    var tbATC1BytesPerSec: Double = 0
    var tbATC2BytesPerSec: Double = 0
    var tbATC3BytesPerSec: Double = 0
    var pcieBytesPerSec: Double = 0
    var nvmeFabricBytesPerSec: Double = 0
    var pciePortsWatts: Double = 0
    var usbDevices: [USBDeviceMetric] = []
    var pcieDevices: [PCIeDeviceMetric] = []

    var hasAudioStats: Bool = false
    var audioSampleRateHz: Double = 0
    var audioInputDMAMargin: Double = 0
    var audioOutputDMAMargin: Double = 0
    var audioXRunsDelta: UInt64 = 0
    var audioDevices: [AudioDeviceMetric] = []
    var activeAudioProcesses: [AudioProcessMetric] = []

    var maxLiveDisplayFPS: Double {
        displayPipes.map(\.liveFPS).max() ?? 0
    }

    var primaryAudioDevice: AudioDeviceMetric? {
        if let activeOut = audioDevices.first(where: { $0.isRunning && $0.hasOutput }) { return activeOut }
        if let defOut = audioDevices.first(where: { $0.isDefaultOutput }) { return defOut }
        if let activeAny = audioDevices.first(where: { $0.isRunning }) { return activeAny }
        return audioDevices.first
    }

    var isAudioPlaying: Bool {
        audioDevices.contains(where: { $0.isRunning }) || !activeAudioProcesses.isEmpty
    }

    var effectiveAudioSampleRateHz: Double {
        if let dev = primaryAudioDevice, dev.nominalSampleRateHz > 0 { return dev.nominalSampleRateHz }
        return audioSampleRateHz
    }

    var totalMediaBytesPerSec: Double {
        avdDecodeBytesPerSec + aveEncodeBytesPerSec + proResBytesPerSec + msrScalerBytesPerSec + scodecBytesPerSec + jpegBytesPerSec
    }
    var totalDisplayBytesPerSec: Double {
        displayInternalBytesPerSec + displayExternalBytesPerSec
    }
    var totalThunderboltBytesPerSec: Double {
        tbATC0BytesPerSec + tbATC1BytesPerSec + tbATC2BytesPerSec + tbATC3BytesPerSec
    }
}

// MARK: - Kernel Activity & Hardware Interrupts

struct HardwareIRQMetric: Identifiable, Codable {
    var id: String { name }
    let name: String
    let firstLevelPerSec: Double
    let secondLevelPerSec: Double
    let handlerCpuUsPerSec: Double
    var totalPerSec: Double { firstLevelPerSec + secondLevelPerSec }
}

struct KernelMetrics: Codable {
    var valid: Bool = false
    var contextSwitchesPerSec: Double = 0
    var machSyscallsPerSec: Double = 0
    var unixSyscallsPerSec: Double = 0
    var pageFaultsPerSec: Double = 0
    var runnableThreads: Int = 0
    var totalOpenFDs: Int = 0
    var totalIRQPerSec: Double = 0
    var irqs: [HardwareIRQMetric] = []
}

// MARK: - Process Activity Monitor

struct ProcessEntry: Identifiable, Codable {
    var id: Int32 { pid }
    let pid: Int32
    let ppid: Int32
    let uid: UInt32
    let user: String
    let name: String
    let path: String
    let threads: Int
    let cpuPercent: Double
    let gpuPercent: Double
    let gpuTimeSeconds: Double
    let memoryFootprintBytes: UInt64
    let rssBytes: UInt64
    let virtualBytes: UInt64
    let wiredBytes: UInt64
    let diskReadBytesPerSec: Double
    let diskWriteBytesPerSec: Double
    let totalDiskReadBytes: UInt64
    let totalDiskWriteBytes: UInt64
    let instructionsPerSec: Double
    let cyclesPerSec: Double
    let ipc: Double
    let totalInstructions: UInt64
    let totalCycles: UInt64
    let idleWakeupsPerSec: Double
    let openFDCount: Int
    let energyImpact: Double
    let pageins: UInt64
    let rusageValid: Bool

    var effectiveMemoryBytes: UInt64 {
        memoryFootprintBytes > 0 ? memoryFootprintBytes : rssBytes
    }
}

// MARK: - Deep Process Inspector & System Anomalies

struct ProcessThreadMetric: Identifiable, Codable {
    var id: UInt64 { threadID }
    let threadID: UInt64
    let name: String
    let cpuUsagePercent: Double
    let userTimeMs: Double
    let systemTimeMs: Double
    let priority: Int
    let runState: String
}

struct ProcessFDMetric: Identifiable, Codable {
    var id: Int { fd }
    let fd: Int
    let kind: String
    let path: String
}

struct ProcessDetailInfo: Codable {
    let pid: Int32
    let cmdline: String
    let peakMemoryBytes: UInt64
    let logicalWritesBytes: UInt64
    let physicalWritesBytes: UInt64
    let interruptWakeups: UInt64
    let threads: [ProcessThreadMetric]
    let openFDs: [ProcessFDMetric]

    var writeAmplification: Double {
        guard logicalWritesBytes > 4096, physicalWritesBytes > 0 else { return 0 }
        return Double(physicalWritesBytes) / Double(logicalWritesBytes)
    }
}

struct AnomalyEvent: Identifiable, Codable {
    let id: UUID
    let timestamp: Date
    let category: String   // "Thermal", "GPU", "Memory", "Audio", "Network"
    let severity: String   // "Warning", "Critical"
    let title: String
    let detail: String

    init(timestamp: Date = Date(), category: String, severity: String, title: String, detail: String) {
        self.id = UUID()
        self.timestamp = timestamp
        self.category = category
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

// MARK: - Time-Series History

struct HistoryPoint: Identifiable, Codable {
    var id = UUID()
    let timestamp: Date
    let cpuTotal: Double
    let cpuUser: Double
    let cpuSystem: Double
    let memoryUsedPercent: Double
    let memoryBandwidthGBs: Double
    let dramReadGBs: Double
    let dramWriteGBs: Double
    let diskReadMBs: Double
    let diskWriteMBs: Double
    let diskTotalIOPS: Double
    let netRxMBs: Double
    let netTxMBs: Double
    let gpuPercent: Double
    let gpuRendererPercent: Double
    let gpuTilerPercent: Double
    let gpuFabricGBs: Double
    let gpuDramGBs: Double
    let gpuMemLatencyCyc: Double
    let gpuMemLatencyP95Cyc: Double
    let gpuAgxWatts: Double
    let gpuAfrWatts: Double
    let aneFabricGBs: Double
    let aneDramGBs: Double
    let aneEngagementPercent: Double
    let packageWatts: Double
    let cpuWatts: Double
    let gpuWatts: Double
    let smcComputeWatts: Double
    let smcMemVRWatts: Double
    let cpuMaxTempC: Double
    let gpuTempC: Double
    let batteryChargeWatts: Double
    let batteryDischargeWatts: Double
    let batterySystemInWatts: Double
    let batterySystemLoadWatts: Double
    let batteryTempC: Double
    let batteryVoltageV: Double
    let totalIRQPerSec: Double
    let contextSwitchesPerSec: Double
    let mediaTotalGBs: Double
    let displayTotalGBs: Double
    let ipc: Double
    let l1dHitRate: Double
    let l1iHitRate: Double
    let l2HitRate: Double
    let branchAccuracy: Double
}

struct ExportSnapshot: Codable {
    let capturedAt: Date
    let hardware: SystemHardwareInfo
    let cpu: CPUMetrics
    let memory: MemoryMetrics
    let disk: DiskMetrics
    let network: NetworkMetrics
    let gpu: GPUMetrics
    let ane: ANEMetrics
    let thermals: ThermalsAndFansMetrics
    let battery: BatteryMetrics
    let mediaBuses: MediaBusAudioMetrics
    let kernel: KernelMetrics
    let power: PowerThermalMetrics
    let pmu: HardwarePMUMetrics
    let topProcesses: [ProcessEntry]
}
