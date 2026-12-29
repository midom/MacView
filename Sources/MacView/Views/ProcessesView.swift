import SwiftUI
import Darwin

enum ProcessFilter: String, CaseIterable, Identifiable {
    case all = "All Processes"
    case mine = "My Processes"
    case active = "Active CPU"
    case gpuActive = "GPU Active"
    case energy = "Energy"
    case highIPC = "Hardware IPC"
    case diskIO = "Disk I/O"

    var id: String { rawValue }
}

struct ProcessesView: View {
    @ObservedObject var store: TelemetryStore

    @State private var searchText = ""
    @State private var filter: ProcessFilter = .all
    @State private var sortOrder: [KeyPathComparator<ProcessEntry>] = [
        .init(\.cpuPercent, order: .reverse)
    ]
    @State private var selectedPID: ProcessEntry.ID?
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

    private var selectedProcess: ProcessEntry? {
        guard let pid = selectedPID else { return nil }
        return store.processes.first { $0.pid == pid }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Filter & Search Bar
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search process name, PID, user, or path…", text: $searchText)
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
                .frame(maxWidth: 320)

                Picker("Scope", selection: $filter) {
                    ForEach(ProcessFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 530)

                Spacer()

                Text("\(filteredProcesses.count) of \(store.processes.count) processes")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            // Native macOS Sortable Process Table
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

            // Selected Process Inspector Footer
            if let proc = selectedProcess {
                Divider()
                processInspector(proc)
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

            HStack(spacing: 16) {
                inspectorStat("Footprint", Formatters.bytes(p.memoryFootprintBytes))
                inspectorStat("RSS", Formatters.bytes(p.rssBytes))
                inspectorStat("Threads", "\(p.threads)")
                inspectorStat("Open FDs", p.openFDCount > 0 ? "\(p.openFDCount)" : "—")
                inspectorStat("Energy Impact", String(format: "%.1f", p.energyImpact))
                inspectorStat("Wakeups/s", p.idleWakeupsPerSec > 0 ? String(format: "%.0f", p.idleWakeupsPerSec) : "—")
                inspectorStat("Live IPC", p.ipc > 0 ? String(format: "%.2f", p.ipc) : "—")
                inspectorStat("GPU Time", p.gpuTimeSeconds > 0 ? String(format: "%.1fs", p.gpuTimeSeconds) : "—")
                inspectorStat("Total Disk R/W", "\(Formatters.bytes(p.totalDiskReadBytes)) / \(Formatters.bytes(p.totalDiskWriteBytes))")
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
