import SwiftUI
import Charts

struct OverviewView: View {
    @ObservedObject var store: TelemetryStore
    @Binding var selectedSection: SidebarSection

    private let kpiColumns = [
        GridItem(.adaptive(minimum: 205, maximum: 320), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hardwareBanner
                PMUStatusBanner(store: store)

                // Top KPI Grid
                LazyVGrid(columns: kpiColumns, spacing: 12) {
                    MetricCard(
                        title: "CPU Utilization",
                        value: Formatters.percent(store.cpu.totalPercent),
                        subtitle: "User \(Formatters.percent(store.cpu.userPercent)) • Sys \(Formatters.percent(store.cpu.systemPercent)) • Load \(String(format: "%.2f", store.cpu.loadAvg1))",
                        icon: "cpu",
                        accent: .blue,
                        badge: topClusterFreqLabel
                    )
                    .onTapGesture { selectedSection = .cpu }

                    MetricCard(
                        title: "Unified Memory",
                        value: "\(Formatters.bytes(store.memory.usedBytes))",
                        subtitle: "\(Formatters.percent(store.memory.usedPercent)) of \(Formatters.bytes(store.memory.totalBytes)) • Wired \(Formatters.bytes(store.memory.wiredBytes))",
                        icon: "square.stack.3d.up",
                        accent: pressureColor,
                        badge: store.memory.pressureLabel
                    )
                    .onTapGesture { selectedSection = .memory }

                    MetricCard(
                        title: "Memory Bandwidth",
                        value: store.memory.effectiveBandwidthBytesPerSec > 0
                            ? Formatters.rateBytes(store.memory.effectiveBandwidthBytesPerSec)
                            : "—",
                        subtitle: store.memory.hasIOReportDramBW
                            ? "DRAM R \(Formatters.rateBytes(store.memory.dramReadBytesPerSec)) • W \(Formatters.rateBytes(store.memory.dramWriteBytesPerSec))"
                            : (store.pmu.isActive ? "PMU MemSys + L1D WB" : "Enable PMU or run natively"),
                        icon: "waveform.path.ecg",
                        accent: .purple,
                        badge: store.memory.hasIOReportDramBW ? "DRAM" : (store.pmu.isActive ? "PMU" : nil)
                    )
                    .onTapGesture { selectedSection = .memory }

                    MetricCard(
                        title: store.pmu.isActive ? "Hardware IPC & L1D" : "User-Space IPC",
                        value: String(format: "%.2f IPC", store.pmu.isActive ? store.pmu.ipc : store.cpu.userProcessesIPC),
                        subtitle: store.pmu.isActive
                            ? "L1D Hit \(Formatters.percent(store.pmu.l1dHitRatePercent)) • \(String(format: "%.1f", store.pmu.gips)) GIPS"
                            : "\(String(format: "%.1f", store.cpu.userProcessesGIPS)) GIPS across \(store.cpu.userProcessesSampledCount) procs",
                        icon: "memorychip",
                        accent: .cyan,
                        badge: store.pmu.isActive ? "kpc" : "rusage"
                    )
                    .onTapGesture { selectedSection = .hardware }

                    MetricCard(
                        title: "Disk Throughput",
                        value: Formatters.rateBytes(store.disk.readBytesPerSec + store.disk.writeBytesPerSec),
                        subtitle: "R \(Formatters.rateBytes(store.disk.readBytesPerSec)) • W \(Formatters.rateBytes(store.disk.writeBytesPerSec))",
                        icon: "internaldrive",
                        accent: .green,
                        badge: String(format: "%.0f IOPS", store.disk.readIOPS + store.disk.writeIOPS)
                    )
                    .onTapGesture { selectedSection = .disk }

                    MetricCard(
                        title: "Network Activity",
                        value: Formatters.rateBytes(store.network.rxBytesPerSec + store.network.txBytesPerSec),
                        subtitle: "↓ \(Formatters.rateBytes(store.network.rxBytesPerSec)) • ↑ \(Formatters.rateBytes(store.network.txBytesPerSec))",
                        icon: "network",
                        accent: .orange,
                        badge: primaryInterfaceName
                    )
                    .onTapGesture { selectedSection = .network }

                    if store.battery.hasBattery {
                        MetricCard(
                            title: "Battery",
                            value: "\(store.battery.chargePercent)%",
                            subtitle: overviewBatterySubtitle,
                            icon: store.battery.isCharging ? "battery.100percent.bolt" : "battery.75percent",
                            accent: store.battery.isCharging ? .green : (store.battery.chargePercent <= 20 ? .red : .green),
                            badge: store.battery.shortBadge
                        )
                        .onTapGesture { selectedSection = .battery }
                    }
                }

                // Live Charts 2x2 Grid
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(title: "CPU Utilization", subtitle: "Stacked System + User (%)", icon: "cpu", accent: .blue) {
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
                            anomalyDates: store.anomalyDates
                        )
                    }

                    SectionCard(
                        title: store.memory.effectiveBandwidthBytesPerSec > 0 ? "Memory Bandwidth" : "Memory Utilization",
                        subtitle: store.memory.hasIOReportDramBW ? "DRAM Controller Read / Write (GB/s)" : "Physical Memory Pressure (%)",
                        icon: "waveform.path.ecg",
                        accent: .purple
                    ) {
                        if store.memory.hasIOReportDramBW {
                            DualRateChart(
                                history: store.history,
                                labelA: "Read",
                                colorA: .purple,
                                valueA: { $0.dramReadGBs },
                                labelB: "Write",
                                colorB: .pink,
                                valueB: { $0.dramWriteGBs },
                                unit: "GB/s",
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory
                            )
                        } else if store.pmu.isActive {
                            SingleRateChart(
                                history: store.history,
                                label: "Cache-to-DRAM BW",
                                color: .purple,
                                value: { $0.memoryBandwidthGBs },
                                unit: "GB/s",
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory
                            )
                        } else {
                            SingleRateChart(
                                history: store.history,
                                label: "Memory Used",
                                color: .purple,
                                value: { $0.memoryUsedPercent },
                                unit: "%",
                                fixedMax: 100,
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory
                            )
                        }
                    }

                    SectionCard(title: "Disk Read / Write", subtitle: "Physical Block Storage Throughput", icon: "internaldrive", accent: .green) {
                        DualRateChart(
                            history: store.history,
                            labelA: "Read",
                            colorA: .green,
                            valueA: { $0.diskReadMBs },
                            labelB: "Write",
                            colorB: .teal,
                            valueB: { $0.diskWriteMBs },
                            unit: "MB/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            anomalyDates: store.anomalyDates
                        )
                    }

                    SectionCard(title: "Network RX / TX", subtitle: "Active Non-Loopback Interfaces", icon: "network", accent: .orange) {
                        DualRateChart(
                            history: store.history,
                            labelA: "RX",
                            colorA: .orange,
                            valueA: { $0.netRxMBs },
                            labelB: "TX",
                            colorB: .yellow,
                            valueB: { $0.netTxMBs },
                            unit: "MB/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            anomalyDates: store.anomalyDates
                        )
                    }
                }

                // Bottom row: GPU + Power + Top Processes
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(title: "GPU & Power Telemetry", subtitle: store.gpu.model.isEmpty ? "Integrated Apple GPU" : store.gpu.model, icon: "bolt.fill", accent: .yellow) {
                        Button("Details") { selectedSection = .gpuAne }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                    } content: {
                        VStack(spacing: 10) {
                            if store.gpu.valid {
                                VStack(alignment: .leading, spacing: 4) {
                                    KeyValueRow(label: "GPU Device Utilization", value: Formatters.percent(store.gpu.deviceUtilizationPercent))
                                    GaugeBar(fraction: store.gpu.deviceUtilizationPercent / 100.0, color: .yellow)
                                }
                                KeyValueRow(label: "Renderer / Tiler", value: "\(Formatters.percent(store.gpu.rendererUtilizationPercent)) / \(Formatters.percent(store.gpu.tilerUtilizationPercent))")
                                KeyValueRow(label: "GPU Memory In Use", value: Formatters.bytes(store.gpu.inUseSystemMemoryBytes))
                                if store.gpu.frequencyMHz > 0 {
                                    KeyValueRow(label: "GPU Clock", value: Formatters.freqMHz(store.gpu.frequencyMHz))
                                }
                                Divider()
                            }

                            if store.power.hasPowerData {
                                KeyValueRow(
                                    label: store.power.smcSystemWatts > 0 ? "System Power (SMC)" : "Package Power",
                                    value: Formatters.watts(store.power.packageWatts),
                                    valueColor: .orange
                                )
                                if store.power.smcComputeWatts > 0 {
                                    KeyValueRow(label: "SoC Compute Rail", value: Formatters.watts(store.power.smcComputeWatts))
                                }
                                KeyValueRow(label: "CPU / GPU Power", value: "\(Formatters.watts(store.power.cpuWatts)) / \(Formatters.watts(store.power.gpuWatts))")
                                if store.power.dramWatts > 0 || store.power.aneWatts > 0 {
                                    KeyValueRow(label: "DRAM / ANE Power", value: "\(Formatters.watts(store.power.dramWatts)) / \(Formatters.watts(store.power.aneWatts))")
                                }
                                if !store.power.powerSource.isEmpty {
                                    KeyValueRow(label: "Power Telemetry", value: store.power.powerSource, valueColor: .secondary)
                                }
                                Divider()
                            }

                            KeyValueRow(label: "Thermal State", value: store.power.thermalState, valueColor: thermalColor)
                            if store.battery.hasBattery {
                                KeyValueRow(
                                    label: "Battery",
                                    value: overviewBatteryRowValue,
                                    valueColor: store.battery.isCharging ? .green : (store.battery.chargePercent <= 20 ? .red : .primary)
                                )
                                if store.battery.effectiveHealthPercent > 0 {
                                    KeyValueRow(
                                        label: "Battery Health",
                                        value: String(format: "%.1f%% • %d cycles", store.battery.effectiveHealthPercent, store.battery.cycleCount)
                                    )
                                }
                            } else if store.power.hasBattery {
                                KeyValueRow(
                                    label: "Battery",
                                    value: "\(store.power.batteryPercent)% (\(store.power.onACPower ? (store.power.isCharging ? "Charging" : "AC") : "Battery"))"
                                )
                            }
                            KeyValueRow(label: "System Uptime", value: Formatters.uptime(store.cpu.uptimeSeconds))
                        }
                    }
                    .frame(minWidth: 280, maxWidth: 360)

                    SectionCard(
                        title: "Top Active Processes",
                        subtitle: "Sorted by CPU % with live hardware IPC",
                        icon: "list.bullet.rectangle.portrait",
                        accent: .blue
                    ) {
                        Button("View All") { selectedSection = .processes }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                    } content: {
                        VStack(spacing: 6) {
                            HStack {
                                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                                Text("CPU %").frame(width: 62, alignment: .trailing)
                                Text("IPC").frame(width: 52, alignment: .trailing)
                                Text("Memory").frame(width: 76, alignment: .trailing)
                                Text("Disk I/O").frame(width: 82, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                            Divider()

                            ForEach(topProcesses) { proc in
                                HStack {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(proc.name)
                                            .font(.system(size: 12, weight: .medium))
                                            .lineLimit(1)
                                        Text("PID \(proc.pid) • \(proc.user)")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(String(format: "%.1f%%", proc.cpuPercent))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(proc.cpuPercent > 50 ? .orange : .primary)
                                        .monospacedDigit()
                                        .frame(width: 62, alignment: .trailing)

                                    Text(proc.ipc > 0 ? String(format: "%.2f", proc.ipc) : "—")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.cyan)
                                        .monospacedDigit()
                                        .frame(width: 52, alignment: .trailing)

                                    Text(Formatters.bytes(proc.effectiveMemoryBytes))
                                        .font(.system(size: 12))
                                        .monospacedDigit()
                                        .frame(width: 76, alignment: .trailing)

                                    Text(Formatters.rateBytes(proc.diskReadBytesPerSec + proc.diskWriteBytesPerSec))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                        .frame(width: 82, alignment: .trailing)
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

    private var hardwareBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Image(systemName: "cpu.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(store.hardware.cpuBrand)
                        .font(.system(size: 16, weight: .bold))
                    if !store.hardware.modelID.isEmpty {
                        Text(store.hardware.modelID)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    if store.hardware.hasSME2 {
                        featureTag("SME2", color: .purple)
                    } else if store.hardware.hasSME {
                        featureTag("SME", color: .purple)
                    }
                    if store.hardware.hasMTE {
                        featureTag("MTE", color: .teal)
                    }
                }

                Text(topologySummaryLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("macOS \(store.hardware.osVersion)")
                    .font(.system(size: 12, weight: .medium))
                Text("\(store.hardware.arch) • \(store.hardware.cacheLineBytes)B line • \(store.hardware.pageSizeBytes / 1024)KB page")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func featureTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var topologySummaryLine: String {
        let levels = store.hardware.perfLevels.map { "\($0.physicalCPUs) \($0.name)" }.joined(separator: " + ")
        let gpuPart = store.hardware.gpuCoreCount > 0 ? " • \(store.hardware.gpuCoreCount)-Core GPU" : ""
        return "\(store.hardware.physicalCPUCount) CPU Cores (\(levels))\(gpuPart) • \(Formatters.bytes(store.hardware.totalMemoryBytes)) Unified Memory"
    }

    private var topClusterFreqLabel: String? {
        guard let maxCl = store.cpu.clusters.max(by: { $0.frequencyMHz < $1.frequencyMHz }),
              maxCl.frequencyMHz > 0 else { return nil }
        return Formatters.freqMHz(maxCl.frequencyMHz)
    }

    private var primaryInterfaceName: String? {
        store.network.interfaces.first(where: { !$0.isLoopback && $0.isUp && !$0.ipv4.isEmpty })?.name
    }

    private var pressureColor: Color {
        switch store.memory.pressureLevel {
        case 1: return .green
        case 2: return .orange
        default: return .red
        }
    }

    private var thermalColor: Color {
        switch store.power.thermalLevel {
        case 0: return .green
        case 1: return .yellow
        case 2: return .orange
        default: return .red
        }
    }

    private var topProcesses: [ProcessEntry] {
        Array(store.processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(7))
    }

    private var overviewBatterySubtitle: String {
        let b = store.battery
        var parts: [String] = []
        if abs(b.batteryPowerWatts) >= 0.05 {
            parts.append(Formatters.signedWatts(b.batteryPowerWatts))
        }
        if b.timeRemainingMinutes >= 0 && !b.fullyCharged {
            parts.append(Formatters.durationMinutes(b.timeRemainingMinutes))
        } else if b.effectiveHealthPercent > 0 {
            parts.append(String(format: "Health %.0f%%", b.effectiveHealthPercent))
        }
        if b.temperatureC > 0 {
            parts.append(String(format: "%.1f°C", b.temperatureC))
        }
        return parts.isEmpty ? b.stateLabel : parts.joined(separator: " • ")
    }

    private var overviewBatteryRowValue: String {
        let b = store.battery
        let pwr = abs(b.batteryPowerWatts) >= 0.05 ? " • \(Formatters.signedWatts(b.batteryPowerWatts))" : ""
        return "\(b.chargePercent)% (\(b.stateLabel))\(pwr)"
    }
}
