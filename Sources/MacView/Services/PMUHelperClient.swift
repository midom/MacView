import Foundation
import Darwin
import CMacViewBridge

// Wire schema matching MacViewPMUHelper
struct PMUCoreWirePayload: Codable {
    let coreIndex: UInt32
    let cycles: UInt64
    let instructions: UInt64
    let cacheDurationSec: Double
    let cacheInstructions: UInt64
    let l1dAccesses: UInt64
    let l1dMisses: UInt64
    let l1iAccesses: UInt64
    let l1iMisses: UInt64
    let l2Accesses: UInt64
    let l2Misses: UInt64
    let sourcesDurationSec: Double
    let memsysLoads: UInt64
    let pipelineInstructions: UInt64
    let branches: UInt64
    let branchMispredicts: UInt64
    let tlbDMisses: UInt64
    let tlbIMisses: UInt64
    let stallFrontend: UInt64
    let stallBackend: UInt64
}

struct PMUSampleWirePayload: Codable {
    let valid: Bool
    let isRoot: Bool
    let mode: Int32
    let activeGroup: Int32
    let sampleDurationSec: Double
    let coreCount: UInt32
    let dbName: String
    let errorMessage: String

    let cycles: UInt64
    let instructions: UInt64

    let cacheDurationSec: Double
    let cacheCycles: UInt64
    let cacheInstructions: UInt64
    let l1dAccesses: UInt64
    let l1dMisses: UInt64
    let l1dWritebacks: UInt64
    let l1iAccesses: UInt64
    let l1iMisses: UInt64
    let l2Accesses: UInt64
    let l2Misses: UInt64
    let hasCacheGroup: Bool

    let sourcesDurationSec: Double
    let sourcesCycles: UInt64
    let sourcesInstructions: UInt64
    let ldSrcStoreFwd: UInt64
    let ldSrcPL2: UInt64
    let ldSrcSharedL2: UInt64
    let ldSrcSameCluster: UInt64
    let ldSrcOtherCluster: UInt64
    let ldSrcMemsysDram: UInt64
    let atomicContentionFails: UInt64
    let hasSourcesGroup: Bool

    let pipelineDurationSec: Double
    let pipelineCycles: UInt64
    let pipelineInstructions: UInt64
    let branches: UInt64
    let branchMispredicts: UInt64
    let tlbDMisses: UInt64
    let tlbIMisses: UInt64
    let l2TlbDMisses: UInt64
    let stallFrontend: UInt64
    let stallBackend: UInt64
    let instLdst: UInt64
    let instSimd: UInt64
    let instSme: UInt64
    let hasPipelineGroup: Bool

    let smeDurationSec: Double
    let smeCycles: UInt64
    let smeInstructions: UInt64
    let smeAluInst: UInt64
    let smeLdInst: UInt64
    let smeStInst: UInt64
    let smeIntUops: UInt64
    let smeSmEnables: UInt64
    let smeCoreWaitCycles: UInt64
    let smeLdBlocked: UInt64
    let smeXpgUops: UInt64
    let hasSmeGroup: Bool

    let cores: [PMUCoreWirePayload]
}

final class PMUHelperClient {
    private let lock = NSLock()
    private var directCtx: OpaquePointer?
    private var socketFD: Int32 = -1
    private var socketPath: String?
    private var readerThread: Thread?
    private var running = false
    private var latestPayload: PMUSampleWirePayload?
    private var statusText: String = "Hardware PMU counters require Admin privileges"
    private var currentMode: PMUMode = .allMux
    private var currentIntervalMs: Int = 1000
    private var launchCounter: Int = 0

    var isDirectRoot: Bool {
        mv_pmu_is_root()
    }

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return directCtx != nil || socketFD >= 0
    }

    var status: String {
        lock.lock()
        defer { lock.unlock() }
        return statusText
    }

    init() {
        if mv_pmu_is_root() {
            startDirectRoot(mode: .allMux)
        }
    }

    deinit {
        disconnect()
    }

    private func startDirectRoot(mode: PMUMode) {
        var err = [CChar](repeating: 0, count: 256)
        if let ctx = mv_pmu_create(mv_pmu_mode_t(rawValue: UInt32(mode.rawValue)), &err, err.count) {
            lock.lock()
            directCtx = ctx
            currentMode = mode
            statusText = "Active (Direct Root PMU)"
            lock.unlock()
        } else {
            let msg = String(cString: err)
            lock.lock()
            statusText = msg.isEmpty ? "Failed to initialize direct PMU" : msg
            lock.unlock()
        }
    }

    func latestDirectOrRemoteSample() -> PMUSampleWirePayload? {
        lock.lock()
        let ctx = directCtx
        let remote = latestPayload
        lock.unlock()

        if let ctx = ctx {
            var s = mv_pmu_sample_t()
            if mv_pmu_sample(ctx, &s) {
                return convertCSample(s)
            }
            return nil
        }
        return remote
    }

    func setMode(_ mode: PMUMode) {
        lock.lock()
        currentMode = mode
        let ctx = directCtx
        let fd = socketFD
        lock.unlock()

        if let ctx = ctx {
            var err = [CChar](repeating: 0, count: 128)
            _ = mv_pmu_set_mode(ctx, mv_pmu_mode_t(rawValue: UInt32(mode.rawValue)), &err, err.count)
        } else if fd >= 0 {
            sendCommand("MODE \(mode.rawValue)\n", fd: fd)
        }
    }

    func setIntervalMs(_ ms: Int) {
        lock.lock()
        currentIntervalMs = ms
        let fd = socketFD
        lock.unlock()
        if fd >= 0 {
            sendCommand("INTERVAL \(ms)\n", fd: fd)
        }
    }

    private func sendCommand(_ cmd: String, fd: Int32) {
        _ = cmd.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
    }

    private func findHelperBinary() -> String? {
        let fm = FileManager.default
        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("MacViewPMUHelper").path
            if fm.isExecutableFile(atPath: sibling) { return sibling }
        }
        let arg0 = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("MacViewPMUHelper").path
        if fm.isExecutableFile(atPath: arg0) { return arg0 }
        return nil
    }

    func enableWithAdminPrivileges(completion: @escaping @Sendable (Bool, String) -> Void) {
        if mv_pmu_is_root() {
            startDirectRoot(mode: currentMode)
            completion(isConnected, status)
            return
        }

        guard let helperPath = findHelperBinary() else {
            let msg = "MacViewPMUHelper binary not found next to MacView"
            lock.lock()
            statusText = msg
            lock.unlock()
            completion(false, msg)
            return
        }

        disconnect()

        let uid = getuid()
        let pid = getpid()
        lock.lock()
        launchCounter += 1
        let seq = launchCounter
        let modeVal = currentMode.rawValue
        let interval = currentIntervalMs
        let sockPath = "/tmp/macview-pmu-\(uid)-\(pid)-\(seq).sock"
        socketPath = sockPath
        statusText = "Requesting macOS Administrator privileges…"
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            let escapedHelper = helperPath.replacingOccurrences(of: "'", with: "'\\''")
            let shellCmd = "'\(escapedHelper)' --socket '\(sockPath)' --uid \(uid) --ppid \(pid) --mode \(modeVal) --interval-ms \(interval) >/dev/null 2>&1 &"
            let appleScript = "do shell script \"\(shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            proc.standardError = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                self.setStatus("Failed to launch authorization prompt: \(error.localizedDescription)")
                completion(false, self.status)
                return
            }

            if proc.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Authorization cancelled"
                self.setStatus(errStr.contains("User canceled") ? "Admin authorization cancelled" : errStr)
                completion(false, self.status)
                return
            }

            // Wait up to 4 seconds for helper socket to appear and connect
            var connectedFD: Int32 = -1
            for _ in 0..<40 {
                let fd = self.connectUnixSocket(path: sockPath)
                if fd >= 0 {
                    connectedFD = fd
                    break
                }
                usleep(100_000)
            }

            guard connectedFD >= 0 else {
                self.setStatus("PMU helper started but socket connection timed out")
                completion(false, self.status)
                return
            }

            self.lock.lock()
            self.socketFD = connectedFD
            self.running = true
            self.statusText = "Active (Privileged PMU Helper)"
            self.lock.unlock()

            self.startReaderLoop(fd: connectedFD)
            completion(true, "Active (Privileged PMU Helper)")
        }
    }

    func disconnect() {
        lock.lock()
        running = false
        let fd = socketFD
        socketFD = -1
        let ctx = directCtx
        directCtx = nil
        let path = socketPath
        socketPath = nil
        latestPayload = nil
        statusText = "Hardware PMU counters disabled"
        lock.unlock()

        if fd >= 0 {
            sendCommand("QUIT\n", fd: fd)
            close(fd)
        }
        if let ctx = ctx {
            mv_pmu_destroy(ctx)
        }
        if let path = path {
            unlink(path)
        }
    }

    private func setStatus(_ msg: String) {
        lock.lock()
        statusText = msg
        lock.unlock()
    }

    private func connectUnixSocket(path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        var bufSize: Int32 = 262_144
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        _ = path.withCString { cstr in
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), cstr, maxLen - 1)
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private func startReaderLoop(fd: Int32) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let decoder = JSONDecoder()
            var lineBuf = Data()
            var chunk = [UInt8](repeating: 0, count: 16384)

            while true {
                self.lock.lock()
                let keepGoing = self.running && self.socketFD == fd
                self.lock.unlock()
                if !keepGoing { break }

                let n = read(fd, &chunk, chunk.count)
                if n <= 0 {
                    self.lock.lock()
                    if self.socketFD == fd {
                        close(fd)
                        self.socketFD = -1
                        self.statusText = "PMU Helper disconnected"
                    }
                    self.lock.unlock()
                    break
                }

                lineBuf.append(contentsOf: chunk[0..<n])
                while let nlRange = lineBuf.firstRange(of: Data([0x0A])) {
                    let line = lineBuf.subdata(in: 0..<nlRange.lowerBound)
                    lineBuf.removeSubrange(0..<nlRange.upperBound)
                    do {
                        let payload = try decoder.decode(PMUSampleWirePayload.self, from: line)
                        self.lock.lock()
                        self.latestPayload = payload
                        self.statusText = "Active (Privileged PMU Helper)"
                        self.lock.unlock()
                    } catch {
                        self.lock.lock()
                        self.statusText = "PMU decode error: \(error.localizedDescription)"
                        self.lock.unlock()
                    }
                }
            }
        }
    }

    private func convertCSample(_ s: mv_pmu_sample_t) -> PMUSampleWirePayload {
        var coreList: [PMUCoreWirePayload] = []
        let count = min(Int(s.core_count), Int(MV_MAX_CORES))
        var copy = s
        withUnsafePointer(to: &copy.cores) { tuplePtr in
            tuplePtr.withMemoryRebound(to: mv_pmu_core_delta_t.self, capacity: Int(MV_MAX_CORES)) { arr in
                for i in 0..<count {
                    let c = arr[i]
                    coreList.append(PMUCoreWirePayload(
                        coreIndex: c.core_index,
                        cycles: c.cycles,
                        instructions: c.instructions,
                        cacheDurationSec: c.cache_duration_sec,
                        cacheInstructions: c.cache_instructions,
                        l1dAccesses: c.l1d_accesses,
                        l1dMisses: c.l1d_misses,
                        l1iAccesses: c.l1i_accesses,
                        l1iMisses: c.l1i_misses,
                        l2Accesses: c.l2_accesses,
                        l2Misses: c.l2_misses,
                        sourcesDurationSec: c.sources_duration_sec,
                        memsysLoads: c.memsys_loads,
                        pipelineInstructions: c.pipeline_instructions,
                        branches: c.branches,
                        branchMispredicts: c.branch_mispredicts,
                        tlbDMisses: c.tlb_d_misses,
                        tlbIMisses: c.tlb_i_misses,
                        stallFrontend: c.stall_frontend,
                        stallBackend: c.stall_backend
                    ))
                }
            }
        }

        let dbName = withUnsafeBytes(of: s.db_name) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        let errMsg = withUnsafeBytes(of: s.error_message) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }

        return PMUSampleWirePayload(
            valid: s.valid,
            isRoot: s.is_root,
            mode: s.mode,
            activeGroup: s.active_group,
            sampleDurationSec: s.sample_duration_sec,
            coreCount: s.core_count,
            dbName: dbName,
            errorMessage: errMsg,
            cycles: s.cycles,
            instructions: s.instructions,
            cacheDurationSec: s.cache_duration_sec,
            cacheCycles: s.cache_cycles,
            cacheInstructions: s.cache_instructions,
            l1dAccesses: s.l1d_accesses,
            l1dMisses: s.l1d_misses,
            l1dWritebacks: s.l1d_writebacks,
            l1iAccesses: s.l1i_accesses,
            l1iMisses: s.l1i_misses,
            l2Accesses: s.l2_accesses,
            l2Misses: s.l2_misses,
            hasCacheGroup: s.has_cache_group,
            sourcesDurationSec: s.sources_duration_sec,
            sourcesCycles: s.sources_cycles,
            sourcesInstructions: s.sources_instructions,
            ldSrcStoreFwd: s.ld_src_store_fwd,
            ldSrcPL2: s.ld_src_pl2,
            ldSrcSharedL2: s.ld_src_shared_l2,
            ldSrcSameCluster: s.ld_src_same_cluster,
            ldSrcOtherCluster: s.ld_src_other_cluster,
            ldSrcMemsysDram: s.ld_src_memsys_dram,
            atomicContentionFails: s.atomic_contention_fails,
            hasSourcesGroup: s.has_sources_group,
            pipelineDurationSec: s.pipeline_duration_sec,
            pipelineCycles: s.pipeline_cycles,
            pipelineInstructions: s.pipeline_instructions,
            branches: s.branches,
            branchMispredicts: s.branch_mispredicts,
            tlbDMisses: s.tlb_d_misses,
            tlbIMisses: s.tlb_i_misses,
            l2TlbDMisses: s.l2_tlb_d_misses,
            stallFrontend: s.stall_frontend,
            stallBackend: s.stall_backend,
            instLdst: s.inst_ldst,
            instSimd: s.inst_simd,
            instSme: s.inst_sme,
            hasPipelineGroup: s.has_pipeline_group,
            smeDurationSec: s.sme_duration_sec,
            smeCycles: s.sme_cycles,
            smeInstructions: s.sme_instructions,
            smeAluInst: s.sme_alu_inst,
            smeLdInst: s.sme_ld_inst,
            smeStInst: s.sme_st_inst,
            smeIntUops: s.sme_int_uops,
            smeSmEnables: s.sme_sm_enables,
            smeCoreWaitCycles: s.sme_core_wait_cycles,
            smeLdBlocked: s.sme_ld_blocked,
            smeXpgUops: s.sme_xpg_uops,
            hasSmeGroup: s.has_sme_group,
            cores: coreList
        )
    }
}
