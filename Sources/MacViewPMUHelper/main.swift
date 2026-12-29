import Foundation
import Darwin
import CMacViewBridge

// Wire format shared with MacView GUI (JSON lines)
struct PMUCoreWire: Codable {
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

struct PMUSampleWire: Codable {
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

    let cores: [PMUCoreWire]
}

func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let ptr = raw.bindMemory(to: CChar.self)
        if let base = ptr.baseAddress {
            return String(cString: base)
        }
        return ""
    }
}

func toWire(_ s: mv_pmu_sample_t) -> PMUSampleWire {
    var coreList: [PMUCoreWire] = []
    let count = min(Int(s.core_count), Int(MV_MAX_CORES))
    var copy = s
    withUnsafePointer(to: &copy.cores) { tuplePtr in
        tuplePtr.withMemoryRebound(to: mv_pmu_core_delta_t.self, capacity: Int(MV_MAX_CORES)) { arr in
            for i in 0..<count {
                let c = arr[i]
                coreList.append(PMUCoreWire(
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

    return PMUSampleWire(
        valid: s.valid,
        isRoot: s.is_root,
        mode: s.mode,
        activeGroup: s.active_group,
        sampleDurationSec: s.sample_duration_sec,
        coreCount: s.core_count,
        dbName: cString(s.db_name),
        errorMessage: cString(s.error_message),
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

var gShouldStop: sig_atomic_t = 0

func installSignalHandlers() {
    signal(SIGPIPE, SIG_IGN)
    signal(SIGINT) { _ in gShouldStop = 1 }
    signal(SIGTERM) { _ in gShouldStop = 1 }
}

func isParentAlive(_ ppid: pid_t) -> Bool {
    if ppid <= 1 { return true }
    if kill(ppid, 0) == 0 { return true }
    return errno != ESRCH
}

func writeAll(fd: Int32, data: Data) -> Bool {
    return data.withUnsafeBytes { ptr -> Bool in
        guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
        var sent = 0
        let total = data.count
        while sent < total {
            let n = write(fd, base.advanced(by: sent), total - sent)
            if n > 0 {
                sent += n
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pr = poll(&pfd, 1, 500)
                if pr <= 0 { return false }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

func runSocketServer(socketPath: String, ownerUID: uid_t?, parentPID: pid_t, initialMode: mv_pmu_mode_t, intervalMs: Int) {
    var errBuf = [CChar](repeating: 0, count: 256)
    guard let ctx = mv_pmu_create(initialMode, &errBuf, errBuf.count) else {
        let msg = String(cString: errBuf)
        fputs("MacViewPMUHelper error: \(msg)\n", stderr)
        exit(1)
    }
    defer {
        mv_pmu_destroy(ctx)
        unlink(socketPath)
    }

    unlink(socketPath)

    let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard serverFD >= 0 else {
        perror("socket")
        exit(1)
    }
    defer { close(serverFD) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard socketPath.utf8.count < maxLen else {
        fputs("Socket path too long\n", stderr)
        exit(1)
    }
    _ = socketPath.withCString { cstr in
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), cstr, maxLen - 1)
        }
    }

    let bindRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            bind(serverFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bindRes == 0 else {
        perror("bind")
        exit(1)
    }

    if let uid = ownerUID {
        _ = chown(socketPath, uid, gid_t.max)
        _ = chmod(socketPath, 0o600)
    } else {
        _ = chmod(socketPath, 0o660)
    }

    guard listen(serverFD, 2) == 0 else {
        perror("listen")
        exit(1)
    }

    // Set non-blocking on accept so we can check parent liveness and signals
    let flags = fcntl(serverFD, F_GETFL, 0)
    _ = fcntl(serverFD, F_SETFL, flags | O_NONBLOCK)

    var clientFD: Int32 = -1
    var hadClient = false
    var currentIntervalMs = max(100, min(5000, intervalMs))
    let encoder = JSONEncoder()
    var cmdBuffer = ""

    while gShouldStop == 0 && isParentAlive(parentPID) {
        if clientFD < 0 {
            if hadClient {
                // Dedicated helper exits cleanly once its MacView client disconnects
                break
            }
            let fd = accept(serverFD, nil, nil)
            if fd >= 0 {
                var bufSize: Int32 = 262_144
                _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
                _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
                let cflags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, cflags | O_NONBLOCK)
                clientFD = fd
                hadClient = true
                cmdBuffer = ""
            } else {
                usleep(50_000)
                continue
            }
        }

        // Non-blocking read of any control commands from MacView
        var rbuf = [UInt8](repeating: 0, count: 512)
        let nread = read(clientFD, &rbuf, rbuf.count)
        if nread == 0 {
            close(clientFD)
            clientFD = -1
            break
        } else if nread > 0 {
            if let chunk = String(bytes: rbuf[0..<nread], encoding: .utf8) {
                cmdBuffer += chunk
                while let nl = cmdBuffer.firstIndex(of: "\n") {
                    let line = String(cmdBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                    cmdBuffer.removeSubrange(...nl)
                    let parts = line.split(separator: " ")
                    if parts.count == 2 && parts[0] == "MODE", let m = Int32(parts[1]) {
                        let modeVal = mv_pmu_mode_t(rawValue: UInt32(max(0, min(4, m))))
                        var e = [CChar](repeating: 0, count: 128)
                        _ = mv_pmu_set_mode(ctx, modeVal, &e, e.count)
                    } else if parts.count == 2 && parts[0] == "INTERVAL", let ms = Int(parts[1]) {
                        currentIntervalMs = max(100, min(5000, ms))
                    } else if line == "QUIT" {
                        gShouldStop = 1
                    }
                }
            }
        }

        usleep(useconds_t(currentIntervalMs * 1000))
        if gShouldStop != 0 || !isParentAlive(parentPID) { break }

        var snap = mv_pmu_sample_t()
        if mv_pmu_sample(ctx, &snap) {
            let wire = toWire(snap)
            if var data = try? encoder.encode(wire) {
                data.append(0x0A) // newline
                if !writeAll(fd: clientFD, data: data) {
                    close(clientFD)
                    clientFD = -1
                    break
                }
            }
        }
    }

    if clientFD >= 0 {
        close(clientFD)
    }
}

func runCLI(once: Bool, mode: mv_pmu_mode_t, intervalMs: Int) {
    var errBuf = [CChar](repeating: 0, count: 256)
    guard let ctx = mv_pmu_create(mode, &errBuf, errBuf.count) else {
        fputs("Error: \(String(cString: errBuf))\n", stderr)
        exit(1)
    }
    defer { mv_pmu_destroy(ctx) }

    let encoder = JSONEncoder()
    encoder.outputFormatting = once ? [.prettyPrinted, .sortedKeys] : []

    let iterations = once ? 1 : Int.max
    for _ in 0..<iterations {
        if gShouldStop != 0 { break }
        usleep(useconds_t(max(100, intervalMs) * 1000))
        var snap = mv_pmu_sample_t()
        if mv_pmu_sample(ctx, &snap) {
            let wire = toWire(snap)
            if let data = try? encoder.encode(wire), let str = String(data: data, encoding: .utf8) {
                print(str)
                fflush(stdout)
            }
        }
    }
}

// Entrypoint
installSignalHandlers()

var socketPath: String?
var ownerUID: uid_t?
var parentPID: pid_t = 0
var mode: mv_pmu_mode_t = MV_PMU_MODE_ALL_MUX
var intervalMs = 800
var onceMode = false
var streamMode = false

let args = CommandLine.arguments
var i = 1
while i < args.count {
    switch args[i] {
    case "--socket":
        if i + 1 < args.count { socketPath = args[i + 1]; i += 1 }
    case "--uid":
        if i + 1 < args.count, let u = UInt32(args[i + 1]) { ownerUID = uid_t(u); i += 1 }
    case "--ppid":
        if i + 1 < args.count, let p = Int32(args[i + 1]) { parentPID = pid_t(p); i += 1 }
    case "--mode":
        if i + 1 < args.count, let m = UInt32(args[i + 1]) { mode = mv_pmu_mode_t(rawValue: m); i += 1 }
    case "--interval-ms":
        if i + 1 < args.count, let ms = Int(args[i + 1]) { intervalMs = ms; i += 1 }
    case "--once":
        onceMode = true
    case "--stream":
        streamMode = true
    default:
        break
    }
    i += 1
}

if let path = socketPath {
    runSocketServer(socketPath: path, ownerUID: ownerUID, parentPID: parentPID, initialMode: mode, intervalMs: intervalMs)
} else if onceMode || streamMode {
    runCLI(once: onceMode, mode: mode, intervalMs: intervalMs)
} else {
    fputs("Usage: MacViewPMUHelper [--socket <path> --uid <uid> --ppid <pid>] | [--once] | [--stream]\n", stderr)
    exit(2)
}
