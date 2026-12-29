import SwiftUI
import Charts

struct KernelIRQsView: View {
    @ObservedObject var store: TelemetryStore
    @State private var irqSearch = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Top KPIs
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Context Switches",
                        value: Formatters.countRate(store.kernel.contextSwitchesPerSec),
                        subtitle: "\(store.kernel.runnableThreads) runnable threads",
                        icon: "arrow.left.arrow.right.circle.fill",
                        accent: .indigo
                    )

                    MetricCard(
                        title: "Hardware IRQs",
                        value: Formatters.countRate(store.kernel.totalIRQPerSec),
                        subtitle: "\(store.kernel.irqs.count) active IRQ lines",
                        icon: "bolt.horizontal.circle.fill",
                        accent: .orange
                    )

                    MetricCard(
                        title: "System Calls",
                        value: Formatters.countRate(store.kernel.machSyscallsPerSec + store.kernel.unixSyscallsPerSec),
                        subtitle: "Mach \(Formatters.countRate(store.kernel.machSyscallsPerSec)) • BSD \(Formatters.countRate(store.kernel.unixSyscallsPerSec))",
                        icon: "terminal.fill",
                        accent: .blue
                    )

                    MetricCard(
                        title: "Page Faults",
                        value: Formatters.countRate(store.kernel.pageFaultsPerSec),
                        subtitle: "VM faults across tasks",
                        icon: "doc.text.magnifyingglass",
                        accent: .purple
                    )

                    MetricCard(
                        title: "Open File Descriptors",
                        value: "\(store.kernel.totalOpenFDs)",
                        subtitle: "Across \(store.processes.count) processes",
                        icon: "folder.badge.gearshape",
                        accent: .teal
                    )
                }

                // Live Charts: Context Switches & Hardware IRQs
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(
                        title: "Scheduler Context Switches (/s)",
                        subtitle: "Aggregate task context switches from XNU PROC_PIDTASKINFO",
                        icon: "arrow.left.arrow.right",
                        accent: .indigo
                    ) {
                        SingleRateChart(
                            history: store.history,
                            label: "Context Switches",
                            color: .indigo,
                            value: { $0.contextSwitchesPerSec },
                            unit: "/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 155
                        )
                    }

                    SectionCard(
                        title: "Hardware Interrupt Rate (/s)",
                        subtitle: "Total 1st + 2nd level hardware IRQs (IOReport Interrupt Statistics)",
                        icon: "bolt.fill",
                        accent: .orange
                    ) {
                        SingleRateChart(
                            history: store.history,
                            label: "IRQs",
                            color: .orange,
                            value: { $0.totalIRQPerSec },
                            unit: "/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 155
                        )
                    }
                }

                // Kernel Scheduler & Syscall Details
                SectionCard(
                    title: "XNU Kernel Scheduler & Syscall Breakdown",
                    subtitle: "Live rates aggregated across accessible processes",
                    icon: "cpu.fill",
                    accent: .blue
                ) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                        VStack(spacing: 6) {
                            KeyValueRow(label: "Context Switches", value: Formatters.countRate(store.kernel.contextSwitchesPerSec))
                            KeyValueRow(label: "Runnable Threads", value: "\(store.kernel.runnableThreads)")
                        }
                        VStack(spacing: 6) {
                            KeyValueRow(label: "Mach Syscalls", value: Formatters.countRate(store.kernel.machSyscallsPerSec))
                            KeyValueRow(label: "Unix / BSD Syscalls", value: Formatters.countRate(store.kernel.unixSyscallsPerSec))
                        }
                        VStack(spacing: 6) {
                            KeyValueRow(label: "Task Page Faults", value: Formatters.countRate(store.kernel.pageFaultsPerSec))
                            KeyValueRow(label: "Total Open FDs", value: "\(store.kernel.totalOpenFDs)")
                        }
                    }
                }

                // Hardware Interrupt Table
                SectionCard(
                    title: "Active Hardware Interrupts (IRQs)",
                    subtitle: "Real-time per-device 1st-level, 2nd-level & handler CPU time (IOReport)",
                    icon: "list.bullet.indent",
                    accent: .orange
                ) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                        TextField("Filter IRQ device…", text: $irqSearch)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .frame(width: 190)
                } content: {
                    if filteredIRQs.isEmpty {
                        Text(store.kernel.irqs.isEmpty
                             ? "Waiting for active IOReport hardware interrupt statistics…"
                             : "No IRQ lines match \"\(irqSearch)\".")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        let maxRate = max(1.0, filteredIRQs.map(\.totalPerSec).max() ?? 1.0)
                        VStack(spacing: 4) {
                            HStack {
                                Text("Interrupt / Device").frame(maxWidth: .infinity, alignment: .leading)
                                Text("1st Level").frame(width: 82, alignment: .trailing)
                                Text("2nd Level").frame(width: 82, alignment: .trailing)
                                Text("Total /s").frame(width: 84, alignment: .trailing)
                                Text("Handler CPU").frame(width: 96, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(filteredIRQs.prefix(40)) { irq in
                                VStack(spacing: 3) {
                                    HStack {
                                        Text(irq.name)
                                            .fontWeight(.medium)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(Formatters.countRate(irq.firstLevelPerSec))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 82, alignment: .trailing)
                                        Text(Formatters.countRate(irq.secondLevelPerSec))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 82, alignment: .trailing)
                                        Text(Formatters.countRate(irq.totalPerSec))
                                            .fontWeight(.semibold)
                                            .foregroundStyle(.orange)
                                            .frame(width: 84, alignment: .trailing)
                                        Text(formatCpuUs(irq.handlerCpuUsPerSec))
                                            .foregroundStyle(irq.handlerCpuUsPerSec > 5000 ? .red : .secondary)
                                            .frame(width: 96, alignment: .trailing)
                                    }
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    GaugeBar(fraction: irq.totalPerSec / maxRate, color: .orange.opacity(0.8), height: 3)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var filteredIRQs: [HardwareIRQMetric] {
        if irqSearch.isEmpty { return store.kernel.irqs }
        let q = irqSearch.lowercased()
        return store.kernel.irqs.filter { $0.name.lowercased().contains(q) }
    }

    private func formatCpuUs(_ usPerSec: Double) -> String {
        if usPerSec <= 0.1 { return "—" }
        if usPerSec >= 1000.0 {
            return String(format: "%.2f ms/s", usPerSec / 1000.0)
        }
        return String(format: "%.0f µs/s", usPerSec)
    }
}
