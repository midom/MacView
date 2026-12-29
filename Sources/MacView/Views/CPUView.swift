import SwiftUI
import Charts

struct CPUView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Top KPIs
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Total CPU",
                        value: Formatters.percent(store.cpu.totalPercent),
                        subtitle: "Idle \(Formatters.percent(store.cpu.idlePercent))",
                        icon: "cpu",
                        accent: .blue
                    )
                    MetricCard(
                        title: "User / System",
                        value: "\(Formatters.percent(store.cpu.userPercent)) / \(Formatters.percent(store.cpu.systemPercent))",
                        subtitle: "\(store.cpu.processCount) procs • \(store.cpu.totalThreads) threads",
                        icon: "dial.medium",
                        accent: .indigo
                    )
                    MetricCard(
                        title: "Load Averages",
                        value: String(format: "%.2f", store.cpu.loadAvg1),
                        subtitle: String(format: "5m: %.2f • 15m: %.2f", store.cpu.loadAvg5, store.cpu.loadAvg15),
                        icon: "chart.line.uptrend.xyaxis",
                        accent: .teal
                    )
                    MetricCard(
                        title: store.pmu.isActive ? "System Hardware IPC" : "User-Space IPC",
                        value: String(format: "%.2f", store.pmu.isActive ? store.pmu.ipc : store.cpu.userProcessesIPC),
                        subtitle: String(format: "%.2f GIPS • Uptime %@", store.pmu.isActive ? store.pmu.gips : store.cpu.userProcessesGIPS, Formatters.uptime(store.cpu.uptimeSeconds)),
                        icon: "speedometer",
                        accent: .cyan
                    )
                }

                // Aggregate CPU History Chart (Stacked System + User)
                SectionCard(title: "Aggregate CPU Utilization History", subtitle: "Stacked System + User activity across all \(store.hardware.logicalCPUCount) cores", icon: "waveform.path.ecg", accent: .blue) {
                    DualRateChart(
                        history: store.history,
                        labelA: "User",
                        colorA: .blue,
                        valueA: { $0.cpuUser },
                        labelB: "System",
                        colorB: .red,
                        valueB: { $0.cpuSystem },
                        unit: "%",
                        fixedMax: 100,
                        stacked: true,
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 170
                    )
                }

                // Cluster Frequencies (IOReport) + Silicon Topology Cache Specs
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(title: "CPU Topology & Cache Hierarchy", subtitle: "Hardware performance levels reported by XNU", icon: "square.grid.2x2", accent: .indigo) {
                        VStack(spacing: 10) {
                            ForEach(store.hardware.perfLevels) { level in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("\(level.name) Cores")
                                            .font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Text("\(level.physicalCPUs) Physical / \(level.logicalCPUs) Logical")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    HStack(spacing: 12) {
                                        cachePill("L1I", Formatters.cacheSize(level.l1iCacheBytes), color: .cyan)
                                        cachePill("L1D", Formatters.cacheSize(level.l1dCacheBytes), color: .blue)
                                        cachePill("L2", Formatters.cacheSize(level.l2CacheBytes) + (level.cpusPerL2 > 0 ? " / \(level.cpusPerL2)c" : ""), color: .purple)
                                    }
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }

                    SectionCard(title: "Cluster Frequencies & P-States", subtitle: "Real-time IOReport DVFM clock residency", icon: "bolt.horizontal.circle", accent: .orange) {
                        if store.cpu.clusters.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("IOReport cluster P-states are waiting for native hardware access.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text("When launched natively on macOS outside a restricted sandbox, live per-cluster MHz and active residency update here automatically.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 8)
                        } else {
                            VStack(spacing: 10) {
                                ForEach(store.cpu.clusters) { cl in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(cl.name)
                                                .font(.system(size: 12, weight: .semibold))
                                            Spacer()
                                            Text(Formatters.freqMHz(cl.frequencyMHz))
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(.orange)
                                                .monospacedDigit()
                                            Text("(\(Formatters.percent(cl.activeResidencyPercent)) active)")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                        GaugeBar(
                                            fraction: cl.maxFrequencyMHz > 0 ? (cl.frequencyMHz / cl.maxFrequencyMHz) : (cl.activeResidencyPercent / 100.0),
                                            color: .orange
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                // Rootless CPU Cluster Memory & DRAM Stalls (PMP0 — always live without root!)
                if !store.cpu.rootlessStalls.isEmpty {
                    SectionCard(
                        title: "Rootless CPU Cluster Memory & DRAM Stalls (PMP0)",
                        subtitle: "Live hardware cluster stall telemetry from Apple Silicon PMP0 — works without root or PMU helper",
                        icon: "hourglass.bottomhalf.filled",
                        accent: .purple
                    ) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 10) {
                            ForEach(store.cpu.rootlessStalls) { cluster in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(cluster.name)
                                            .font(.system(size: 12, weight: .bold))
                                        Spacer()
                                        Text("PMP0")
                                            .font(.system(size: 9, weight: .semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.purple)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        KeyValueRow(label: "Memory Cache (M$) Stall", value: Formatters.percent(cluster.mcacheStallPercent))
                                        GaugeBar(fraction: cluster.mcacheStallPercent / 100.0, color: .purple, height: 5)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        KeyValueRow(label: "DRAM Stall", value: Formatters.percent(cluster.dramStallPercent))
                                        GaugeBar(fraction: cluster.dramStallPercent / 100.0, color: .orange, height: 5)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        KeyValueRow(label: "Core Block Slot", value: Formatters.percent(cluster.coreBlockSlotPercent))
                                        GaugeBar(fraction: cluster.coreBlockSlotPercent / 100.0, color: .red, height: 5)
                                    }
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }

                // Per-Core Utilization Grid grouped by Performance Level
                SectionCard(
                    title: "Per-Core Live Utilization",
                    subtitle: "Blue = User • Red = System" + (store.pmu.isActive ? " • Live PMU IPC per core" : ""),
                    icon: "cpu.fill",
                    accent: .blue
                ) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155, maximum: 220), spacing: 10)], spacing: 10) {
                        ForEach(store.cpu.cores) { core in
                            coreTile(core)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func cachePill(_ label: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private func coreTile(_ core: CoreCPUUsage) -> some View {
        let pmuCore = store.pmu.cores.first { $0.id == core.id }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Core \(core.id)")
                    .font(.system(size: 11, weight: .semibold))
                Text(core.perfLevelName)
                    .font(.system(size: 9, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(levelColor(core.perfLevelName).opacity(0.15), in: Capsule())
                    .foregroundStyle(levelColor(core.perfLevelName))
                Spacer()
                Text(String(format: "%.0f%%", core.totalPercent))
                    .font(.system(size: 12, weight: .bold))
                    .monospacedDigit()
            }

            // Stacked User + System bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.blue)
                            .frame(width: max(0, min(1, core.userPercent / 100.0)) * geo.size.width)
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: max(0, min(1, core.systemPercent / 100.0)) * geo.size.width)
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 7)

            HStack {
                Text("U \(String(format: "%.0f%%", core.userPercent)) • S \(String(format: "%.0f%%", core.systemPercent))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if let pc = pmuCore, store.pmu.isActive {
                    Text(String(format: "%.2f IPC", pc.ipc))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .monospacedDigit()
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func levelColor(_ name: String) -> Color {
        if name.localizedCaseInsensitiveContains("super") { return .purple }
        if name.localizedCaseInsensitiveContains("perf") { return .blue }
        return .green
    }
}
