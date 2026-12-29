import SwiftUI
import Charts

struct MemoryView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // KPI Cards
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Memory Used",
                        value: Formatters.bytes(store.memory.usedBytes),
                        subtitle: "\(Formatters.percent(store.memory.usedPercent)) of \(Formatters.bytes(store.memory.totalBytes))",
                        icon: "square.stack.3d.up",
                        accent: pressureColor,
                        badge: store.memory.pressureLabel
                    )
                    MetricCard(
                        title: "Memory Bandwidth",
                        value: store.memory.effectiveBandwidthBytesPerSec > 0
                            ? Formatters.rateBytes(store.memory.effectiveBandwidthBytesPerSec)
                            : "—",
                        subtitle: store.memory.hasIOReportDramBW
                            ? "R \(Formatters.rateBytes(store.memory.dramReadBytesPerSec)) • W \(Formatters.rateBytes(store.memory.dramWriteBytesPerSec))"
                            : (store.pmu.isActive ? "PMU MemSys + L1D WB" : "IOReport / PMU"),
                        icon: "waveform.path.ecg",
                        accent: .purple,
                        badge: store.memory.hasIOReportDramBW ? "DRAM" : (store.pmu.isActive ? "PMU" : nil)
                    )
                    MetricCard(
                        title: "Compressed Memory",
                        value: Formatters.bytes(store.memory.compressorBytes),
                        subtitle: store.memory.compressionRatio > 0
                            ? String(format: "%.2fx ratio (orig %@)", store.memory.compressionRatio, Formatters.bytes(store.memory.compressedUncompressedBytes))
                            : "No compressed pages",
                        icon: "arrow.down.right.and.arrow.up.left",
                        accent: .indigo
                    )
                    MetricCard(
                        title: "Swap Used",
                        value: Formatters.bytes(store.memory.swapUsedBytes),
                        subtitle: "Allocated \(Formatters.bytes(store.memory.swapTotalBytes)) • In \(Formatters.countRate(store.memory.swapinsPerSec))",
                        icon: "arrow.left.arrow.right.square",
                        accent: store.memory.swapUsedBytes > 0 ? .orange : .green
                    )
                }

                // Memory Composition Stacked Bar
                SectionCard(
                    title: "Unified Physical Memory Composition",
                    subtitle: "Total \(Formatters.bytes(store.memory.totalBytes)) • Page Size \(store.hardware.pageSizeBytes / 1024) KB",
                    icon: "chart.bar.fill",
                    accent: .purple
                ) {
                    VStack(spacing: 12) {
                        stackedMemoryBar

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 10)], spacing: 8) {
                            legendTile("App (Internal)", store.memory.internalBytes, .blue)
                            legendTile("Wired (Kernel)", store.memory.wiredBytes, .orange)
                            legendTile("Compressed", store.memory.compressorBytes, .purple)
                            legendTile("File Cache (Ext)", store.memory.externalBytes, .green)
                            legendTile("Purgeable", store.memory.purgeableBytes, .teal)
                            legendTile("Free / Speculative", store.memory.freeBytes + store.memory.speculativeBytes, .gray)
                        }
                    }
                }

                // Bandwidth & Usage Charts
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(
                        title: "Hardware Memory Bandwidth",
                        subtitle: store.memory.hasIOReportDramBW ? "DRAM Controller Read / Write (IOReport)" : "CPU Cache-to-Memory Traffic (PMU)",
                        icon: "waveform.path.ecg",
                        accent: .purple
                    ) {
                        if store.memory.hasIOReportDramBW {
                            DualRateChart(
                                history: store.history,
                                labelA: "DRAM Read",
                                colorA: .purple,
                                valueA: { $0.dramReadGBs },
                                labelB: "DRAM Write",
                                colorB: .pink,
                                valueB: { $0.dramWriteGBs },
                                unit: "GB/s",
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory,
                                height: 155
                            )
                        } else {
                            SingleRateChart(
                                history: store.history,
                                label: "Bandwidth",
                                color: .purple,
                                value: { $0.memoryBandwidthGBs },
                                unit: "GB/s",
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory,
                                height: 155
                            )
                        }
                    }

                    SectionCard(
                        title: "Physical Memory Utilization History",
                        subtitle: "App + Wired + Compressed percentage over time",
                        icon: "chart.xyaxis.line",
                        accent: .blue
                    ) {
                        SingleRateChart(
                            history: store.history,
                            label: "Used %",
                            color: .blue,
                            value: { $0.memoryUsedPercent },
                            unit: "%",
                            fixedMax: 100,
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 155
                        )
                    }
                }

                // VM Paging & Hardware Bandwidth Channels
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(title: "VM Paging, Faults & Compressor Activity", subtitle: "Real-time Mach VM kernel counters", icon: "cpu", accent: .indigo) {
                        VStack(spacing: 7) {
                            KeyValueRow(label: "Page Faults / sec", value: Formatters.countRate(store.memory.faultsPerSec))
                            KeyValueRow(label: "Copy-on-Write Faults / sec", value: Formatters.countRate(store.memory.cowFaultsPerSec))
                            KeyValueRow(label: "Zero-Fill Pages / sec", value: Formatters.countRate(store.memory.zeroFillsPerSec))
                            Divider()
                            KeyValueRow(label: "Pageins / sec", value: Formatters.countRate(store.memory.pageinsPerSec))
                            KeyValueRow(label: "Pageouts / sec", value: Formatters.countRate(store.memory.pageoutsPerSec))
                            KeyValueRow(label: "Compressions / sec", value: Formatters.countRate(store.memory.compressionsPerSec))
                            KeyValueRow(label: "Decompressions / sec", value: Formatters.countRate(store.memory.decompressionsPerSec))
                            KeyValueRow(label: "Swapins / Swapouts", value: "\(Formatters.countRate(store.memory.swapinsPerSec)) / \(Formatters.countRate(store.memory.swapoutsPerSec))")
                        }
                    }

                    SectionCard(title: "Cache-to-Memory & Fabric Channels", subtitle: "PMU cache-line bandwidth + IOReport DCS/AMC channels", icon: "memorychip", accent: .purple) {
                        let pmuCacheActive = store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .cache)
                        let pmuMemSysActive = store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .cache || store.pmuMode == .sources)
                        VStack(spacing: 7) {
                            KeyValueRow(
                                label: "PMU L1D Fill Bandwidth",
                                value: pmuCacheActive && store.pmu.hasCacheGroup
                                    ? Formatters.rateBytes(store.memory.pmuL1DMissBWBytesPerSec)
                                    : (store.pmu.isActive ? "Disabled (\(store.pmuMode.title))" : "—"),
                                valueColor: pmuCacheActive ? .primary : .secondary
                            )
                            KeyValueRow(
                                label: "PMU L1D Writeback BW",
                                value: pmuCacheActive && store.pmu.hasCacheGroup
                                    ? Formatters.rateBytes(store.memory.pmuL1DWritebackBWBytesPerSec)
                                    : (store.pmu.isActive ? "Disabled (\(store.pmuMode.title))" : "—"),
                                valueColor: pmuCacheActive ? .primary : .secondary
                            )
                            KeyValueRow(
                                label: "PMU MemSys / DRAM Load BW",
                                value: pmuMemSysActive
                                    ? Formatters.rateBytes(store.memory.pmuMemSysLoadBWBytesPerSec)
                                    : (store.pmu.isActive ? "Disabled (\(store.pmuMode.title))" : "—"),
                                valueColor: pmuMemSysActive ? .primary : .secondary
                            )
                            if !store.memory.bwChannels.isEmpty {
                                Divider()
                                ForEach(store.memory.bwChannels.prefix(8)) { ch in
                                    KeyValueRow(
                                        label: "\(ch.group): \(ch.name)",
                                        value: ch.unit == "GB/s"
                                            ? String(format: "%.2f GB/s", ch.ratePerSec)
                                            : "\(Formatters.countRate(ch.ratePerSec)) \(ch.unit)"
                                    )
                                }
                            } else if !store.memory.hasIOReportDramBW {
                                Divider()
                                Text("Run MacView natively for IOReport DCS/AMC memory controller channels, or enable Hardware PMU for live cache-to-DRAM fill bandwidth.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // Top Memory Consumers
                SectionCard(title: "Top Memory Consumers", subtitle: "Sorted by physical memory footprint (ri_phys_footprint)", icon: "list.number", accent: .blue) {
                    VStack(spacing: 4) {
                        HStack {
                            Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                            Text("PID").frame(width: 60, alignment: .trailing)
                            Text("Footprint").frame(width: 90, alignment: .trailing)
                            Text("RSS").frame(width: 90, alignment: .trailing)
                            Text("Wired").frame(width: 80, alignment: .trailing)
                            Text("Virtual").frame(width: 90, alignment: .trailing)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        Divider()

                        ForEach(topMemProcesses) { p in
                            HStack {
                                Text(p.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(p.pid)").foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                                Text(Formatters.bytes(p.effectiveMemoryBytes)).fontWeight(.semibold).foregroundStyle(.blue).frame(width: 90, alignment: .trailing)
                                Text(Formatters.bytes(p.rssBytes)).frame(width: 90, alignment: .trailing)
                                Text(Formatters.bytes(p.wiredBytes)).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                Text(Formatters.bytes(p.virtualBytes)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var stackedMemoryBar: some View {
        let total = max(1.0, Double(store.memory.totalBytes))
        let appFrac = Double(store.memory.internalBytes) / total
        let wiredFrac = Double(store.memory.wiredBytes) / total
        let compFrac = Double(store.memory.compressorBytes) / total
        let cacheFrac = Double(store.memory.externalBytes) / total

        return GeometryReader { geo in
            HStack(spacing: 1) {
                Rectangle().fill(Color.blue).frame(width: max(0, appFrac * geo.size.width))
                Rectangle().fill(Color.orange).frame(width: max(0, wiredFrac * geo.size.width))
                Rectangle().fill(Color.purple).frame(width: max(0, compFrac * geo.size.width))
                Rectangle().fill(Color.green.opacity(0.8)).frame(width: max(0, cacheFrac * geo.size.width))
                Rectangle().fill(Color.primary.opacity(0.08))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(height: 18)
    }

    private func legendTile(_ title: String, _ bytes: UInt64, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
                Text(Formatters.bytes(bytes)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            Spacer()
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private var pressureColor: Color {
        switch store.memory.pressureLevel {
        case 1: return .green
        case 2: return .orange
        default: return .red
        }
    }

    private var topMemProcesses: [ProcessEntry] {
        Array(store.processes.sorted { $0.effectiveMemoryBytes > $1.effectiveMemoryBytes }.prefix(10))
    }
}
