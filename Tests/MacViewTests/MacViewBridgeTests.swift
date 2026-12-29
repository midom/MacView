import XCTest
import CMacViewBridge

final class MacViewBridgeTests: XCTestCase {
    private func cStr<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    func testSystemHardwareInfo() {
        var info = mv_system_info_t()
        XCTAssertTrue(mv_get_system_info(&info))
        let brand = cStr(info.cpu_brand)
        XCTAssertFalse(brand.isEmpty)
        XCTAssertGreaterThan(info.total_memory_bytes, 0)
        XCTAssertGreaterThan(info.logical_cpu_count, 0)
        XCTAssertGreaterThan(info.perf_level_count, 0)
        XCTAssertGreaterThan(info.cache_line_bytes, 0)
        XCTAssertGreaterThan(info.page_size_bytes, 0)
        print("System: \(brand) | \(info.physical_cpu_count) cores | \(info.total_memory_bytes / (1024*1024*1024)) GB | cache line \(info.cache_line_bytes)B")
    }

    func testCPUSampling() {
        var s1 = mv_cpu_snapshot_t()
        var s2 = mv_cpu_snapshot_t()
        XCTAssertTrue(mv_sample_cpu(&s1))
        usleep(100_000)
        XCTAssertTrue(mv_sample_cpu(&s2))
        XCTAssertGreaterThan(s1.core_count, 0)
        XCTAssertEqual(s1.core_count, s2.core_count)
        XCTAssertGreaterThan(s2.uptime_seconds, 0)
    }

    func testMemorySampling() {
        var mem = mv_memory_snapshot_t()
        XCTAssertTrue(mv_sample_memory(&mem))
        XCTAssertGreaterThan(mem.total_bytes, 0)
        XCTAssertGreaterThan(mem.wired_bytes, 0)
        XCTAssertGreaterThan(mem.active_bytes + mem.inactive_bytes, 0)
    }

    func testDiskAndVolumesSampling() {
        var disks = mv_disk_snapshot_t()
        XCTAssertTrue(mv_sample_disks(&disks))

        var vols = mv_volumes_snapshot_t()
        XCTAssertTrue(mv_sample_volumes(&vols))
        XCTAssertGreaterThan(vols.volume_count, 0)
        print("Disks reported: \(disks.device_count) | Volumes mounted: \(vols.volume_count)")
    }

    func testNetworkSampling() {
        var net = mv_net_snapshot_t()
        XCTAssertTrue(mv_sample_network(&net))
        XCTAssertGreaterThan(net.iface_count, 0)
        XCTAssertTrue(net.protocols.valid)
    }

    func testProcessSamplingAndRusageIPC() {
        var procs = [mv_process_info_t](repeating: mv_process_info_t(), count: 1024)
        let count = mv_sample_processes(&procs, UInt32(procs.count))
        XCTAssertGreaterThan(count, 5)

        let myPID = getpid()
        let selfProc = procs.prefix(Int(count)).first { $0.pid == myPID }
        XCTAssertNotNil(selfProc)
        if let sp = selfProc {
            XCTAssertTrue(sp.rusage_valid)
            XCTAssertGreaterThan(sp.instructions, 0)
            XCTAssertGreaterThan(sp.cycles, 0)
            print("Self proc IPC baseline: instr=\(sp.instructions) cycles=\(sp.cycles)")
        }
    }

    func testKpepEventDatabaseDiscovery() {
        var nameBuf = [CChar](repeating: 0, count: 64)
        let count = mv_pmu_available_event_count(&nameBuf, nameBuf.count)
        let dbName = String(cString: nameBuf)
        XCTAssertGreaterThan(count, 0)
        XCTAssertFalse(dbName.isEmpty)
        print("kpep DB: \(dbName) (\(count) events)")
    }

    func testGPUAndANEBridgeAPIs() {
        var gpu = mv_gpu_snapshot_t()
        _ = mv_sample_gpu(&gpu)
        var gpuProcs = [mv_gpu_proc_t](repeating: mv_gpu_proc_t(), count: Int(MV_MAX_GPU_PROCS))
        let gProcCount = mv_sample_gpu_processes(&gpuProcs, UInt32(MV_MAX_GPU_PROCS))
        var ane = mv_ane_info_t()
        _ = mv_get_ane_info(&ane)
        print("GPU valid=\(gpu.valid) cores=\(gpu.core_count) gpuProcs=\(gProcCount) ANE available=\(ane.available)")
    }

    func testNewV12TelemetryBridgeAPIs() {
        var smc = mv_smc_telemetry_t()
        _ = mv_sample_smc_telemetry(&smc)
        print("SMC valid=\(smc.valid) fans=\(smc.fan_count) temps=\(smc.temp_count) rails=\(smc.rail_count) cpuLimit=\(smc.cpu_speed_limit_pct)%")

        var smarts = [mv_nvme_smart_t](repeating: mv_nvme_smart_t(), count: Int(MV_MAX_NVME_SMART))
        let nSmart = mv_sample_nvme_smart(&smarts, UInt32(MV_MAX_NVME_SMART))
        print("NVMe SMART count=\(nSmart)")

        var wifi = mv_wifi_status_t()
        _ = mv_sample_wifi(&wifi)
        print("Wi-Fi connected=\(wifi.connected) iface=\(cStr(wifi.interface_name)) rssi=\(wifi.rssi_dbm)")

        var socks = [mv_socket_info_t](repeating: mv_socket_info_t(), count: Int(MV_MAX_SOCKETS))
        let nSocks = mv_sample_sockets(&socks, UInt32(MV_MAX_SOCKETS))
        print("Active sockets sampled=\(nSocks)")

        var k1 = mv_kernel_activity_t()
        var k2 = mv_kernel_activity_t()
        XCTAssertTrue(mv_sample_kernel_activity(&k1))
        usleep(50_000)
        XCTAssertTrue(mv_sample_kernel_activity(&k2))
        XCTAssertTrue(k2.valid)
        XCTAssertGreaterThan(k2.context_switches, 0)
        print("Kernel csw=\(k2.context_switches) mach=\(k2.mach_syscalls) unix=\(k2.unix_syscalls) faults=\(k2.page_faults) runnable=\(k2.runnable_threads)")

        var audio = mv_coreaudio_snapshot_t()
        _ = mv_sample_coreaudio(&audio)
        print("CoreAudio valid=\(audio.valid) devices=\(audio.device_count) activeProcs=\(audio.active_proc_count)")

        var disps = [mv_display_info_t](repeating: mv_display_info_t(), count: Int(MV_MAX_DISPLAYS))
        let nDisp = mv_sample_displays(&disps, UInt32(MV_MAX_DISPLAYS))
        var usbs = [mv_usb_device_t](repeating: mv_usb_device_t(), count: Int(MV_MAX_USB_DEVICES))
        let nUSB = mv_sample_usb_devices(&usbs, UInt32(MV_MAX_USB_DEVICES))
        var pcies = [mv_pcie_device_t](repeating: mv_pcie_device_t(), count: Int(MV_MAX_PCIE_DEVICES))
        let nPCIe = mv_sample_pcie_devices(&pcies, UInt32(MV_MAX_PCIE_DEVICES))
        var stExtra = mv_storage_extra_t()
        _ = mv_sample_storage_extra(&stExtra)

        var procDetail = mv_process_detail_t()
        XCTAssertTrue(mv_inspect_process(getpid(), &procDetail))
        XCTAssertTrue(procDetail.valid)
        XCTAssertGreaterThan(procDetail.thread_count, 0)
        XCTAssertGreaterThan(procDetail.fd_count, 0)
        print("v1.4 bridge: disps=\(nDisp) usb=\(nUSB) pcie=\(nPCIe) purgeable=\(stExtra.purgeable_bytes) selfThreads=\(procDetail.thread_count) selfFDs=\(procDetail.fd_count)")
    }

    func testBatteryTelemetryBridge() {
        var batt = mv_battery_telemetry_t()
        let ok = mv_sample_battery(&batt)
        let cond = cStr(batt.condition)
        XCTAssertFalse(cond.isEmpty)
        if ok && batt.has_battery {
            XCTAssertGreaterThanOrEqual(batt.charge_percent, 0)
            XCTAssertLessThanOrEqual(batt.charge_percent, 100)
            if batt.voltage_v > 0 {
                XCTAssertGreaterThan(batt.voltage_v, 5.0)
                XCTAssertLessThan(batt.voltage_v, 30.0)
            }
            if batt.temperature_c > 0 {
                XCTAssertGreaterThan(batt.temperature_c, 0.0)
                XCTAssertLessThan(batt.temperature_c, 90.0)
            }
            if batt.design_capacity_mah > 0 && batt.max_capacity_mah > 0 {
                XCTAssertGreaterThan(batt.health_percent, 0.0)
            }
            print("Battery: \(batt.charge_percent)% | \(String(format: "%.2fV", batt.voltage_v)) | \(batt.amperage_ma)mA | \(String(format: "%+.2fW", batt.battery_power_watts)) | \(String(format: "%.1fC", batt.temperature_c)) | cycles=\(batt.cycle_count) | health=\(String(format: "%.1f%%", batt.nominal_health_percent > 0 ? batt.nominal_health_percent : batt.health_percent)) | cells=\(batt.cell_count) (dV=\(String(format: "%.0fmV", batt.cell_voltage_delta_mv))) | adapter=\(batt.adapter_watts)W (\(cStr(batt.adapter_description))) | gauge=\(cStr(batt.device_name))")
        } else {
            print("Battery: not present or restricted in test environment (ok=\(ok), condition=\(cond))")
        }
    }
}
