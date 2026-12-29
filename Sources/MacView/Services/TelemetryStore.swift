import Foundation
import SwiftUI
import AppKit
import Darwin
import CMacViewBridge

private struct PrevProcState {
    let cpuTimeNs: UInt64
    let diskRead: UInt64
    let diskWrite: UInt64
    let instructions: UInt64
    let cycles: UInt64
    let idleWakeups: UInt64
}

private struct PrevDiskState {
    let bytesRead: UInt64
    let bytesWritten: UInt64
    let opsRead: UInt64
    let opsWritten: UInt64
    let readTimeNs: UInt64
    let writeTimeNs: UInt64
}

private struct PrevNetIfaceState {
    let ibytes: UInt64
    let obytes: UInt64
    let ipackets: UInt64
    let opackets: UInt64
}

private struct SampleFrame: Sendable {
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
    let processes: [ProcessEntry]
    let historyPoint: HistoryPoint
}

/// Non-main-actor background sampler accessed exclusively on its dedicated serial queue.
private final class BackgroundTelemetrySampler: @unchecked Sendable {
    private var ioreportCtx: OpaquePointer?
    private var nstatCtx: OpaquePointer?
    private var aneInfo = mv_ane_info_t()
    private var prevCPU: mv_cpu_snapshot_t?
    private var prevMem: mv_memory_snapshot_t?
    private var prevDisks: [String: PrevDiskState] = [:]
    private var prevNetIfaces: [String: PrevNetIfaceState] = [:]
    private var prevNetProto: mv_net_protocol_t?
    private var prevProcs: [Int32: PrevProcState] = [:]
    private var prevGPUProcs: [Int32: UInt64] = [:]
    private var prevNetProcs: [Int32: (rx: UInt64, tx: UInt64)] = [:]
    private var prevKernel: mv_kernel_activity_t?
    private var cachedGPUProcs: [GPUProcessMetric] = []
    private var cachedGPUProcMap: [Int32: (pct: Double, totalSec: Double)] = [:]
    private var cachedNetProcs: [NetProcessMetric] = []
    private var cachedSockets: [SocketMetric] = []
    private var cachedWiFi = WiFiStatusMetric()
    private var cachedAudioDevices: [AudioDeviceMetric] = []
    private var cachedAudioProcs: [AudioProcessMetric] = []
    private var cachedNVMeSmart: [NVMeSmartMetric] = []
    private var cachedPurgeableBytes: UInt64 = 0
    private var cachedAPFSSnapshots: [String] = []
    private var cachedDisplays: [ConnectedDisplayMetric] = []
    private var cachedUSBDevices: [USBDeviceMetric] = []
    private var cachedPCIeDevices: [PCIeDeviceMetric] = []
    private var cachedThermals = ThermalsAndFansMetrics()
    private var cachedBattery = BatteryMetrics()
    private var cachedKernel = KernelMetrics()
    private var cachedProcEntries: [ProcessEntry] = []
    private var cachedTotalThreads: Int = 0
    private var cachedTotalOpenFDs: Int = 0
    private var cachedUserIPC: Double = 0
    private var cachedUserGIPS: Double = 0
    private var cachedUserSampledCount: Int = 0
    private var cachedVolumes: [VolumeMetrics] = []
    private var lastProcSampleTime: CFAbsoluteTime = 0
    private var lastSlowSampleTime: CFAbsoluteTime = 0
    private var lastSmartSampleTime: CFAbsoluteTime = 0
    private var prevSampleTime: CFAbsoluteTime = 0
    private let coreLevelNames: [String]
    private let cacheLineBytes: Double
    private let pmuClient: PMUHelperClient

    init(coreLevelNames: [String], cacheLineBytes: UInt64, pmuClient: PMUHelperClient) {
        self.coreLevelNames = coreLevelNames
        self.cacheLineBytes = Double(cacheLineBytes > 0 ? cacheLineBytes : 128)
        self.pmuClient = pmuClient
        self.ioreportCtx = mv_ioreport_create()
        self.nstatCtx = mv_nstat_create()
        _ = mv_get_ane_info(&self.aneInfo)
    }

    deinit {
        if let ctx = ioreportCtx {
            mv_ioreport_destroy(ctx)
        }
        if let nctx = nstatCtx {
            mv_nstat_destroy(nctx)
        }
    }

    func collectFrame() -> SampleFrame {
        let now = CFAbsoluteTimeGetCurrent()
        let dt = prevSampleTime > 0 ? max(0.02, now - prevSampleTime) : 1.0
        prevSampleTime = now

        // 1. CPU
        var cpuSnap = mv_cpu_snapshot_t()
        let hasCPU = mv_sample_cpu(&cpuSnap)

        // 2. Memory
        var memSnap = mv_memory_snapshot_t()
        let hasMem = mv_sample_memory(&memSnap)

        // 3. Disks (& throttled Volumes)
        var diskSnap = mv_disk_snapshot_t()
        let hasDisk = mv_sample_disks(&diskSnap)

        let shouldSampleHeavy = (lastProcSampleTime == 0) || ((now - lastProcSampleTime) >= 0.48)
        var volSnap = mv_volumes_snapshot_t()
        let sampledVols = shouldSampleHeavy && mv_sample_volumes(&volSnap)

        // 4. Network
        var netSnap = mv_net_snapshot_t()
        let hasNet = mv_sample_network(&netSnap)

        // 5. GPU & Power status
        var gpuSnap = mv_gpu_snapshot_t()
        _ = mv_sample_gpu(&gpuSnap)
        var pwrStatus = mv_power_status_t()
        _ = mv_sample_power_status(&pwrStatus)

        // 6. IOReport (Frequencies, Power Watts, DRAM Bandwidth)
        var iorSnap = mv_ioreport_sample_t()
        var hasIOR = false
        if let ctx = ioreportCtx {
            hasIOR = mv_ioreport_sample(ctx, &iorSnap)
        }

        // 7. Hardware PMU (kpc)
        let pmuWire = pmuClient.latestDirectOrRemoteSample()
        let pmuConnected = pmuClient.isConnected
        let pmuDirect = pmuClient.isDirectRoot
        let pmuStatusMsg = pmuClient.status

        // 8. Processes & Per-Process GPU usage (throttled to <= ~2 Hz so 0.1s chart mode stays ultra-lightweight!)
        let maxProcs = 1024
        var rawProcs: [mv_process_info_t] = []
        var procCount = 0
        let procDt = lastProcSampleTime > 0 ? max(0.05, now - lastProcSampleTime) : dt
        if shouldSampleHeavy {
            rawProcs = [mv_process_info_t](repeating: mv_process_info_t(), count: maxProcs)
            procCount = Int(mv_sample_processes(&rawProcs, UInt32(maxProcs)))

            // Sample per-process GPU time from IOAccelerator AGXDeviceUserClient children
            var rawGPUProcs = [mv_gpu_proc_t](repeating: mv_gpu_proc_t(), count: Int(MV_MAX_GPU_PROCS))
            let gCount = Int(mv_sample_gpu_processes(&rawGPUProcs, UInt32(MV_MAX_GPU_PROCS)))
            var nextPrevGPU: [Int32: UInt64] = [:]
            var gpuMetricsList: [GPUProcessMetric] = []
            var gpuMap: [Int32: (pct: Double, totalSec: Double)] = [:]
            for i in 0..<gCount {
                let gp = rawGPUProcs[i]
                var gpuPct = 0.0
                if let prevNs = prevGPUProcs[gp.pid], gp.accumulated_gpu_time_ns >= prevNs {
                    gpuPct = min(100.0, (Double(gp.accumulated_gpu_time_ns - prevNs) / (procDt * 1e9)) * 100.0)
                }
                nextPrevGPU[gp.pid] = gp.accumulated_gpu_time_ns
                let totalSec = Double(gp.accumulated_gpu_time_ns) / 1e9
                gpuMap[gp.pid] = (gpuPct, totalSec)
                gpuMetricsList.append(GPUProcessMetric(
                    pid: gp.pid,
                    name: Self.cStr(gp.name),
                    api: Self.cStr(gp.api),
                    gpuPercent: gpuPct,
                    totalGPUTimeSeconds: totalSec
                ))
            }
            prevGPUProcs = nextPrevGPU
            cachedGPUProcMap = gpuMap
            cachedGPUProcs = gpuMetricsList.sorted {
                if abs($0.gpuPercent - $1.gpuPercent) > 0.05 { return $0.gpuPercent > $1.gpuPercent }
                return $0.totalGPUTimeSeconds > $1.totalGPUTimeSeconds
            }

            // Per-process network traffic via NetworkStatistics.framework
            if let nctx = nstatCtx {
                var rawNP = [mv_net_proc_t](repeating: mv_net_proc_t(), count: Int(MV_MAX_NET_PROCS))
                let npCnt = Int(mv_nstat_sample(nctx, &rawNP, UInt32(MV_MAX_NET_PROCS)))
                var nextNP: [Int32: (rx: UInt64, tx: UInt64)] = [:]
                var npList: [NetProcessMetric] = []
                for i in 0..<npCnt {
                    let np = rawNP[i]
                    var rxRate = 0.0, txRate = 0.0
                    if let prev = prevNetProcs[np.pid] {
                        rxRate = Self.rate(np.rx_bytes, prev.rx, procDt)
                        txRate = Self.rate(np.tx_bytes, prev.tx, procDt)
                    }
                    nextNP[np.pid] = (np.rx_bytes, np.tx_bytes)
                    npList.append(NetProcessMetric(
                        pid: np.pid,
                        name: Self.cStr(np.name),
                        rxBytesPerSec: rxRate,
                        txBytesPerSec: txRate,
                        totalRxBytes: np.rx_bytes,
                        totalTxBytes: np.tx_bytes
                    ))
                }
                prevNetProcs = nextNP
                cachedNetProcs = npList.sorted {
                    let a = $0.rxBytesPerSec + $0.txBytesPerSec
                    let b = $1.rxBytesPerSec + $1.txBytesPerSec
                    if abs(a - b) > 100 { return a > b }
                    return ($0.totalRxBytes + $0.totalTxBytes) > ($1.totalRxBytes + $1.totalTxBytes)
                }
            }

            // Kernel scheduler counters (context switches, Mach/BSD syscalls, faults)
            var kernSnap = mv_kernel_activity_t()
            if mv_sample_kernel_activity(&kernSnap) && kernSnap.valid {
                var km = KernelMetrics()
                km.valid = true
                km.runnableThreads = Int(kernSnap.runnable_threads)
                if let prevK = prevKernel {
                    km.contextSwitchesPerSec = Self.rate(kernSnap.context_switches, prevK.context_switches, procDt)
                    km.machSyscallsPerSec = Self.rate(kernSnap.mach_syscalls, prevK.mach_syscalls, procDt)
                    km.unixSyscallsPerSec = Self.rate(kernSnap.unix_syscalls, prevK.unix_syscalls, procDt)
                    km.pageFaultsPerSec = Self.rate(kernSnap.page_faults, prevK.page_faults, procDt)
                }
                prevKernel = kernSnap
                cachedKernel = km
            }

            lastProcSampleTime = now
        }

        // Slow (~1 Hz) sensors: SMC Thermals/Fans/Rails, Wi-Fi PHY, Active Sockets
        let shouldSampleSlow = (lastSlowSampleTime == 0) || ((now - lastSlowSampleTime) >= 0.95)
        if shouldSampleSlow {
            lastSlowSampleTime = now

            var smc = mv_smc_telemetry_t()
            if mv_sample_smc_telemetry(&smc) {
                var th = ThermalsAndFansMetrics()
                th.valid = smc.valid
                th.cpuMaxTempC = smc.cpu_max_temp_c
                th.gpuMaxTempC = smc.gpu_max_temp_c
                th.nandMaxTempC = smc.nand_max_temp_c
                th.boardAvgTempC = smc.board_avg_temp_c
                th.cpuSpeedLimitPercent = Int(smc.cpu_speed_limit_pct)
                th.cpuSchedulerLimitPercent = Int(smc.cpu_scheduler_limit_pct)

                var fanList: [FanMetric] = []
                let fc = min(Int(smc.fan_count), Int(MV_MAX_FANS))
                withUnsafePointer(to: &smc.fans) { ptr in
                    ptr.withMemoryRebound(to: mv_fan_info_t.self, capacity: Int(MV_MAX_FANS)) { arr in
                        for i in 0..<fc {
                            let f = arr[i]
                            fanList.append(FanMetric(index: Int(f.index), currentRPM: f.current_rpm, targetRPM: f.target_rpm, minRPM: f.min_rpm, maxRPM: f.max_rpm))
                        }
                    }
                }
                th.fans = fanList

                var tempList: [TempSensorMetric] = []
                let tc = min(Int(smc.temp_count), Int(MV_MAX_TEMP_SENSORS))
                withUnsafePointer(to: &smc.temps) { ptr in
                    ptr.withMemoryRebound(to: mv_temp_sensor_t.self, capacity: Int(MV_MAX_TEMP_SENSORS)) { arr in
                        for i in 0..<tc {
                            let t = arr[i]
                            tempList.append(TempSensorMetric(key: Self.cStr(t.key), label: Self.cStr(t.label), category: Self.cStr(t.category), celsius: t.celsius))
                        }
                    }
                }
                th.temps = tempList.sorted { $0.celsius > $1.celsius }

                var railList: [PowerRailMetric] = []
                let rc = min(Int(smc.rail_count), Int(MV_MAX_POWER_RAILS))
                withUnsafePointer(to: &smc.rails) { ptr in
                    ptr.withMemoryRebound(to: mv_power_rail_t.self, capacity: Int(MV_MAX_POWER_RAILS)) { arr in
                        for i in 0..<rc {
                            let r = arr[i]
                            railList.append(PowerRailMetric(key: Self.cStr(r.key), label: Self.cStr(r.label), watts: r.watts))
                        }
                    }
                }
                th.rails = railList
                cachedThermals = th
            }

            if let bm = Self.sampleBatteryMetrics() {
                cachedBattery = bm
            }

            var wf = mv_wifi_status_t()
            if mv_sample_wifi(&wf) {
                cachedWiFi = WiFiStatusMetric(
                    connected: wf.connected,
                    interfaceName: Self.cStr(wf.interface_name),
                    ssid: Self.cStr(wf.ssid),
                    rssiDBm: Int(wf.rssi_dbm),
                    noiseDBm: Int(wf.noise_dbm),
                    snrDB: Int(wf.snr_db),
                    txRateMbps: wf.tx_rate_mbps,
                    channel: Int(wf.channel),
                    band: Self.cStr(wf.band),
                    channelWidthMHz: Int(wf.channel_width_mhz)
                )
            }

            var rawSocks = [mv_socket_info_t](repeating: mv_socket_info_t(), count: Int(MV_MAX_SOCKETS))
            let sCnt = Int(mv_sample_sockets(&rawSocks, UInt32(MV_MAX_SOCKETS)))
            var sockList: [SocketMetric] = []
            sockList.reserveCapacity(sCnt)
            for i in 0..<sCnt {
                let s = rawSocks[i]
                sockList.append(SocketMetric(
                    pid: s.pid,
                    processName: Self.cStr(s.process_name),
                    proto: Self.cStr(s.proto),
                    state: Self.cStr(s.state),
                    localAddr: Self.cStr(s.local_addr),
                    localPort: s.local_port,
                    remoteAddr: Self.cStr(s.remote_addr),
                    remotePort: s.remote_port
                ))
            }
            cachedSockets = sockList

            var caSnap = mv_coreaudio_snapshot_t()
            if mv_sample_coreaudio(&caSnap) && caSnap.valid {
                var devList: [AudioDeviceMetric] = []
                let dc = min(Int(caSnap.device_count), Int(MV_MAX_AUDIO_DEVICES))
                withUnsafePointer(to: &caSnap.devices) { ptr in
                    ptr.withMemoryRebound(to: mv_audio_device_t.self, capacity: Int(MV_MAX_AUDIO_DEVICES)) { arr in
                        for i in 0..<dc {
                            let d = arr[i]
                            devList.append(AudioDeviceMetric(
                                deviceID: d.device_id,
                                name: Self.cStr(d.name),
                                transport: Self.cStr(d.transport),
                                isDefaultOutput: d.is_default_output,
                                isDefaultInput: d.is_default_input,
                                isRunning: d.is_running,
                                hasOutput: d.has_output,
                                hasInput: d.has_input,
                                nominalSampleRateHz: d.nominal_sample_rate_hz,
                                actualSampleRateHz: d.actual_sample_rate_hz,
                                channels: Int(d.channels),
                                bitsPerChannel: Int(d.bits_per_channel),
                                bufferFrames: Int(d.buffer_frames),
                                latencyFrames: Int(d.latency_frames),
                                safetyOffsetFrames: Int(d.safety_offset_frames),
                                totalLatencyMs: d.total_latency_ms,
                                pcmBitrateBps: d.pcm_bitrate_bps
                            ))
                        }
                    }
                }
                // Sort active devices first, then default output, then by name
                cachedAudioDevices = devList.sorted { a, b in
                    if a.isRunning != b.isRunning { return a.isRunning }
                    if a.isDefaultOutput != b.isDefaultOutput { return a.isDefaultOutput }
                    return a.name < b.name
                }

                var apList: [AudioProcessMetric] = []
                let pc = min(Int(caSnap.active_proc_count), Int(MV_MAX_AUDIO_PROCS))
                withUnsafePointer(to: &caSnap.active_procs) { ptr in
                    ptr.withMemoryRebound(to: mv_audio_proc_t.self, capacity: Int(MV_MAX_AUDIO_PROCS)) { arr in
                        for i in 0..<pc {
                            let p = arr[i]
                            apList.append(AudioProcessMetric(
                                pid: p.pid,
                                name: Self.cStr(p.name),
                                isRunningOutput: p.is_running_output,
                                isRunningInput: p.is_running_input
                            ))
                        }
                    }
                }
                cachedAudioProcs = apList
            }
        }

        // Very slow (~5s): NVMe SSD SMART health & wear
        if lastSmartSampleTime == 0 || (now - lastSmartSampleTime) >= 5.0 {
            lastSmartSampleTime = now
            var rawSmart = [mv_nvme_smart_t](repeating: mv_nvme_smart_t(), count: Int(MV_MAX_NVME_SMART))
            let nSmart = Int(mv_sample_nvme_smart(&rawSmart, UInt32(MV_MAX_NVME_SMART)))
            var smList: [NVMeSmartMetric] = []
            for i in 0..<nSmart {
                let s = rawSmart[i]
                if !s.valid { continue }
                smList.append(NVMeSmartMetric(
                    deviceName: Self.cStr(s.device_name),
                    temperatureC: s.temperature_c,
                    availableSparePercent: Int(s.available_spare_pct),
                    availableSpareThresholdPercent: Int(s.available_spare_threshold_pct),
                    percentageUsed: Int(s.percentage_used),
                    bytesReadLifetime: s.bytes_read_lifetime,
                    bytesWrittenLifetime: s.bytes_written_lifetime,
                    hostReadCommands: s.host_read_commands,
                    hostWriteCommands: s.host_write_commands,
                    powerCycles: s.power_cycles,
                    powerOnHours: s.power_on_hours,
                    unsafeShutdowns: s.unsafe_shutdowns,
                    mediaErrors: s.media_errors,
                    criticalWarning: s.critical_warning
                ))
            }
            cachedNVMeSmart = smList

            var stExtra = mv_storage_extra_t()
            if mv_sample_storage_extra(&stExtra) {
                cachedPurgeableBytes = stExtra.purgeable_bytes
                var snaps: [String] = []
                let sc = min(Int(stExtra.snapshot_count), Int(MV_MAX_SNAPSHOTS))
                withUnsafeBytes(of: &stExtra.snapshots) { raw in
                    for i in 0..<sc {
                        let off = i * 96
                        if off + 96 <= raw.count {
                            let slice = raw.baseAddress!.advanced(by: off).assumingMemoryBound(to: CChar.self)
                            let s = String(cString: slice)
                            if !s.isEmpty { snaps.append(s) }
                        }
                    }
                }
                cachedAPFSSnapshots = snaps
            }

            var rawDisp = [mv_display_info_t](repeating: mv_display_info_t(), count: Int(MV_MAX_DISPLAYS))
            let nDisp = Int(mv_sample_displays(&rawDisp, UInt32(MV_MAX_DISPLAYS)))
            cachedDisplays = (0..<nDisp).map { i in
                let d = rawDisp[i]
                return ConnectedDisplayMetric(
                    displayID: d.display_id,
                    name: Self.cStr(d.name),
                    pixelWidth: Int(d.pixel_width),
                    pixelHeight: Int(d.pixel_height),
                    backingScale: 2.0,
                    maxRefreshHz: d.max_refresh_hz,
                    hdrHeadroom: 1.0,
                    maxPotentialHDR: 1.0,
                    isBuiltin: d.is_builtin,
                    isMain: d.is_main
                )
            }

            var rawUSB = [mv_usb_device_t](repeating: mv_usb_device_t(), count: Int(MV_MAX_USB_DEVICES))
            let nUSB = Int(mv_sample_usb_devices(&rawUSB, UInt32(MV_MAX_USB_DEVICES)))
            cachedUSBDevices = (0..<nUSB).map { i in
                let u = rawUSB[i]
                return USBDeviceMetric(
                    name: Self.cStr(u.name),
                    vendor: Self.cStr(u.vendor),
                    speedLabel: Self.cStr(u.speed_label),
                    speedMbps: u.speed_mbps,
                    locationID: u.location_id,
                    busPowerMa: Int(u.bus_power_ma)
                )
            }.sorted { $0.speedMbps > $1.speedMbps }

            var rawPCIe = [mv_pcie_device_t](repeating: mv_pcie_device_t(), count: Int(MV_MAX_PCIE_DEVICES))
            let nPCIe = Int(mv_sample_pcie_devices(&rawPCIe, UInt32(MV_MAX_PCIE_DEVICES)))
            cachedPCIeDevices = (0..<nPCIe).map { i in
                let p = rawPCIe[i]
                return PCIeDeviceMetric(
                    name: Self.cStr(p.name),
                    vendorID: p.vendor_id,
                    deviceID: p.device_id,
                    linkGen: Int(p.link_gen),
                    linkWidth: Int(p.link_width)
                )
            }
        }

        var newCPU = CPUMetrics()
        if hasCPU {
            newCPU.loadAvg1 = cpuSnap.load_avg.0
            newCPU.loadAvg5 = cpuSnap.load_avg.1
            newCPU.loadAvg15 = cpuSnap.load_avg.2
            newCPU.uptimeSeconds = cpuSnap.uptime_seconds
            newCPU.processCount = Int(cpuSnap.process_count)

            let nCores = min(Int(cpuSnap.core_count), Int(MV_MAX_CORES))
            var sumUser: Double = 0
            var sumSys: Double = 0
            var sumIdle: Double = 0
            var coreList: [CoreCPUUsage] = []

            if var prev = prevCPU {
                withUnsafePointer(to: &cpuSnap.cores) { cPtr in
                    cPtr.withMemoryRebound(to: mv_cpu_ticks_t.self, capacity: Int(MV_MAX_CORES)) { currArr in
                        withUnsafePointer(to: &prev.cores) { pPtr in
                            pPtr.withMemoryRebound(to: mv_cpu_ticks_t.self, capacity: Int(MV_MAX_CORES)) { prevArr in
                                for i in 0..<nCores {
                                    let dUser = currArr[i].user >= prevArr[i].user ? currArr[i].user - prevArr[i].user : 0
                                    let dSys  = currArr[i].system >= prevArr[i].system ? currArr[i].system - prevArr[i].system : 0
                                    let dIdle = currArr[i].idle >= prevArr[i].idle ? currArr[i].idle - prevArr[i].idle : 0
                                    let dNice = currArr[i].nice >= prevArr[i].nice ? currArr[i].nice - prevArr[i].nice : 0
                                    let tot = Double(dUser + dSys + dIdle + dNice)
                                    let uPct = tot > 0 ? (Double(dUser) * 100.0 / tot) : 0
                                    let sPct = tot > 0 ? (Double(dSys) * 100.0 / tot) : 0
                                    let nPct = tot > 0 ? (Double(dNice) * 100.0 / tot) : 0
                                    let iPct = tot > 0 ? (Double(dIdle) * 100.0 / tot) : 100

                                    sumUser += uPct + nPct
                                    sumSys += sPct
                                    sumIdle += iPct

                                    let lvlName = i < coreLevelNames.count ? coreLevelNames[i] : "CPU"
                                    coreList.append(CoreCPUUsage(
                                        id: i,
                                        perfLevelName: lvlName,
                                        userPercent: uPct,
                                        systemPercent: sPct,
                                        nicePercent: nPct,
                                        idlePercent: iPct
                                    ))
                                }
                            }
                        }
                    }
                }
                if nCores > 0 {
                    newCPU.userPercent = sumUser / Double(nCores)
                    newCPU.systemPercent = sumSys / Double(nCores)
                    newCPU.idlePercent = sumIdle / Double(nCores)
                    newCPU.totalPercent = min(100.0, newCPU.userPercent + newCPU.systemPercent)
                }
            }
            newCPU.cores = coreList
            prevCPU = cpuSnap
        }

        // Attach IOReport cluster frequencies
        if hasIOR && iorSnap.cluster_count > 0 {
            var clusters: [CPUClusterFrequency] = []
            let count = min(Int(iorSnap.cluster_count), Int(MV_MAX_CLUSTERS))
            withUnsafePointer(to: &iorSnap.clusters) { ptr in
                ptr.withMemoryRebound(to: mv_cluster_freq_t.self, capacity: Int(MV_MAX_CLUSTERS)) { arr in
                    for i in 0..<count {
                        let cl = arr[i]
                        clusters.append(CPUClusterFrequency(
                            name: Self.cStr(cl.name),
                            frequencyMHz: cl.frequency_mhz,
                            maxFrequencyMHz: cl.max_frequency_mhz,
                            activeResidencyPercent: cl.active_residency_pct
                        ))
                    }
                }
            }
            newCPU.clusters = clusters
        }

        // Attach rootless PMP0 CPU Cluster Memory/DRAM Stalls
        if hasIOR && iorSnap.cpu_stall_cluster_count > 0 {
            var stalls: [CPUClusterStallMetric] = []
            let sc = min(Int(iorSnap.cpu_stall_cluster_count), Int(MV_MAX_CPU_STALL_CLUSTERS))
            withUnsafePointer(to: &iorSnap.cpu_stall_clusters) { ptr in
                ptr.withMemoryRebound(to: mv_cpu_stall_cluster_t.self, capacity: Int(MV_MAX_CPU_STALL_CLUSTERS)) { arr in
                    for i in 0..<sc {
                        let raw = arr[i]
                        stalls.append(CPUClusterStallMetric(
                            name: Self.cStr(raw.name),
                            mcacheStallPercent: raw.mcache_stall_pct,
                            dramStallPercent: raw.dram_stall_pct,
                            coreBlockSlotPercent: raw.core_block_slot_pct
                        ))
                    }
                }
            }
            newCPU.rootlessStalls = stalls
        }

        // Build Process list & aggregate user-process hardware IPC (or reuse cached between heavy ticks)
        var procEntries: [ProcessEntry] = cachedProcEntries
        if shouldSampleHeavy {
            procEntries = []
            procEntries.reserveCapacity(procCount)
            var nextPrevProcs: [Int32: PrevProcState] = [:]
            var totalThreads = 0
            var totalOpenFDs = 0
            var aggProcInstrDelta: Double = 0
            var aggProcCyclesDelta: Double = 0
            var sampledIPCProcs = 0

            for i in 0..<procCount {
                let p = rawProcs[i]
                totalThreads += Int(p.thread_count)
                totalOpenFDs += max(0, Int(p.open_fd_count))
                let cpuNs = p.user_time_ns + p.system_time_ns

                var cpuPct = 0.0
                var dReadRate = 0.0
                var dWriteRate = 0.0
                var instrRate = 0.0
                var cyclesRate = 0.0
                var procIPC = 0.0
                var wakeRate = 0.0

                if let prev = prevProcs[p.pid] {
                    if cpuNs >= prev.cpuTimeNs {
                        cpuPct = (Double(cpuNs - prev.cpuTimeNs) / (procDt * 1e9)) * 100.0
                    }
                    if p.disk_read_bytes >= prev.diskRead {
                        dReadRate = Double(p.disk_read_bytes - prev.diskRead) / procDt
                    }
                    if p.disk_write_bytes >= prev.diskWrite {
                        dWriteRate = Double(p.disk_write_bytes - prev.diskWrite) / procDt
                    }
                    if p.rusage_valid && p.instructions >= prev.instructions && p.cycles >= prev.cycles {
                        let di = Double(p.instructions - prev.instructions)
                        let dc = Double(p.cycles - prev.cycles)
                        instrRate = di / procDt
                        cyclesRate = dc / procDt
                        if dc > 1000 {
                            procIPC = di / dc
                            aggProcInstrDelta += di
                            aggProcCyclesDelta += dc
                            sampledIPCProcs += 1
                        }
                    }
                    if p.idle_wakeups >= prev.idleWakeups {
                        wakeRate = Double(p.idle_wakeups - prev.idleWakeups) / procDt
                    }
                }

                nextPrevProcs[p.pid] = PrevProcState(
                    cpuTimeNs: cpuNs,
                    diskRead: p.disk_read_bytes,
                    diskWrite: p.disk_write_bytes,
                    instructions: p.instructions,
                    cycles: p.cycles,
                    idleWakeups: p.idle_wakeups
                )

                let gpuStats = cachedGPUProcMap[p.pid]
                let gPct = gpuStats?.pct ?? 0.0
                let energyImpact = cpuPct + (0.04 * wakeRate) + (0.35 * gPct)
                procEntries.append(ProcessEntry(
                    pid: p.pid,
                    ppid: p.ppid,
                    uid: p.uid,
                    user: Self.cStr(p.user),
                    name: Self.cStr(p.name),
                    path: Self.cStr(p.path),
                    threads: Int(p.thread_count),
                    cpuPercent: cpuPct,
                    gpuPercent: gPct,
                    gpuTimeSeconds: gpuStats?.totalSec ?? 0.0,
                    memoryFootprintBytes: p.phys_footprint_bytes,
                    rssBytes: p.rss_bytes,
                    virtualBytes: p.virtual_bytes,
                    wiredBytes: p.wired_bytes,
                    diskReadBytesPerSec: dReadRate,
                    diskWriteBytesPerSec: dWriteRate,
                    totalDiskReadBytes: p.disk_read_bytes,
                    totalDiskWriteBytes: p.disk_write_bytes,
                    instructionsPerSec: instrRate,
                    cyclesPerSec: cyclesRate,
                    ipc: procIPC,
                    totalInstructions: p.instructions,
                    totalCycles: p.cycles,
                    idleWakeupsPerSec: wakeRate,
                    openFDCount: max(0, Int(p.open_fd_count)),
                    energyImpact: energyImpact,
                    pageins: p.pageins,
                    rusageValid: p.rusage_valid
                ))
            }
            prevProcs = nextPrevProcs
            cachedProcEntries = procEntries
            cachedTotalThreads = totalThreads
            cachedTotalOpenFDs = totalOpenFDs
            cachedUserSampledCount = sampledIPCProcs
            if aggProcCyclesDelta > 0 {
                cachedUserIPC = aggProcInstrDelta / aggProcCyclesDelta
                cachedUserGIPS = (aggProcInstrDelta / procDt) / 1e9
            } else {
                cachedUserIPC = 0
                cachedUserGIPS = 0
            }
        }

        newCPU.totalThreads = cachedTotalThreads
        newCPU.userProcessesSampledCount = cachedUserSampledCount
        newCPU.userProcessesIPC = cachedUserIPC
        newCPU.userProcessesGIPS = cachedUserGIPS

        // Build Memory Metrics
        var newMem = MemoryMetrics()
        if hasMem {
            newMem.totalBytes = memSnap.total_bytes
            newMem.activeBytes = memSnap.active_bytes
            newMem.inactiveBytes = memSnap.inactive_bytes
            newMem.wiredBytes = memSnap.wired_bytes
            newMem.speculativeBytes = memSnap.speculative_bytes
            newMem.compressorBytes = memSnap.compressor_bytes
            newMem.compressedUncompressedBytes = memSnap.compressed_uncompressed_bytes
            newMem.purgeableBytes = memSnap.purgeable_bytes
            newMem.externalBytes = memSnap.external_bytes
            newMem.internalBytes = memSnap.internal_bytes
            newMem.freeBytes = memSnap.free_bytes
            newMem.swapTotalBytes = memSnap.swap_total_bytes
            newMem.swapUsedBytes = memSnap.swap_used_bytes
            newMem.pressureLevel = Int(memSnap.memory_pressure_level)

            if let prev = prevMem {
                newMem.pageinsPerSec = Self.rate(memSnap.pageins, prev.pageins, dt)
                newMem.pageoutsPerSec = Self.rate(memSnap.pageouts, prev.pageouts, dt)
                newMem.compressionsPerSec = Self.rate(memSnap.compressions, prev.compressions, dt)
                newMem.decompressionsPerSec = Self.rate(memSnap.decompressions, prev.decompressions, dt)
                newMem.faultsPerSec = Self.rate(memSnap.faults, prev.faults, dt)
                newMem.cowFaultsPerSec = Self.rate(memSnap.cow_faults, prev.cow_faults, dt)
                newMem.zeroFillsPerSec = Self.rate(memSnap.zero_fills, prev.zero_fills, dt)
                newMem.swapinsPerSec = Self.rate(memSnap.swapins, prev.swapins, dt)
                newMem.swapoutsPerSec = Self.rate(memSnap.swapouts, prev.swapouts, dt)
            }
            prevMem = memSnap
        }

        if hasIOR {
            newMem.hasIOReportDramBW = iorSnap.has_dram_bw
            newMem.dramReadBytesPerSec = iorSnap.dram_read_bytes_per_sec
            newMem.dramWriteBytesPerSec = iorSnap.dram_write_bytes_per_sec
            newMem.dramTotalBytesPerSec = iorSnap.dram_total_bytes_per_sec

            var chans: [BandwidthChannelMetric] = []
            let cnt = min(Int(iorSnap.bw_channel_count), Int(MV_MAX_BW_CHANNELS))
            withUnsafePointer(to: &iorSnap.bw_channels) { ptr in
                ptr.withMemoryRebound(to: mv_bw_channel_t.self, capacity: Int(MV_MAX_BW_CHANNELS)) { arr in
                    for i in 0..<cnt {
                        let bc = arr[i]
                        chans.append(BandwidthChannelMetric(
                            group: Self.cStr(bc.group),
                            subgroup: Self.cStr(bc.subgroup),
                            name: Self.cStr(bc.name),
                            unit: Self.cStr(bc.unit),
                            ratePerSec: bc.rate_per_sec
                        ))
                    }
                }
            }
            newMem.bwChannels = chans
        }

        // Build Disk Metrics
        var newDisk = DiskMetrics()
        if hasDisk {
            var devList: [DiskDeviceMetrics] = []
            var nextDisks: [String: PrevDiskState] = [:]
            var totReadBps = 0.0, totWriteBps = 0.0, totReadIOPS = 0.0, totWriteIOPS = 0.0
            var totReadTimeNs = 0.0, totWriteTimeNs = 0.0, totReadOps = 0.0, totWriteOps = 0.0

            let cnt = min(Int(diskSnap.device_count), Int(MV_MAX_DISKS))
            withUnsafePointer(to: &diskSnap.devices) { ptr in
                ptr.withMemoryRebound(to: mv_disk_device_t.self, capacity: Int(MV_MAX_DISKS)) { arr in
                    for i in 0..<cnt {
                        let d = arr[i]
                        let name = Self.cStr(d.name)
                        var rBps = 0.0, wBps = 0.0, rIOPS = 0.0, wIOPS = 0.0, rLat = 0.0, wLat = 0.0
                        if let prev = prevDisks[name] {
                            rBps = Self.rate(d.bytes_read, prev.bytesRead, dt)
                            wBps = Self.rate(d.bytes_written, prev.bytesWritten, dt)
                            rIOPS = Self.rate(d.ops_read, prev.opsRead, dt)
                            wIOPS = Self.rate(d.ops_written, prev.opsWritten, dt)
                            let dROps = d.ops_read >= prev.opsRead ? Double(d.ops_read - prev.opsRead) : 0
                            let dWOps = d.ops_written >= prev.opsWritten ? Double(d.ops_written - prev.opsWritten) : 0
                            let dRT = d.read_time_ns >= prev.readTimeNs ? Double(d.read_time_ns - prev.readTimeNs) : 0
                            let dWT = d.write_time_ns >= prev.writeTimeNs ? Double(d.write_time_ns - prev.writeTimeNs) : 0
                            if dROps > 0 { rLat = (dRT / dROps) / 1e6 }
                            if dWOps > 0 { wLat = (dWT / dWOps) / 1e6 }
                            totReadTimeNs += dRT
                            totWriteTimeNs += dWT
                            totReadOps += dROps
                            totWriteOps += dWOps
                        }
                        nextDisks[name] = PrevDiskState(
                            bytesRead: d.bytes_read,
                            bytesWritten: d.bytes_written,
                            opsRead: d.ops_read,
                            opsWritten: d.ops_written,
                            readTimeNs: d.read_time_ns,
                            writeTimeNs: d.write_time_ns
                        )
                        totReadBps += rBps
                        totWriteBps += wBps
                        totReadIOPS += rIOPS
                        totWriteIOPS += wIOPS
                        devList.append(DiskDeviceMetrics(
                            name: name,
                            readBytesPerSec: rBps,
                            writeBytesPerSec: wBps,
                            readIOPS: rIOPS,
                            writeIOPS: wIOPS,
                            avgReadLatencyMs: rLat,
                            avgWriteLatencyMs: wLat,
                            totalBytesRead: d.bytes_read,
                            totalBytesWritten: d.bytes_written,
                            errors: d.errors_read + d.errors_written
                        ))
                    }
                }
            }
            prevDisks = nextDisks
            newDisk.devices = devList
            newDisk.readBytesPerSec = totReadBps
            newDisk.writeBytesPerSec = totWriteBps
            newDisk.readIOPS = totReadIOPS
            newDisk.writeIOPS = totWriteIOPS
            if totReadOps > 0 { newDisk.avgReadLatencyMs = (totReadTimeNs / totReadOps) / 1e6 }
            if totWriteOps > 0 { newDisk.avgWriteLatencyMs = (totWriteTimeNs / totWriteOps) / 1e6 }
        }

        // Graceful fallback: if IOBlockStorageDriver stats are unavailable (e.g. sandboxed),
        // aggregate live disk I/O from per-process rusage counters.
        if newDisk.devices.isEmpty {
            let pRead = procEntries.reduce(0.0) { $0 + $1.diskReadBytesPerSec }
            let pWrite = procEntries.reduce(0.0) { $0 + $1.diskWriteBytesPerSec }
            newDisk.readBytesPerSec = pRead
            newDisk.writeBytesPerSec = pWrite
        }

        // Volumes (reuse cached between throttled ticks)
        if sampledVols {
            var vols: [VolumeMetrics] = []
            let vCnt = min(Int(volSnap.volume_count), Int(MV_MAX_VOLUMES))
            withUnsafePointer(to: &volSnap.volumes) { ptr in
                ptr.withMemoryRebound(to: mv_volume_info_t.self, capacity: Int(MV_MAX_VOLUMES)) { arr in
                    for i in 0..<vCnt {
                        let v = arr[i]
                        vols.append(VolumeMetrics(
                            mountPoint: Self.cStr(v.mount_point),
                            deviceName: Self.cStr(v.device_name),
                            fsType: Self.cStr(v.fs_type),
                            totalBytes: v.total_bytes,
                            freeBytes: v.free_bytes,
                            availableBytes: v.available_bytes
                        ))
                    }
                }
            }
            cachedVolumes = vols
        }
        newDisk.volumes = cachedVolumes
        newDisk.nvmeSmart = cachedNVMeSmart
        newDisk.purgeableBytes = cachedPurgeableBytes
        newDisk.apfsSnapshots = cachedAPFSSnapshots

        // Build Network Metrics
        var newNet = NetworkMetrics()
        if hasNet {
            var ifList: [NetworkInterfaceMetrics] = []
            var nextIfaces: [String: PrevNetIfaceState] = [:]
            var totRxBps = 0.0, totTxBps = 0.0, totRxPps = 0.0, totTxPps = 0.0
            var totRxBytes: UInt64 = 0, totTxBytes: UInt64 = 0

            let cnt = min(Int(netSnap.iface_count), Int(MV_MAX_IFACES))
            withUnsafePointer(to: &netSnap.ifaces) { ptr in
                ptr.withMemoryRebound(to: mv_net_iface_t.self, capacity: Int(MV_MAX_IFACES)) { arr in
                    for i in 0..<cnt {
                        let f = arr[i]
                        let name = Self.cStr(f.name)
                        var rxBps = 0.0, txBps = 0.0, rxPps = 0.0, txPps = 0.0
                        if let prev = prevNetIfaces[name] {
                            rxBps = Self.rate(f.ibytes, prev.ibytes, dt)
                            txBps = Self.rate(f.obytes, prev.obytes, dt)
                            rxPps = Self.rate(f.ipackets, prev.ipackets, dt)
                            txPps = Self.rate(f.opackets, prev.opackets, dt)
                        }
                        nextIfaces[name] = PrevNetIfaceState(
                            ibytes: f.ibytes, obytes: f.obytes, ipackets: f.ipackets, opackets: f.opackets
                        )
                        if !f.is_loopback && f.is_up {
                            totRxBps += rxBps
                            totTxBps += txBps
                            totRxPps += rxPps
                            totTxPps += txPps
                            totRxBytes += f.ibytes
                            totTxBytes += f.obytes
                        }
                        ifList.append(NetworkInterfaceMetrics(
                            name: name,
                            ipv4: Self.cStr(f.ipv4),
                            ipv6: Self.cStr(f.ipv6),
                            isUp: f.is_up,
                            isRunning: f.is_running,
                            isLoopback: f.is_loopback,
                            mtu: f.mtu,
                            baudrate: f.baudrate,
                            rxBytesPerSec: rxBps,
                            txBytesPerSec: txBps,
                            rxPacketsPerSec: rxPps,
                            txPacketsPerSec: txPps,
                            totalRxBytes: f.ibytes,
                            totalTxBytes: f.obytes,
                            errors: f.ierrors + f.oerrors,
                            drops: f.iqdrops
                        ))
                    }
                }
            }
            prevNetIfaces = nextIfaces
            newNet.interfaces = ifList.sorted {
                ($0.rxBytesPerSec + $0.txBytesPerSec) > ($1.rxBytesPerSec + $1.txBytesPerSec)
            }
            newNet.rxBytesPerSec = totRxBps
            newNet.txBytesPerSec = totTxBps
            newNet.rxPacketsPerSec = totRxPps
            newNet.txPacketsPerSec = totTxPps
            newNet.totalRxBytes = totRxBytes
            newNet.totalTxBytes = totTxBytes
            newNet.wifi = cachedWiFi
        if hasIOR && iorSnap.wifi_airtime.valid {
            let wa = iorSnap.wifi_airtime
            newNet.wifiAirtime = WiFiAirtimeMetric(
                valid: true,
                linkQuality: Self.cStr(wa.link_quality),
                phyMode: Self.cStr(wa.phy_mode),
                nss: Int(wa.nss),
                ccaTotalPercent: wa.cca_total_pct,
                ccaIBSSPercent: wa.cca_ibss_pct,
                ccaOBSSPercent: wa.cca_obss_pct,
                ccaInterferencePercent: wa.cca_interference_pct,
                linkOpenPercent: wa.link_open_pct,
                expectedLatencyMs: wa.expected_latency_ms,
                btCoexEnabled: wa.bt_coex_enabled,
                btCoexTDM: wa.bt_coex_tdm
            )
        }
            newNet.topProcesses = cachedNetProcs
            newNet.sockets = cachedSockets

            if netSnap.protocols.valid {
                var pm = NetworkProtocolMetrics()
                pm.valid = true
                pm.totalTcpRetransmits = netSnap.protocols.tcp_retransmit_packets
                pm.totalTcpTxPackets = netSnap.protocols.tcp_tx_packets
                if let prev = prevNetProto, prev.valid {
                    pm.tcpTxPacketsPerSec = Self.rate(netSnap.protocols.tcp_tx_packets, prev.tcp_tx_packets, dt)
                    pm.tcpRxPacketsPerSec = Self.rate(netSnap.protocols.tcp_rx_packets, prev.tcp_rx_packets, dt)
                    pm.tcpRetransmitPacketsPerSec = Self.rate(netSnap.protocols.tcp_retransmit_packets, prev.tcp_retransmit_packets, dt)
                    if pm.tcpTxPacketsPerSec > 0 {
                        pm.tcpRetransmitPercent = min(100.0, (pm.tcpRetransmitPacketsPerSec * 100.0) / pm.tcpTxPacketsPerSec)
                    } else if pm.totalTcpTxPackets > 0 {
                        pm.tcpRetransmitPercent = min(100.0, (Double(pm.totalTcpRetransmits) * 100.0) / Double(pm.totalTcpTxPackets))
                    }
                    pm.tcpConnAttemptsPerSec = Self.rate(netSnap.protocols.tcp_conn_attempts, prev.tcp_conn_attempts, dt)
                    pm.tcpDropsPerSec = Self.rate(netSnap.protocols.tcp_drops, prev.tcp_drops, dt)
                    pm.udpRxPacketsPerSec = Self.rate(netSnap.protocols.udp_rx_packets, prev.udp_rx_packets, dt)
                    pm.udpTxPacketsPerSec = Self.rate(netSnap.protocols.udp_tx_packets, prev.udp_tx_packets, dt)
                    pm.udpDropsPerSec = Self.rate(netSnap.protocols.udp_drops, prev.udp_drops, dt)
                    pm.ipRxPacketsPerSec = Self.rate(netSnap.protocols.ip_rx_packets, prev.ip_rx_packets, dt)
                    pm.ipTxPacketsPerSec = Self.rate(netSnap.protocols.ip_tx_packets, prev.ip_tx_packets, dt)
                }
                prevNetProto = netSnap.protocols
                newNet.protocols = pm
            }
        }

        // Build GPU, Neural Engine & Power Metrics
        var newGPU = GPUMetrics()
        newGPU.valid = gpuSnap.valid
        newGPU.model = Self.cStr(gpuSnap.model)
        newGPU.metalPlugin = Self.cStr(gpuSnap.metal_plugin)
        newGPU.coreCount = Int(gpuSnap.core_count)
        newGPU.deviceUtilizationPercent = gpuSnap.device_utilization_pct
        newGPU.rendererUtilizationPercent = gpuSnap.renderer_utilization_pct
        newGPU.tilerUtilizationPercent = gpuSnap.tiler_utilization_pct
        newGPU.inUseSystemMemoryBytes = gpuSnap.in_use_system_memory_bytes
        newGPU.allocSystemMemoryBytes = gpuSnap.alloc_system_memory_bytes
        newGPU.recommendedMaxWorkingSetBytes = gpuSnap.recommended_max_working_set_bytes
        newGPU.allocatedPBSizeBytes = gpuSnap.allocated_pb_size_bytes
        newGPU.tiledSceneBytes = gpuSnap.tiled_scene_bytes
        newGPU.splitSceneCount = gpuSnap.split_scene_count
        newGPU.recoveryCount = gpuSnap.recovery_count
        newGPU.topProcesses = cachedGPUProcs

        var newANE = ANEMetrics()
        newANE.available = aneInfo.available
        newANE.firmwareLoaded = aneInfo.firmware_loaded
        newANE.isExclaveProxy = aneInfo.is_exclave_proxy
        newANE.driverName = Self.cStr(aneInfo.driver_name)
        newANE.matchedName = Self.cStr(aneInfo.matched_name)

        if hasIOR {
            newGPU.frequencyMHz = iorSnap.gpu_frequency_mhz
            newGPU.maxFrequencyMHz = iorSnap.gpu_max_frequency_mhz
            newGPU.activeResidencyPercent = iorSnap.gpu_active_residency_pct
            newGPU.tempCelsius = iorSnap.gpu_temp_celsius
            newGPU.agxWatts = iorSnap.gpu_agx_watts
            newGPU.afrWatts = iorSnap.gpu_afr_watts
            newGPU.fabricReadBytesPerSec = iorSnap.gpu_fabric_read_bps
            newGPU.fabricWriteBytesPerSec = iorSnap.gpu_fabric_write_bps
            newGPU.fabricTotalBytesPerSec = iorSnap.gpu_fabric_total_bps
            newGPU.dramReadBytesPerSec = iorSnap.gpu_dram_read_bps
            newGPU.dramWriteBytesPerSec = iorSnap.gpu_dram_write_bps
            newGPU.dramTotalBytesPerSec = iorSnap.gpu_dram_total_bps
            newGPU.memLatencyAvgCycles = iorSnap.gpu_mem_latency_avg_cycles
            newGPU.memLatencyP95Cycles = iorSnap.gpu_mem_latency_p95_cycles
            newGPU.memInFlightAvg = iorSnap.gpu_mem_inflight_avg
            newGPU.memInFlightP95 = iorSnap.gpu_mem_inflight_p95
            newGPU.computeCDMRate = iorSnap.gpu_compute_cdm_rate
            newGPU.geometryGTPRate = iorSnap.gpu_geometry_gtp_rate
            newGPU.fragmentFRGRate = iorSnap.gpu_fragment_frg_rate
            newGPU.totalSubmissionsRate = iorSnap.gpu_total_submissions_rate
            newGPU.csThrottleDPERate = iorSnap.gpu_cs_throttle_dpe_rate
            newGPU.throttleTotalRate = iorSnap.gpu_throttle_total_rate
            newGPU.lostPerfPercent = iorSnap.gpu_lost_perf_pct
            newGPU.lostPerfReason = Self.cStr(iorSnap.gpu_lost_perf_reason)
            newGPU.powerZone = Self.cStr(iorSnap.gpu_power_zone)
            newGPU.uvWarnActive = iorSnap.gpu_uv_warn_active
            newGPU.restartsDelta = iorSnap.gpu_restarts_delta
            newGPU.killsDelta = iorSnap.gpu_kills_delta
            newGPU.hasHWStats = iorSnap.has_gpu_hw_stats

            newANE.hasHWStats = iorSnap.has_ane_hw_stats
            newANE.fabricL0ReadBytesPerSec = iorSnap.ane_fabric_l0_read_bps
            newANE.fabricL0WriteBytesPerSec = iorSnap.ane_fabric_l0_write_bps
            newANE.fabricL1ReadBytesPerSec = iorSnap.ane_fabric_l1_read_bps
            newANE.fabricL1WriteBytesPerSec = iorSnap.ane_fabric_l1_write_bps
            newANE.dramL0ReadBytesPerSec = iorSnap.ane_dram_l0_read_bps
            newANE.dramL0WriteBytesPerSec = iorSnap.ane_dram_l0_write_bps
            newANE.dramL1ReadBytesPerSec = iorSnap.ane_dram_l1_read_bps
            newANE.dramL1WriteBytesPerSec = iorSnap.ane_dram_l1_write_bps
            newANE.socNIUplinkBytesPerSec = iorSnap.ane_soc_ni_uplink_bps
            newANE.computeEngagementPercent = iorSnap.ane_compute_engagement_pct
            newANE.powerWatts = iorSnap.ane_watts
            newANE.vminPercent = iorSnap.ane_vmin_pct
            newANE.vnomPercent = iorSnap.ane_vnom_pct
            newANE.vmaxPercent = iorSnap.ane_vmax_pct
            newANE.vovdPercent = iorSnap.ane_vovd_pct
            newANE.throttleHWPercent = iorSnap.ane_throttle_hw_pct
            newANE.throttlePPTPercent = iorSnap.ane_throttle_ppt_pct
            newANE.throttleClkPercent = iorSnap.ane_throttle_clk_pct
            newANE.throttleSWPercent = iorSnap.ane_throttle_sw_pct
            newANE.powerThrottleRate = iorSnap.ane_power_throttle_rate
        }

        // Build Media, Buses & Audio Metrics
        var newMedia = MediaBusAudioMetrics()
        if hasIOR {
            newMedia.hasMediaStats = iorSnap.has_media_stats
            newMedia.avdDecodeBytesPerSec = iorSnap.media_avd_bps
            newMedia.aveEncodeBytesPerSec = iorSnap.media_ave_bps
            newMedia.proResBytesPerSec = iorSnap.media_prores_bps
            newMedia.msrScalerBytesPerSec = iorSnap.media_msr_bps
            newMedia.scodecBytesPerSec = iorSnap.media_scodec_bps
            newMedia.jpegBytesPerSec = iorSnap.media_jpeg_bps
            newMedia.displayInternalBytesPerSec = iorSnap.display_int_bps
            newMedia.displayExternalBytesPerSec = iorSnap.display_ext_bps

            newMedia.hasBusStats = iorSnap.has_bus_stats
            newMedia.tbATC0BytesPerSec = iorSnap.bus_tb_atc0_bps
            newMedia.tbATC1BytesPerSec = iorSnap.bus_tb_atc1_bps
            newMedia.tbATC2BytesPerSec = iorSnap.bus_tb_atc2_bps
            newMedia.tbATC3BytesPerSec = iorSnap.bus_tb_atc3_bps
            newMedia.pcieBytesPerSec = iorSnap.bus_pcie_bps
            newMedia.nvmeFabricBytesPerSec = iorSnap.bus_nvme_ans_bps
            newMedia.pciePortsWatts = iorSnap.pcie_ports_watts

            newMedia.hasAudioStats = iorSnap.has_audio_stats || !cachedAudioDevices.isEmpty
            newMedia.audioSampleRateHz = iorSnap.audio_sample_rate_hz
            newMedia.audioInputDMAMargin = iorSnap.audio_input_dma_margin
            newMedia.audioOutputDMAMargin = iorSnap.audio_output_dma_margin
            newMedia.audioXRunsDelta = iorSnap.audio_xruns_delta

            if iorSnap.display_pipe_count > 0 {
                var pipes: [DisplayPipeMetric] = []
                let dpc = min(Int(iorSnap.display_pipe_count), Int(MV_MAX_DISPLAYS))
                withUnsafePointer(to: &iorSnap.display_pipes) { ptr in
                    ptr.withMemoryRebound(to: mv_display_pipe_t.self, capacity: Int(MV_MAX_DISPLAYS)) { arr in
                        for i in 0..<dpc {
                            let dp = arr[i]
                            pipes.append(DisplayPipeMetric(
                                name: Self.cStr(dp.name),
                                liveFPS: dp.live_fps,
                                scanoutBytesPerSec: dp.scanout_bps,
                                aplAvg: dp.apl_avg,
                                active: dp.active
                            ))
                        }
                    }
                }
                newMedia.displayPipes = pipes
            }
        }
        newMedia.displays = cachedDisplays
        newMedia.usbDevices = cachedUSBDevices
        newMedia.pcieDevices = cachedPCIeDevices
        newMedia.audioDevices = cachedAudioDevices
        newMedia.activeAudioProcesses = cachedAudioProcs
        if !cachedAudioDevices.isEmpty {
            newMedia.hasAudioStats = true
        }

        // Build Kernel & Hardware IRQs Metrics
        var newKernel = cachedKernel
        newKernel.totalOpenFDs = cachedTotalOpenFDs
        if hasIOR && iorSnap.irq_count > 0 {
            var irqList: [HardwareIRQMetric] = []
            let ic = min(Int(iorSnap.irq_count), Int(MV_MAX_IRQS))
            var totIRQ = 0.0
            withUnsafePointer(to: &iorSnap.irqs) { ptr in
                ptr.withMemoryRebound(to: mv_irq_stat_t.self, capacity: Int(MV_MAX_IRQS)) { arr in
                    for i in 0..<ic {
                        let raw = arr[i]
                        let m = HardwareIRQMetric(
                            name: Self.cStr(raw.name),
                            firstLevelPerSec: raw.first_level_rate,
                            secondLevelPerSec: raw.second_level_rate,
                            handlerCpuUsPerSec: raw.handler_cpu_us_per_sec
                        )
                        totIRQ += m.totalPerSec
                        if m.totalPerSec > 0.1 {
                            irqList.append(m)
                        }
                    }
                }
            }
            newKernel.irqs = irqList.sorted { $0.totalPerSec > $1.totalPerSec }
            newKernel.totalIRQPerSec = totIRQ
        }

        var newPower = PowerThermalMetrics()
        if cachedBattery.valid && cachedBattery.hasBattery {
            newPower.hasBattery = true
            newPower.isCharging = cachedBattery.isCharging
            newPower.onACPower = cachedBattery.externalConnected
            newPower.batteryPercent = cachedBattery.chargePercent
            newPower.timeRemainingMinutes = cachedBattery.timeRemainingMinutes
        } else {
            newPower.hasBattery = pwrStatus.has_battery
            newPower.isCharging = pwrStatus.is_charging
            newPower.onACPower = pwrStatus.on_ac_power
            newPower.batteryPercent = Int(pwrStatus.battery_percent)
            newPower.timeRemainingMinutes = Int(pwrStatus.time_remaining_minutes)
        }

        let ts = ProcessInfo.processInfo.thermalState
        switch ts {
        case .nominal:  newPower.thermalState = "Nominal";  newPower.thermalLevel = 0
        case .fair:     newPower.thermalState = "Fair";     newPower.thermalLevel = 1
        case .serious:  newPower.thermalState = "Serious";  newPower.thermalLevel = 2
        case .critical: newPower.thermalState = "Critical"; newPower.thermalLevel = 3
        @unknown default: newPower.thermalState = "Nominal"; newPower.thermalLevel = 0
        }

        if hasIOR && iorSnap.has_power_data {
            newPower.hasPowerData = true
            newPower.cpuWatts = iorSnap.cpu_watts
            newPower.gpuWatts = iorSnap.gpu_watts
            newPower.aneWatts = iorSnap.ane_watts
            newPower.dramWatts = iorSnap.dram_watts
            newPower.packageWatts = iorSnap.package_watts
            newPower.smcSystemWatts = iorSnap.smc_system_watts
            newPower.smcDCInWatts = iorSnap.smc_dcin_watts
            newPower.smcComputeWatts = iorSnap.smc_compute_watts
            newPower.powerSource = Self.cStr(iorSnap.power_source)
        }

        // Build Hardware PMU Metrics (using matched per-group windows & denominators!)
        var newPMU = HardwarePMUMetrics()
        newPMU.isActive = pmuConnected
        newPMU.isRootDirect = pmuDirect
        newPMU.isHelperConnected = pmuConnected && !pmuDirect
        newPMU.statusMessage = pmuStatusMsg

        if let pw = pmuWire, pw.valid {
            let pdt = max(0.05, pw.sampleDurationSec)
            newPMU.dbName = pw.dbName
            newPMU.activeGroup = Int(pw.activeGroup)
            newPMU.sampleDurationSec = pdt

            let cyc = Double(pw.cycles)
            let inst = Double(pw.instructions)
            newPMU.totalCyclesPerSec = cyc / pdt
            newPMU.gips = (inst / pdt) / 1e9
            newPMU.ipc = cyc > 0 ? (inst / cyc) : 0
            let coreDiv = max(1.0, Double(pw.coreCount))
            newPMU.effectiveAvgGHz = (cyc / pdt) / (coreDiv * 1e9)

            newPMU.hasCacheGroup = pw.hasCacheGroup
            if pw.hasCacheGroup {
                let cdt = max(0.05, pw.cacheDurationSec > 0 ? pw.cacheDurationSec : pdt)
                let cKInst = max(1.0, Double(pw.cacheInstructions > 0 ? pw.cacheInstructions : pw.instructions) / 1000.0)

                newPMU.l1dAccessesPerSec = Double(pw.l1dAccesses) / cdt
                newPMU.l1dMissesPerSec = Double(pw.l1dMisses) / cdt
                if pw.l1dAccesses > 0 {
                    newPMU.l1dHitRatePercent = max(0, min(100, (1.0 - Double(pw.l1dMisses) / Double(pw.l1dAccesses)) * 100.0))
                }
                newPMU.l1dMissMPKI = Double(pw.l1dMisses) / cKInst
                newPMU.l1dMissBandwidthBytesPerSec = newPMU.l1dMissesPerSec * cacheLineBytes
                newPMU.l1dWritebacksPerSec = Double(pw.l1dWritebacks) / cdt
                newPMU.l1dWritebackBandwidthBytesPerSec = newPMU.l1dWritebacksPerSec * cacheLineBytes

                newPMU.l1iAccessesPerSec = Double(pw.l1iAccesses) / cdt
                newPMU.l1iMissesPerSec = Double(pw.l1iMisses) / cdt
                if pw.l1iAccesses > 0 {
                    newPMU.l1iHitRatePercent = max(0, min(100, (1.0 - Double(pw.l1iMisses) / Double(pw.l1iAccesses)) * 100.0))
                }
                newPMU.l1iMissMPKI = Double(pw.l1iMisses) / cKInst

                newPMU.l2AccessesPerSec = Double(pw.l2Accesses) / cdt
                newPMU.l2MissesPerSec = Double(pw.l2Misses) / cdt
                if pw.l2Accesses > 0 {
                    newPMU.l2HitRatePercent = max(0, min(100, (1.0 - Double(pw.l2Misses) / Double(pw.l2Accesses)) * 100.0))
                }
                newPMU.l2MissMPKI = Double(pw.l2Misses) / cKInst

                newMem.pmuL1DMissBWBytesPerSec = newPMU.l1dMissBandwidthBytesPerSec
                newMem.pmuL1DWritebackBWBytesPerSec = newPMU.l1dWritebackBandwidthBytesPerSec
            }

            newPMU.hasSourcesGroup = pw.hasSourcesGroup
            let sdt = max(0.05, pw.sourcesDurationSec > 0 ? pw.sourcesDurationSec : pdt)
            newPMU.ldSrcMemsysDramPerSec = Double(pw.ldSrcMemsysDram) / sdt
            newPMU.memsysLoadBandwidthBytesPerSec = newPMU.ldSrcMemsysDramPerSec * cacheLineBytes
            newMem.pmuMemSysLoadBWBytesPerSec = newPMU.memsysLoadBandwidthBytesPerSec
            if pw.hasSourcesGroup {
                newPMU.ldSrcStoreFwdPerSec = Double(pw.ldSrcStoreFwd) / sdt
                newPMU.ldSrcPL2PerSec = Double(pw.ldSrcPL2) / sdt
                newPMU.ldSrcSharedL2PerSec = Double(pw.ldSrcSharedL2) / sdt
                newPMU.ldSrcSameClusterPerSec = Double(pw.ldSrcSameCluster) / sdt
                newPMU.ldSrcOtherClusterPerSec = Double(pw.ldSrcOtherCluster) / sdt
                newPMU.atomicContentionFailsPerSec = Double(pw.atomicContentionFails) / sdt
                newPMU.l2TlbDMissPerSec = Double(pw.l2TlbDMisses) / sdt
            }

            newPMU.hasPipelineGroup = pw.hasPipelineGroup
            if pw.hasPipelineGroup {
                let pldt = max(0.05, pw.pipelineDurationSec > 0 ? pw.pipelineDurationSec : pdt)
                let plCyc = Double(pw.pipelineCycles > 0 ? pw.pipelineCycles : pw.cycles)
                let plInst = Double(pw.pipelineInstructions > 0 ? pw.pipelineInstructions : pw.instructions)
                let plKInst = max(1.0, plInst / 1000.0)

                newPMU.branchesPerSec = Double(pw.branches) / pldt
                newPMU.branchMispredictsPerSec = Double(pw.branchMispredicts) / pldt
                if pw.branches > 0 {
                    newPMU.branchAccuracyPercent = max(0, min(100, (1.0 - Double(pw.branchMispredicts) / Double(pw.branches)) * 100.0))
                }
                newPMU.branchMispredMPKI = Double(pw.branchMispredicts) / plKInst
                newPMU.tlbDMissPerSec = Double(pw.tlbDMisses) / pldt
                newPMU.tlbIMissPerSec = Double(pw.tlbIMisses) / pldt
                newPMU.tlbDMissMPKI = Double(pw.tlbDMisses) / plKInst
                newPMU.tlbIMissMPKI = Double(pw.tlbIMisses) / plKInst
                if plCyc > 0 {
                    newPMU.frontendStallPercent = min(100.0, Double(pw.stallFrontend) * 100.0 / plCyc)
                    newPMU.backendStallPercent = min(100.0, Double(pw.stallBackend) * 100.0 / plCyc)
                }
                if plInst > 0 {
                    newPMU.ldstSharePercent = min(100.0, Double(pw.instLdst) * 100.0 / plInst)
                    newPMU.simdSharePercent = min(100.0, Double(pw.instSimd) * 100.0 / plInst)
                }
            }

            newPMU.hasSmeGroup = pw.hasSmeGroup
            if pw.hasSmeGroup {
                let smedt = max(0.02, pw.smeDurationSec > 0 ? pw.smeDurationSec : pdt)
                let smeCyc = Double(pw.smeCycles > 0 ? pw.smeCycles : pw.cycles)
                let smeInst = Double(pw.smeInstructions > 0 ? pw.smeInstructions : pw.instructions)
                newPMU.smeAluPerSec = Double(pw.smeAluInst) / smedt
                newPMU.smeLdPerSec = Double(pw.smeLdInst) / smedt
                newPMU.smeStPerSec = Double(pw.smeStInst) / smedt
                newPMU.smeIntUopsPerSec = Double(pw.smeIntUops) / smedt
                newPMU.smeSmEnablesPerSec = Double(pw.smeSmEnables) / smedt
                newPMU.smeLdBlockedPerSec = Double(pw.smeLdBlocked) / smedt
                newPMU.smeXpgPerSec = Double(pw.smeXpgUops) / smedt
                if smeCyc > 0 {
                    newPMU.smeCoreWaitPercent = min(100.0, Double(pw.smeCoreWaitCycles) * 100.0 / smeCyc)
                }
                if smeInst > 0 {
                    let totSme = Double(pw.smeAluInst + pw.smeLdInst + pw.smeStInst)
                    newPMU.smeSharePercent = min(100.0, totSme * 100.0 / smeInst)
                }
            }

            newPMU.cores = pw.cores.map { c in
                let ci = Int(c.coreIndex)
                let lvl = ci < coreLevelNames.count ? coreLevelNames[ci] : "CPU"
                let cCyc = Double(c.cycles)
                let cInst = Double(c.instructions)
                let cacheKInst = max(1.0, Double(c.cacheInstructions > 0 ? c.cacheInstructions : c.instructions) / 1000.0)
                let pipeKInst = max(1.0, Double(c.pipelineInstructions > 0 ? c.pipelineInstructions : c.instructions) / 1000.0)
                let coreSrcDt = max(0.05, c.sourcesDurationSec > 0 ? c.sourcesDurationSec : pdt)
                let l1dHit = c.l1dAccesses > 0 ? max(0, min(100, (1.0 - Double(c.l1dMisses) / Double(c.l1dAccesses)) * 100.0)) : 0
                let l2Hit = c.l2Accesses > 0 ? max(0, min(100, (1.0 - Double(c.l2Misses) / Double(c.l2Accesses)) * 100.0)) : 0
                return CorePMUMetric(
                    id: ci,
                    perfLevelName: lvl,
                    ipc: cCyc > 0 ? (cInst / cCyc) : 0,
                    effectiveGHz: (cCyc / pdt) / 1e9,
                    gips: (cInst / pdt) / 1e9,
                    l1dHitRatePercent: l1dHit,
                    l1dMissMPKI: c.cacheInstructions > 0 ? (Double(c.l1dMisses) / cacheKInst) : 0,
                    l2HitRatePercent: l2Hit,
                    memsysLoadsPerSec: Double(c.memsysLoads) / coreSrcDt,
                    branchMispredMPKI: c.pipelineInstructions > 0 ? (Double(c.branchMispredicts) / pipeKInst) : 0,
                    tlbDMissMPKI: c.pipelineInstructions > 0 ? (Double(c.tlbDMisses) / pipeKInst) : 0
                )
            }
        }

        let effectiveIPC = newPMU.isActive ? newPMU.ipc : newCPU.userProcessesIPC
        let point = HistoryPoint(
            timestamp: Date(),
            cpuTotal: newCPU.totalPercent,
            cpuUser: newCPU.userPercent,
            cpuSystem: newCPU.systemPercent,
            memoryUsedPercent: newMem.usedPercent,
            memoryBandwidthGBs: newMem.effectiveBandwidthBytesPerSec / 1e9,
            dramReadGBs: newMem.dramReadBytesPerSec / 1e9,
            dramWriteGBs: newMem.dramWriteBytesPerSec / 1e9,
            diskReadMBs: newDisk.readBytesPerSec / 1e6,
            diskWriteMBs: newDisk.writeBytesPerSec / 1e6,
            diskTotalIOPS: newDisk.readIOPS + newDisk.writeIOPS,
            netRxMBs: newNet.rxBytesPerSec / 1e6,
            netTxMBs: newNet.txBytesPerSec / 1e6,
            gpuPercent: newGPU.deviceUtilizationPercent,
            gpuRendererPercent: newGPU.rendererUtilizationPercent,
            gpuTilerPercent: newGPU.tilerUtilizationPercent,
            gpuFabricGBs: newGPU.fabricTotalBytesPerSec / 1e9,
            gpuDramGBs: newGPU.dramTotalBytesPerSec / 1e9,
            gpuMemLatencyCyc: newGPU.memLatencyAvgCycles,
            gpuMemLatencyP95Cyc: newGPU.memLatencyP95Cycles,
            gpuAgxWatts: newGPU.agxWatts,
            gpuAfrWatts: newGPU.afrWatts,
            aneFabricGBs: newANE.totalFabricBytesPerSec / 1e9,
            aneDramGBs: newANE.totalDRAMBytesPerSec / 1e9,
            aneEngagementPercent: newANE.computeEngagementPercent,
            packageWatts: newPower.packageWatts,
            cpuWatts: newPower.cpuWatts,
            gpuWatts: newPower.gpuWatts,
            smcComputeWatts: newPower.smcComputeWatts,
            smcMemVRWatts: cachedThermals.rails.first(where: { $0.key == "PMVR" })?.watts ?? 0,
            cpuMaxTempC: cachedThermals.cpuMaxTempC,
            gpuTempC: newGPU.tempCelsius > 0 ? newGPU.tempCelsius : cachedThermals.gpuMaxTempC,
            batteryChargeWatts: max(0, cachedBattery.batteryPowerWatts),
            batteryDischargeWatts: max(0, -cachedBattery.batteryPowerWatts),
            batterySystemInWatts: cachedBattery.systemPowerInWatts,
            batterySystemLoadWatts: cachedBattery.systemLoadWatts > 0 ? cachedBattery.systemLoadWatts : max(0, -cachedBattery.batteryPowerWatts),
            batteryTempC: cachedBattery.temperatureC,
            batteryVoltageV: cachedBattery.voltageV,
            totalIRQPerSec: newKernel.totalIRQPerSec,
            contextSwitchesPerSec: newKernel.contextSwitchesPerSec,
            mediaTotalGBs: newMedia.totalMediaBytesPerSec / 1e9,
            displayTotalGBs: newMedia.totalDisplayBytesPerSec / 1e9,
            ipc: effectiveIPC,
            l1dHitRate: newPMU.l1dHitRatePercent,
            l1iHitRate: newPMU.l1iHitRatePercent,
            l2HitRate: newPMU.l2HitRatePercent,
            branchAccuracy: newPMU.branchAccuracyPercent
        )

        return SampleFrame(
            cpu: newCPU,
            memory: newMem,
            disk: newDisk,
            network: newNet,
            gpu: newGPU,
            ane: newANE,
            thermals: cachedThermals,
            battery: cachedBattery,
            mediaBuses: newMedia,
            kernel: newKernel,
            power: newPower,
            pmu: newPMU,
            processes: procEntries,
            historyPoint: point
        )
    }

    static func sampleBatteryMetrics() -> BatteryMetrics? {
        var batt = mv_battery_telemetry_t()
        guard mv_sample_battery(&batt) else { return nil }
        var bm = BatteryMetrics()
        bm.valid = batt.valid
        bm.hasBattery = batt.has_battery
        bm.externalConnected = batt.external_connected
        bm.externalChargeCapable = batt.external_charge_capable
        bm.isCharging = batt.is_charging
        bm.fullyCharged = batt.fully_charged
        bm.atCriticalLevel = batt.at_critical_level
        bm.optimizedChargingEngaged = batt.optimized_charging_engaged

        bm.chargePercent = Int(batt.charge_percent)
        bm.rawChargePercent = batt.raw_charge_percent
        bm.currentCapacityMah = Int(batt.current_capacity_mah)
        bm.maxCapacityMah = Int(batt.max_capacity_mah)
        bm.nominalCapacityMah = Int(batt.nominal_capacity_mah)
        bm.designCapacityMah = Int(batt.design_capacity_mah)
        bm.healthPercent = batt.health_percent
        bm.nominalHealthPercent = batt.nominal_health_percent
        bm.nominalPackVoltageV = batt.nominal_pack_voltage_v
        bm.currentEnergyWh = batt.current_energy_wh
        bm.maxEnergyWh = batt.max_energy_wh
        bm.designEnergyWh = batt.design_energy_wh

        bm.timeRemainingMinutes = Int(batt.time_remaining_minutes)
        bm.avgTimeToEmptyMinutes = Int(batt.avg_time_to_empty_minutes)
        bm.avgTimeToFullMinutes = Int(batt.avg_time_to_full_minutes)

        bm.voltageV = batt.voltage_v
        bm.amperageMa = Int(batt.amperage_ma)
        bm.batteryPowerWatts = batt.battery_power_watts
        bm.systemPowerInWatts = batt.system_power_in_watts
        bm.systemLoadWatts = batt.system_load_watts
        bm.systemVoltageInV = batt.system_voltage_in_v
        bm.systemCurrentInMa = batt.system_current_in_ma
        bm.adapterEfficiencyLossWatts = batt.adapter_efficiency_loss_watts
        bm.hasPowerTelemetry = batt.has_power_telemetry

        bm.temperatureC = batt.temperature_c
        bm.virtualTemperatureC = batt.virtual_temperature_c
        bm.lifetimeMinTempC = batt.lifetime_min_temp_c
        bm.lifetimeMaxTempC = batt.lifetime_max_temp_c
        bm.lifetimeAvgTempC = batt.lifetime_avg_temp_c

        bm.cycleCount = Int(batt.cycle_count)
        bm.designCycleCount = Int(batt.design_cycle_count)
        bm.permanentFailureStatus = Int(batt.permanent_failure_status)
        bm.dailyMinSoc = Int(batt.daily_min_soc)
        bm.dailyMaxSoc = Int(batt.daily_max_soc)
        bm.hasDailySoc = batt.has_daily_soc
        bm.totalOperatingMinutes = batt.total_operating_minutes
        bm.lifetimeMinVoltageV = batt.lifetime_min_voltage_v
        bm.lifetimeMaxVoltageV = batt.lifetime_max_voltage_v
        bm.lifetimeMaxChargeMa = Int(batt.lifetime_max_charge_ma)
        bm.lifetimeMaxDischargeMa = Int(batt.lifetime_max_discharge_ma)
        bm.dataFlashWriteCount = batt.data_flash_write_count
        bm.chemID = batt.chem_id
        bm.gaugeFWVersion = batt.gauge_fw_version
        bm.deviceName = Self.cStr(batt.device_name)
        bm.serial = Self.cStr(batt.serial)
        bm.condition = Self.cStr(batt.condition)

        bm.adapterConnected = batt.adapter_connected
        bm.adapterIsWireless = batt.adapter_is_wireless
        bm.adapterWatts = Int(batt.adapter_watts)
        bm.adapterVoltageV = batt.adapter_voltage_v
        bm.adapterCurrentMa = Int(batt.adapter_current_ma)
        bm.adapterID = Int(batt.adapter_id)
        bm.adapterDescription = Self.cStr(batt.adapter_description)
        bm.chargerVoltageV = batt.charger_voltage_v
        bm.chargerCurrentMa = Int(batt.charger_current_ma)
        bm.pmuConfiguredMa = Int(batt.pmu_configured_ma)
        bm.pmuConfigurationMa = Int(batt.pmu_configuration_ma)
        bm.notChargingReason = Int(batt.not_charging_reason)
        bm.slowChargingReason = Int(batt.slow_charging_reason)
        bm.chargerInhibitReason = Int(batt.charger_inhibit_reason)
        bm.timeThermallyLimitedSec = batt.time_thermally_limited_sec

        var cellList: [BatteryCellMetric] = []
        let cc = min(Int(batt.cell_count), Int(MV_MAX_BATTERY_CELLS))
        withUnsafePointer(to: &batt.cells) { ptr in
            ptr.withMemoryRebound(to: mv_battery_cell_t.self, capacity: Int(MV_MAX_BATTERY_CELLS)) { arr in
                for i in 0..<cc {
                    let c = arr[i]
                    cellList.append(BatteryCellMetric(
                        bankIndex: Int(c.bank_index),
                        voltageV: c.voltage_v,
                        qmaxMah: Int(c.qmax_mah),
                        presentDODPercent: Int(c.present_dod_pct),
                        weightedRaMOhm: Int(c.weighted_ra_mohm),
                        cellCurrentMa: Int(c.cell_current_ma),
                        hasCellCurrent: c.has_cell_current
                    ))
                }
            }
        }
        bm.cells = cellList.sorted { $0.bankIndex < $1.bankIndex }
        bm.cellVoltageDeltaMv = batt.cell_voltage_delta_mv
        return bm
    }

    private static func rate(_ curr: UInt64, _ prev: UInt64, _ dt: Double) -> Double {
        guard curr >= prev, dt > 0 else { return 0 }
        return Double(curr - prev) / dt
    }

    private static func cStr<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
            return String(cString: base)
        }
    }
}

@MainActor
final class TelemetryStore: ObservableObject {
    @Published var hardware = SystemHardwareInfo()
    @Published var cpu = CPUMetrics()
    @Published var memory = MemoryMetrics()
    @Published var disk = DiskMetrics()
    @Published var network = NetworkMetrics()
    @Published var gpu = GPUMetrics()
    @Published var ane = ANEMetrics()
    @Published var thermals = ThermalsAndFansMetrics()
    @Published var battery = BatteryMetrics()
    @Published var mediaBuses = MediaBusAudioMetrics()
    @Published var kernel = KernelMetrics()
    @Published var power = PowerThermalMetrics()
    @Published var pmu = HardwarePMUMetrics()
    @Published var processes: [ProcessEntry] = []
    @Published var history: [HistoryPoint] = []
    @Published var anomalies: [AnomalyEvent] = []

    // Session Recording
    @Published var isRecording: Bool = false
    @Published var recordedPoints: [HistoryPoint] = []
    @Published var recordingStartDate: Date? = nil

    // Customizable Menu Bar Preferences
    @Published var showMenuCPU: Bool = UserDefaults.standard.object(forKey: "mv.menu.cpu") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showMenuCPU, forKey: "mv.menu.cpu") }
    }
    @Published var showMenuGPU: Bool = UserDefaults.standard.object(forKey: "mv.menu.gpu") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showMenuGPU, forKey: "mv.menu.gpu") }
    }
    @Published var showMenuPower: Bool = UserDefaults.standard.object(forKey: "mv.menu.power") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showMenuPower, forKey: "mv.menu.power") }
    }
    @Published var showMenuTemp: Bool = UserDefaults.standard.object(forKey: "mv.menu.temp") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showMenuTemp, forKey: "mv.menu.temp") }
    }
    @Published var showMenuMemBW: Bool = UserDefaults.standard.object(forKey: "mv.menu.membw") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showMenuMemBW, forKey: "mv.menu.membw") }
    }
    @Published var showMenuNet: Bool = UserDefaults.standard.object(forKey: "mv.menu.net") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showMenuNet, forKey: "mv.menu.net") }
    }

    var menuBarLabelText: String {
        var parts: [String] = []
        if showMenuCPU { parts.append(String(format: "%.0f%%", cpu.totalPercent)) }
        if showMenuGPU { parts.append(String(format: "G%.0f%%", gpu.deviceUtilizationPercent)) }
        if showMenuPower && power.hasPowerData { parts.append(String(format: "%.0fW", power.packageWatts)) }
        if showMenuTemp && thermals.cpuMaxTempC > 0 { parts.append(String(format: "%.0f°", thermals.cpuMaxTempC)) }
        if showMenuMemBW && memory.effectiveBandwidthBytesPerSec > 0 {
            parts.append(String(format: "%.0fGB/s", memory.effectiveBandwidthBytesPerSec / 1e9))
        }
        if showMenuNet {
            parts.append("↓\(Formatters.rateBytes(network.rxBytesPerSec))")
        }
        return parts.isEmpty ? String(format: "%.0f%%", cpu.totalPercent) : parts.joined(separator: " · ")
    }

    var anomalyDates: [Date] {
        anomalies.map(\.timestamp)
    }

    private var lastAnomalyTime: [String: Date] = [:]

    @Published var sampleInterval: Double = 1.0 {
        didSet {
            pmuClient.setIntervalMs(Int(sampleInterval * 1000))
            restartTimer()
        }
    }
    @Published var isPaused: Bool = false
    @Published var pmuMode: PMUMode = .allMux {
        didSet {
            pmuClient.setMode(pmuMode)
        }
    }
    @Published var isEnablingPMU: Bool = false

    let maxHistory = 120
    var visibleSections: [SidebarSection] {
        SidebarSection.visibleCases(hasBattery: battery.hasBattery)
    }

    private let sampleQueue = DispatchQueue(label: "com.macview.telemetry.sampler", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let pmuClient = PMUHelperClient()
    private var sampler: BackgroundTelemetrySampler?

    init() {
        let (info, levelNames) = Self.loadSystemInfo()
        self.hardware = info
        if let initialBattery = BackgroundTelemetrySampler.sampleBatteryMetrics() {
            self.battery = initialBattery
        }

        if pmuClient.isDirectRoot {
            self.pmu.isRootDirect = true
            self.pmu.isActive = pmuClient.isConnected
            self.pmu.statusMessage = pmuClient.status
        }

        let client = self.pmuClient
        let cacheLine = info.cacheLineBytes
        self.sampler = BackgroundTelemetrySampler(
            coreLevelNames: levelNames,
            cacheLineBytes: cacheLine,
            pmuClient: client
        )
        restartTimer()
    }

    deinit {
        timer?.cancel()
        pmuClient.disconnect()
    }

    func shutdown() {
        timer?.cancel()
        timer = nil
        pmuClient.disconnect()
    }

    func enablePMU() {
        guard !isEnablingPMU else { return }
        isEnablingPMU = true
        pmuClient.enableWithAdminPrivileges { [weak self] success, message in
            Task { @MainActor in
                guard let self = self else { return }
                self.isEnablingPMU = false
                self.pmu.statusMessage = message
                self.pmu.isHelperConnected = success && !self.pmuClient.isDirectRoot
                self.pmu.isActive = success
            }
        }
    }

    func disablePMU() {
        pmuClient.disconnect()
        pmu.isActive = false
        pmu.isHelperConnected = false
        pmu.isRootDirect = false
        pmu.statusMessage = "Hardware PMU counters disabled"
    }

    func terminateProcess(pid: Int32, force: Bool) -> Bool {
        let sig = force ? SIGKILL : SIGTERM
        return kill(pid, sig) == 0
    }

    func inspectProcess(pid: Int32) -> ProcessDetailInfo? {
        var raw = mv_process_detail_t()
        guard mv_inspect_process(pid, &raw), raw.valid else { return nil }

        var thList: [ProcessThreadMetric] = []
        let tc = min(Int(raw.thread_count), Int(MV_MAX_PROC_THREADS))
        withUnsafePointer(to: &raw.threads) { ptr in
            ptr.withMemoryRebound(to: mv_process_thread_t.self, capacity: Int(MV_MAX_PROC_THREADS)) { arr in
                for i in 0..<tc {
                    let t = arr[i]
                    thList.append(ProcessThreadMetric(
                        threadID: t.thread_id,
                        name: Self.cStr(t.name),
                        cpuUsagePercent: t.cpu_usage_pct,
                        userTimeMs: t.user_time_ms,
                        systemTimeMs: t.system_time_ms,
                        priority: Int(t.priority),
                        runState: Self.cStr(t.run_state)
                    ))
                }
            }
        }
        thList.sort { $0.cpuUsagePercent > $1.cpuUsagePercent }

        var fdList: [ProcessFDMetric] = []
        let fc = min(Int(raw.fd_count), Int(MV_MAX_PROC_FDS))
        withUnsafePointer(to: &raw.fds) { ptr in
            ptr.withMemoryRebound(to: mv_process_fd_t.self, capacity: Int(MV_MAX_PROC_FDS)) { arr in
                for i in 0..<fc {
                    let f = arr[i]
                    fdList.append(ProcessFDMetric(
                        fd: Int(f.fd),
                        kind: Self.cStr(f.kind),
                        path: Self.cStr(f.path)
                    ))
                }
            }
        }

        return ProcessDetailInfo(
            pid: raw.pid,
            cmdline: Self.cStr(raw.cmdline),
            peakMemoryBytes: raw.peak_memory_bytes,
            logicalWritesBytes: raw.logical_writes_bytes,
            physicalWritesBytes: raw.physical_writes_bytes,
            interruptWakeups: raw.interrupt_wakeups,
            threads: thList,
            openFDs: fdList
        )
    }

    func toggleRecording() {
        if isRecording {
            isRecording = false
        } else {
            recordedPoints = []
            recordingStartDate = Date()
            isRecording = true
        }
    }

    func clearRecording() {
        isRecording = false
        recordedPoints = []
        recordingStartDate = nil
    }

    func clearAnomalies() {
        anomalies = []
    }

    func buildRecordingCSV() -> String {
        let iso = ISO8601DateFormatter()
        var lines = ["timestamp,cpu_total_pct,cpu_user_pct,cpu_sys_pct,gpu_pct,mem_used_pct,dram_bw_gbs,disk_read_mbs,disk_write_mbs,net_rx_mbs,net_tx_mbs,package_watts,cpu_max_temp_c,gpu_temp_c,ipc,l1d_hit_pct,irq_per_sec,csw_per_sec"]
        let pts = recordedPoints.isEmpty ? history : recordedPoints
        for p in pts {
            lines.append(String(
                format: "%@,%.2f,%.2f,%.2f,%.2f,%.2f,%.3f,%.2f,%.2f,%.2f,%.2f,%.2f,%.1f,%.1f,%.3f,%.2f,%.1f,%.1f",
                iso.string(from: p.timestamp), p.cpuTotal, p.cpuUser, p.cpuSystem, p.gpuPercent,
                p.memoryUsedPercent, p.memoryBandwidthGBs, p.diskReadMBs, p.diskWriteMBs,
                p.netRxMBs, p.netTxMBs, p.packageWatts, p.cpuMaxTempC, p.gpuTempC,
                p.ipc, p.l1dHitRate, p.totalIRQPerSec, p.contextSwitchesPerSec
            ))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func buildPerfettoTraceJSON() -> Data? {
        let pts = recordedPoints.isEmpty ? history : recordedPoints
        guard let t0 = pts.first?.timestamp.timeIntervalSince1970 else { return nil }
        var events: [[String: Any]] = []
        events.reserveCapacity(pts.count * 7)
        for p in pts {
            let tsUs = Int64((p.timestamp.timeIntervalSince1970 - t0) * 1_000_000.0)
            events.append(["name": "CPU %", "ph": "C", "ts": tsUs, "pid": 1, "args": ["User": p.cpuUser, "System": p.cpuSystem]])
            events.append(["name": "GPU %", "ph": "C", "ts": tsUs, "pid": 1, "args": ["Device": p.gpuPercent, "Renderer": p.gpuRendererPercent]])
            events.append(["name": "DRAM BW (GB/s)", "ph": "C", "ts": tsUs, "pid": 1, "args": ["Read": p.dramReadGBs, "Write": p.dramWriteGBs]])
            events.append(["name": "Power (W)", "ph": "C", "ts": tsUs, "pid": 1, "args": ["System": p.packageWatts, "SoC": p.smcComputeWatts]])
            events.append(["name": "Temperature (C)", "ph": "C", "ts": tsUs, "pid": 1, "args": ["CPU": p.cpuMaxTempC, "GPU": p.gpuTempC]])
            events.append(["name": "Hardware IPC", "ph": "C", "ts": tsUs, "pid": 1, "args": ["IPC": p.ipc]])
            events.append(["name": "Kernel Activity (/s)", "ph": "C", "ts": tsUs, "pid": 1, "args": ["IRQs": p.totalIRQPerSec, "CSW": p.contextSwitchesPerSec]])
        }
        let root: [String: Any] = ["traceEvents": events, "displayTimeUnit": "ms"]
        return try? JSONSerialization.data(withJSONObject: root, options: [])
    }

    private func enrichDisplaysOnMain(_ displays: [ConnectedDisplayMetric]) -> [ConnectedDisplayMetric] {
        let screens = NSScreen.screens
        return displays.map { d in
            var copy = d
            if let match = screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID
            }) {
                copy.name = match.localizedName
                copy.backingScale = Double(match.backingScaleFactor)
                copy.hdrHeadroom = Double(match.maximumExtendedDynamicRangeColorComponentValue)
                copy.maxPotentialHDR = Double(match.maximumPotentialExtendedDynamicRangeColorComponentValue)
            }
            return copy
        }
    }

    private func evaluateAnomalies(at now: Date) {
        func logIfCooled(_ key: String, category: String, severity: String, title: String, detail: String) {
            if let prev = lastAnomalyTime[key], now.timeIntervalSince(prev) < 12.0 { return }
            lastAnomalyTime[key] = now
            anomalies.insert(AnomalyEvent(timestamp: now, category: category, severity: severity, title: title, detail: detail), at: 0)
            if anomalies.count > 60 { anomalies.removeLast(anomalies.count - 60) }
        }

        if thermals.valid && thermals.cpuSpeedLimitPercent > 0 && thermals.cpuSpeedLimitPercent < 95 {
            logIfCooled("thermal_limit", category: "Thermal", severity: thermals.cpuSpeedLimitPercent < 80 ? "Critical" : "Warning",
                        title: "CPU Thermal Throttling (\(thermals.cpuSpeedLimitPercent)%)",
                        detail: String(format: "Peak CPU %.1f °C • State: %@", thermals.cpuMaxTempC, power.thermalState))
        }
        if gpu.hasHWStats && gpu.lostPerfPercent >= 8.0 {
            logIfCooled("gpu_lost_perf", category: "GPU", severity: gpu.lostPerfPercent >= 25.0 ? "Critical" : "Warning",
                        title: String(format: "GPU Lost Performance %.0f%% (%@)", gpu.lostPerfPercent, gpu.lostPerfReason),
                        detail: String(format: "Power zone: %@ • %.1f W", gpu.powerZone, gpu.totalWatts))
        }
        if memory.pressureLevel >= 2 {
            logIfCooled("mem_pressure", category: "Memory", severity: memory.pressureLevel >= 4 ? "Critical" : "Warning",
                        title: "Memory Pressure: \(memory.pressureLabel)",
                        detail: "\(Formatters.percent(memory.usedPercent)) used • Swap \(Formatters.bytes(memory.swapUsedBytes))")
        }
        if mediaBuses.audioXRunsDelta > 0 {
            logIfCooled("audio_xrun", category: "Audio", severity: "Warning",
                        title: "Real-Time Audio XRun (\(mediaBuses.audioXRunsDelta))",
                        detail: "IOAudio2 DMA buffer underrun/overrun detected")
        }
        if network.protocols.valid && network.protocols.tcpRetransmitPercent >= 5.0 && network.protocols.tcpTxPacketsPerSec > 20 {
            logIfCooled("tcp_retrans", category: "Network", severity: "Warning",
                        title: String(format: "High TCP Retransmits (%.1f%%)", network.protocols.tcpRetransmitPercent),
                        detail: "\(Formatters.countRate(network.protocols.tcpRetransmitPacketsPerSec)) retransmitted segments")
        }
    }

    func buildExportSnapshot() -> ExportSnapshot {
        ExportSnapshot(
            capturedAt: Date(),
            hardware: hardware,
            cpu: cpu,
            memory: memory,
            disk: disk,
            network: network,
            gpu: gpu,
            ane: ane,
            thermals: thermals,
            battery: battery,
            mediaBuses: mediaBuses,
            kernel: kernel,
            power: power,
            pmu: pmu,
            topProcesses: Array(processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(30))
        )
    }

    private func restartTimer() {
        timer?.cancel()
        guard let sampler = self.sampler else { return }
        let t = DispatchSource.makeTimerSource(queue: sampleQueue)
        let intervalMs = max(100, Int(sampleInterval * 1000))
        t.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(intervalMs))
        t.setEventHandler { [weak self] in
            let frame = sampler.collectFrame()
            Task { @MainActor [weak self] in
                guard let self = self, !self.isPaused else { return }
                self.cpu = frame.cpu
                self.memory = frame.memory
                self.disk = frame.disk
                self.network = frame.network
                self.gpu = frame.gpu
                self.ane = frame.ane
                self.thermals = frame.thermals
                self.battery = frame.battery
                var enrichedMedia = frame.mediaBuses
                if !enrichedMedia.displays.isEmpty {
                    enrichedMedia.displays = self.enrichDisplaysOnMain(enrichedMedia.displays)
                }
                self.mediaBuses = enrichedMedia
                self.kernel = frame.kernel
                self.power = frame.power
                self.pmu = frame.pmu
                self.processes = frame.processes
                self.history.append(frame.historyPoint)
                if self.history.count > self.maxHistory {
                    self.history.removeFirst(self.history.count - self.maxHistory)
                }
                if self.isRecording {
                    self.recordedPoints.append(frame.historyPoint)
                    if self.recordedPoints.count > 36_000 { // ~1 hour at 10 Hz or 10 hours at 1 Hz
                        self.recordedPoints.removeFirst()
                    }
                }
                self.evaluateAnomalies(at: frame.historyPoint.timestamp)
            }
        }
        t.resume()
        timer = t
    }

    private static func loadSystemInfo() -> (SystemHardwareInfo, [String]) {
        var raw = mv_system_info_t()
        guard mv_get_system_info(&raw) else { return (SystemHardwareInfo(), []) }

        var info = SystemHardwareInfo()
        info.cpuBrand = cStr(raw.cpu_brand)
        info.modelID = cStr(raw.model_id)
        info.arch = cStr(raw.arch)
        info.osVersion = cStr(raw.os_version)
        info.gpuModel = cStr(raw.gpu_model)
        info.gpuCoreCount = Int(raw.gpu_core_count)
        info.totalMemoryBytes = raw.total_memory_bytes
        info.pageSizeBytes = raw.page_size_bytes
        info.cacheLineBytes = raw.cache_line_bytes
        info.physicalCPUCount = Int(raw.physical_cpu_count)
        info.logicalCPUCount = Int(raw.logical_cpu_count)
        info.hasSME = raw.has_sme
        info.hasSME2 = raw.has_sme2
        info.hasMTE = raw.has_mte
        info.isAppleSilicon = raw.is_apple_silicon

        var dbNameBuf = [CChar](repeating: 0, count: 64)
        info.kpepEventCount = Int(mv_pmu_available_event_count(&dbNameBuf, dbNameBuf.count))
        info.kpepDBName = String(cString: dbNameBuf)

        var levels: [PerfLevelInfo] = []
        var levelNamesPerCore: [String] = []
        let lvlCount = min(Int(raw.perf_level_count), Int(MV_MAX_PERF_LEVELS))
        withUnsafePointer(to: &raw.perf_levels) { ptr in
            ptr.withMemoryRebound(to: mv_perf_level_t.self, capacity: Int(MV_MAX_PERF_LEVELS)) { arr in
                for i in 0..<lvlCount {
                    let pl = arr[i]
                    let name = cStr(pl.name)
                    levels.append(PerfLevelInfo(
                        id: i,
                        name: name,
                        physicalCPUs: Int(pl.physical_cpus),
                        logicalCPUs: Int(pl.logical_cpus),
                        l1iCacheBytes: pl.l1i_cache_bytes,
                        l1dCacheBytes: pl.l1d_cache_bytes,
                        l2CacheBytes: pl.l2_cache_bytes,
                        cpusPerL2: Int(pl.cpus_per_l2)
                    ))
                    for _ in 0..<Int(pl.logical_cpus) {
                        levelNamesPerCore.append(name)
                    }
                }
            }
        }
        info.perfLevels = levels
        return (info, levelNamesPerCore)
    }

    private static func cStr<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
            return String(cString: base)
        }
    }
}
