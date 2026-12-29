import SwiftUI
import Darwin

enum ProcessFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case mine = "Mine"
    case active = "Active CPU"
    case gpuActive = "GPU"
    case energy = "Energy"
    case highIPC = "IPC"
    case diskIO = "Disk I/O"

    var id: String { rawValue }
}

enum ProcessViewMode: String, CaseIterable, Identifiable {
    case flat = "Table"
    case tree = "Tree"
    var id: String { rawValue }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case summary = "Summary"
    case threads = "Threads"
    case openFiles = "Open Files & Sockets"
    var id: String { rawValue }
}

struct ProcessTreeRow: Identifiable {
    var id: Int32 { entry.pid }
    let entry: ProcessEntry
    let depth: Int
    let childCount: Int
    let subtreeCPU: Double
    let subtreeMemory: UInt64
}

struct ProcessesView: View {
    @ObservedObject var store: TelemetryStore

    @State private var searchText = ""
    @State private var filter: ProcessFilter = .all
    @State private var viewMode: ProcessViewMode = .flat
    @State private var sortOrder: [KeyPathComparator<ProcessEntry>] = [
        .init(\.cpuPercent, order: .reverse)
    ]
    @State private var selectedPID: ProcessEntry.ID?
    @State private var detailInfo: ProcessDetailInfo?
    @State private var inspectorTab: InspectorTab = .summary
    @State private var fdSearch = ""
    @State private var confirmKillForce = false
    @State private var showKillConfirm = false

    private let currentUID = getuid()

    private var filteredProcesses: [ProcessEntry] {
        var list = store.processes

        switch filter {
        case .all:
            break
        case .mine:
            list = list.filter { $0.uid == currentUID }
        case .active:
            list = list.filter { $0.cpuPercent >= 0.1 }
        case .gpuActive:
            list = list.filter { $0.gpuPercent >= 0.1 || $0.gpuTimeSeconds > 1.0 }
        case .energy:
            list = list.filter { $0.energyImpact >= 1.0 }
        case .highIPC:
            list = list.filter { $0.ipc > 0 }
        case .diskIO:
            list = list.filter { ($0.diskReadBytesPerSec + $0.diskWriteBytesPerSec) > 0 || ($0.totalDiskReadBytes + $0.totalDiskWriteBytes) > 10_000_000 }
        }

        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                $0.user.lowercased().contains(q) ||
                String($0.pid).contains(q) ||
                $0.path.lowercased().contains(q)
            }
        }

        list.sort(using: sortOrder)
        return list
    }

    private var treeRows: [ProcessTreeRow] {
        let base = filteredProcesses
        let byPID = Dictionary(uniqueKeysWithValues: base.map { ($0.pid, $0) })
        var childrenMap: [Int32: [ProcessEntry]] = [:]
        var roots: [ProcessEntry] = []

        for p in base {
            if p.ppid > 0 && p.ppid != p.pid && byPID[p.ppid] != nil {
                childrenMap[p.ppid, default: []].append(p)
            } else {
                roots.append(p)
            }
        }

        var subtreeMemo: [Int32: (cpu: Double, mem: UInt64, count: Int)] = [:]
        var visiting: Set<Int32> = []
        func computeSubtree(_ pid: Int32) -> (cpu: Double, mem: UInt64, count: Int) {
            if let cached = subtreeMemo[pid] { return cached }
            guard let p = byPID[pid], !visiting.contains(pid) else { return (0, 0, 0) }
            visiting.insert(pid)
            var cpu = p.cpuPercent
            var mem = p.effectiveMemoryBytes
            var cnt = 0
            for ch in childrenMap[pid] ?? [] {
                let sub = computeSubtree(ch.pid)
                cpu += sub.cpu
                mem += sub.mem
                cnt += 1 + sub.count
            }
            visiting.remove(pid)
            let res = (cpu, mem, cnt)
            subtreeMemo[pid] = res
            return res
        }

        for r in roots { _ = computeSubtree(r.pid) }
        roots.sort { (subtreeMemo[$0.pid]?.cpu ?? $0.cpuPercent) > (subtreeMemo[$1.pid]?.cpu ?? $1.cpuPercent) }

        var rows: [ProcessTreeRow] = []
        rows.reserveCapacity(base.count)
        var emitted: Set<Int32> = []
        func emit(_ p: ProcessEntry, depth: Int) {
            guard !emitted.contains(p.pid) else { return }
            emitted.insert(p.pid)
            let sub = subtreeMemo[p.pid] ?? (p.cpuPercent, p.effectiveMemoryBytes, 0)
            rows.append(ProcessTreeRow(entry: p, depth: depth, childCount: sub.count, subtreeCPU: sub.cpu, subtreeMemory: sub.mem))
            let kids = (childrenMap[p.pid] ?? []).sorted { (subtreeMemo[$0.pid]?.cpu ?? $0.cpuPercent) > (subtreeMemo[$1.pid]?.cpu ?? $1.cpuPercent) }
            for k in kids {
                emit(k, depth: min(depth + 1, 8))
            }
        }
        for r in roots { emit(r, depth: 0) }
        return rows
    }

    private var selectedProcess: ProcessEntry? {
        guard let pid = selectedPID else { return nil }
        return store.processes.first { $0.pid == pid }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Filter, Mode & Search Bar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search process, PID, user, path…", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: 250)

                Picker("Scope", selection: $filter) {
                    ForEach(ProcessFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                Picker("Mode", selection: $viewMode) {
                    ForEach(ProcessViewMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 112)

                Spacer()

                Text("\(filteredProcesses.count) of \(store.processes.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if viewMode == .flat {
                flatTableView
            } else {
                treeHierarchyView
            }

            // Selected Process Deep Inspector Footer
            if let proc = selectedProcess {
                Divider()
                processInspector(proc)
            }
        }
        .onChange(of: selectedPID) { _, newPID in
            if let pid = newPID {
                detailInfo = store.inspectProcess(pid: pid)
            } else {
                detailInfo = nil
            }
        }
        .alert(confirmKillForce ? "Force Quit Process?" : "Terminate Process?", isPresented: $showKillConfirm, presenting: selectedProcess) { proc in
            Button(confirmKillForce ? "Force Quit (SIGKILL)" : "Terminate (SIGTERM)", role: .destructive) {
                _ = store.terminateProcess(pid: proc.pid, force: confirmKillForce)
            }
            Button("Cancel", role: .cancel) {}
        } message: { proc in
            Text("Send \(confirmKillForce ? "SIGKILL" : "SIGTERM") to \(proc.name) (PID \(proc.pid))?")
        }
    }

    private var flatTableView: some View {
        Table(filteredProcesses, selection: $selectedPID, sortOrder: $sortOrder) {
            TableColumn("Process Name", value: \.name) { p in
                Text(p.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .width(min: 150, ideal: 210)

            TableColumn("PID", value: \.pid) { p in
                Text("\(p.pid)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 52, ideal: 60)

            TableColumn("User", value: \.user) { p in
                Text(p.user)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 65, ideal: 80)

            TableColumn("CPU %", value: \.cpuPercent) { p in
                let color: Color = p.cpuPercent > 50 ? .orange : (p.cpuPercent > 10 ? .blue : .primary)
                let weight: Font.Weight = p.cpuPercent > 10 ? .semibold : .regular
                Text(String(format: "%.1f%%", p.cpuPercent))
                    .font(.system(size: 11, weight: weight))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 58, ideal: 68)

            TableColumn("GPU %", value: \.gpuPercent) { p in
                let label = p.gpuPercent >= 0.1 ? String(format: "%.1f%%", p.gpuPercent) : (p.gpuTimeSeconds > 0 ? "0.0%" : "—")
                let color: Color = p.gpuPercent > 20 ? .orange : (p.gpuPercent >= 0.1 ? .yellow : .secondary)
                let weight: Font.Weight = p.gpuPercent >= 1.0 ? .semibold : .regular
                Text(label)
                    .font(.system(size: 11, weight: weight))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 54, ideal: 64)

            TableColumn("IPC", value: \.ipc) { p in
                let label = p.ipc > 0 ? String(format: "%.2f", p.ipc) : "—"
                let color: Color = p.ipc > 0 ? .cyan : .secondary
                let weight: Font.Weight = p.ipc > 0 ? .medium : .regular
                Text(label)
                    .font(.system(size: 11, weight: weight))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 50, ideal: 58)

            TableColumn("Memory", value: \.effectiveMemoryBytes) { p in
                Text(Formatters.bytes(p.effectiveMemoryBytes))
                    .font(.system(size: 11))
                    .monospacedDigit()
            }
            .width(min: 75, ideal: 86)

            TableColumn("Disk R/s", value: \.diskReadBytesPerSec) { p in
                let label = p.diskReadBytesPerSec > 0 ? Formatters.rateBytes(p.diskReadBytesPerSec) : "—"
                let color: Color = p.diskReadBytesPerSec > 0 ? .green : .secondary
                Text(label)
                    .font(.system(size: 11))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 72, ideal: 82)

            TableColumn("Disk W/s", value: \.diskWriteBytesPerSec) { p in
                let label = p.diskWriteBytesPerSec > 0 ? Formatters.rateBytes(p.diskWriteBytesPerSec) : "—"
                let color: Color = p.diskWriteBytesPerSec > 0 ? .teal : .secondary
                Text(label)
                    .font(.system(size: 11))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 72, ideal: 82)

            TableColumn("Energy", value: \.energyImpact) { p in
                let label = p.energyImpact >= 0.1 ? String(format: "%.1f", p.energyImpact) : "—"
                let color: Color = p.energyImpact >= 50 ? .red : (p.energyImpact >= 10 ? .orange : .secondary)
                let weight: Font.Weight = p.energyImpact >= 10 ? .semibold : .regular
                Text(label)
                    .font(.system(size: 11, weight: weight))
                    .foregroundColor(color)
                    .monospacedDigit()
            }
            .width(min: 54, ideal: 62)
        }
    }

    private var treeHierarchyView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Process Hierarchy (sorted by subtree CPU %)").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID").frame(width: 58, alignment: .trailing)
                Text("User").frame(width: 75, alignment: .leading)
                Text("Self CPU").frame(width: 68, alignment: .trailing)
                Text("Tree CPU").frame(width: 72, alignment: .trailing)
                Text("Memory").frame(width: 82, alignment: .trailing)
                Text("Tree Mem").frame(width: 82, alignment: .trailing)
                Text("FDs").frame(width: 46, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            Divider()

            List(treeRows, selection: $selectedPID) { row in
                let p = row.entry
                HStack {
                    HStack(spacing: 5) {
                        if row.depth > 0 {
                            Text(String(repeating: "  ", count: row.depth) + "└")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Text(p.name)
                            .font(.system(size: 12, weight: row.childCount > 0 ? .semibold : .regular))
                            .lineLimit(1)
                        if row.childCount > 0 {
                            Text("+\(row.childCount)")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.14), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text("\(p.pid)").foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
                    Text(p.user).foregroundStyle(.secondary).lineLimit(1).frame(width: 75, alignment: .leading)
                    Text(String(format: "%.1f%%", p.cpuPercent))
                        .foregroundStyle(p.cpuPercent > 10 ? .blue : .primary)
                        .frame(width: 68, alignment: .trailing)
                    Text(row.childCount > 0 ? String(format: "%.1f%%", row.subtreeCPU) : "—")
                        .fontWeight(row.subtreeCPU > 20 ? .semibold : .regular)
                        .foregroundStyle(row.subtreeCPU > 20 ? .orange : .secondary)
                        .frame(width: 72, alignment: .trailing)
                    Text(Formatters.bytes(p.effectiveMemoryBytes)).frame(width: 82, alignment: .trailing)
                    Text(row.childCount > 0 ? Formatters.bytes(row.subtreeMemory) : "—")
                        .foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .trailing)
                    Text(p.openFDCount > 0 ? "\(p.openFDCount)" : "—")
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .tag(p.pid)
            }
            .listStyle(.inset)
        }
    }

    private func processInspector(_ p: ProcessEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(p.name).font(.system(size: 13, weight: .bold))
                        Text("PID \(p.pid) • PPID \(p.ppid) • \(p.user) (UID \(p.uid))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if !p.path.isEmpty {
                        Text(p.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()

                Picker("Inspector", selection: $inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)

                Button {
                    detailInfo = store.inspectProcess(pid: p.pid)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Refresh deep process threads & open files")

                Button("Terminate") {
                    confirmKillForce = false
                    showKillConfirm = true
                }
                .controlSize(.small)
                Button("Force Quit") {
                    confirmKillForce = true
                    showKillConfirm = true
                }
                .controlSize(.small)
                .tint(.red)
            }

            switch inspectorTab {
            case .summary:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 16) {
                        inspectorStat("Footprint", Formatters.bytes(p.memoryFootprintBytes))
                        inspectorStat("Peak Mem", detailInfo.map { $0.peakMemoryBytes > 0 ? Formatters.bytes($0.peakMemoryBytes) : "—" } ?? "—")
                        inspectorStat("Threads", "\(p.threads)")
                        inspectorStat("Open FDs", p.openFDCount > 0 ? "\(p.openFDCount)" : "—")
                        inspectorStat("Energy", String(format: "%.1f", p.energyImpact))
                        inspectorStat("Wakeups/s", p.idleWakeupsPerSec > 0 ? String(format: "%.0f", p.idleWakeupsPerSec) : "—")
                        inspectorStat("Live IPC", p.ipc > 0 ? String(format: "%.2f", p.ipc) : "—")
                        inspectorStat("GPU Time", p.gpuTimeSeconds > 0 ? String(format: "%.1fs", p.gpuTimeSeconds) : "—")
                        if let det = detailInfo, det.writeAmplification > 0 {
                            inspectorStat("Write Amp", String(format: "%.2fx", det.writeAmplification))
                        }
                        inspectorStat("Disk R/W", "\(Formatters.bytes(p.totalDiskReadBytes)) / \(Formatters.bytes(p.totalDiskWriteBytes))")
                    }
                    if let det = detailInfo, !det.cmdline.isEmpty {
                        Text("Cmd: \(det.cmdline)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }

            case .threads:
                if let det = detailInfo, !det.threads.isEmpty {
                    ScrollView {
                        VStack(spacing: 3) {
                            HStack {
                                Text("Thread Name / ID").frame(maxWidth: .infinity, alignment: .leading)
                                Text("State").frame(width: 68, alignment: .center)
                                Text("CPU %").frame(width: 64, alignment: .trailing)
                                Text("User ms").frame(width: 78, alignment: .trailing)
                                Text("Sys ms").frame(width: 78, alignment: .trailing)
                                Text("Prio").frame(width: 44, alignment: .trailing)
                            }
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()
                            ForEach(det.threads.prefix(24)) { th in
                                HStack {
                                    Text(th.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(th.runState)
                                        .foregroundStyle(th.runState == "RUNNING" ? .green : .secondary)
                                        .frame(width: 68, alignment: .center)
                                    Text(String(format: "%.1f%%", th.cpuUsagePercent))
                                        .foregroundStyle(th.cpuUsagePercent > 5 ? .blue : .primary)
                                        .frame(width: 64, alignment: .trailing)
                                    Text(String(format: "%.0f", th.userTimeMs)).foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
                                    Text(String(format: "%.0f", th.systemTimeMs)).foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
                                    Text("\(th.priority)").foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                                }
                                .font(.system(size: 10))
                                .monospacedDigit()
                            }
                        }
                    }
                    .frame(maxHeight: 135)
                } else {
                    Text("Thread details unavailable for this process (permission restricted or exited).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

            case .openFiles:
                if let det = detailInfo, !det.openFDs.isEmpty {
                    let filteredFDs = fdSearch.isEmpty ? det.openFDs : det.openFDs.filter {
                        $0.path.localizedCaseInsensitiveContains(fdSearch) || $0.kind.localizedCaseInsensitiveContains(fdSearch)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Filter open files & sockets…", text: $fdSearch)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(maxWidth: 240)
                            Spacer()
                            Text("\(filteredFDs.count) descriptors shown")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(filteredFDs.prefix(60)) { fd in
                                    HStack(spacing: 8) {
                                        Text("#\(fd.fd)")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 38, alignment: .trailing)
                                        Text(fd.kind)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(fd.kind == "TCP" || fd.kind == "UDP" ? .orange : (fd.kind == "FILE" ? .blue : .secondary))
                                            .frame(width: 48, alignment: .leading)
                                        Text(fd.path)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .font(.system(size: 10, design: .monospaced))
                                }
                            }
                        }
                        .frame(maxHeight: 120)
                    }
                } else {
                    Text("Open file descriptors unavailable for this process (permission restricted).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private func inspectorStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
    }
}
