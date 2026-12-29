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
}
