import SwiftUI
import Charts

struct GPUAndANEView: View {
    @ObservedObject var store: TelemetryStore

    private let kpiColumns = [
        GridItem(.adaptive(minimum: 195, maximum: 300), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                gpuBanner

                // GPU KPI Grid
                LazyVGrid(columns: kpiColumns, spacing: 12) {
                    MetricCard(
                        title: "GPU Utilization",
                        value: Formatters.percent(store.gpu.deviceUtilizationPercent),
                        subtitle: "Renderer \(Formatters.percent(store.gpu.rendererUtilizationPercent)) • Tiler \(Formatters.percent(store.gpu.tilerUtilizationPercent))",
                        icon: "sparkles.rectangle.stack",
                        accent: .yellow,
                        badge: store.gpu.coreCount > 0 ? "\(store.gpu.coreCount) CORES" : nil
                    )

                    MetricCard(
                        title: "GPU Clock & Residency",
                        value: store.gpu.frequencyMHz > 0 ? Formatters.freqMHz(store.gpu.frequencyMHz) : "—",
                        subtitle: "Active \(Formatters.percent(store.gpu.activeResidencyPercent))" +
                            (store.gpu.maxFrequencyMHz > 0 ? " • Max \(Formatters.freqMHz(store.gpu.maxFrequencyMHz))" : ""),
                        icon: "bolt.horizontal.circle",
                        accent: .orange
                    )

                    MetricCard(
                        title: "GPU Fabric / DRAM BW",
                        value: Formatters.rateBytes(store.gpu.fabricTotalBytesPerSec),
                        subtitle: "DRAM \(Formatters.rateBytes(store.gpu.dramTotalBytesPerSec)) • SLC Hit ~\(Formatters.percent(store.gpu.slcAbsorptionPercent, decimals: 0))",
                        icon: "waveform.path.ecg",
                        accent: .purple,
                        badge: "AF / DCS"
                    )

                    MetricCard(
                        title: "GPU Memory Latency",
                        value: store.gpu.memLatencyAvgCycles > 0 ? String(format: "%.0f cyc", store.gpu.memLatencyAvgCycles) : "—",
                        subtitle: store.gpu.memLatencyP95Cycles > 0
                            ? String(format: "p95 %.0f cyc • %.0f avg in-flight", store.gpu.memLatencyP95Cycles, store.gpu.memInFlightAvg)
                            : "PMP0 AGX hardware latency",
                        icon: "timer",
                        accent: .cyan
                    )

                    MetricCard(
                        title: "GPU Power & Temp",
                        value: Formatters.watts(store.gpu.totalWatts > 0 ? store.gpu.totalWatts : store.power.gpuWatts),
                        subtitle: "AGX \(Formatters.watts(store.gpu.agxWatts)) • AFR \(Formatters.watts(store.gpu.afrWatts))" +
                            (store.gpu.tempCelsius > 0 ? String(format: " • %.1f°C", store.gpu.tempCelsius) : ""),
                        icon: "flame.fill",
                        accent: .red,
                        badge: store.gpu.tempCelsius > 0 ? String(format: "%.0f°C", store.gpu.tempCelsius) : nil
                    )

                    MetricCard(
                        title: "GPU Unified Memory",
                        value: Formatters.bytes(store.gpu.inUseSystemMemoryBytes),
                        subtitle: "Alloc \(Formatters.bytes(store.gpu.allocSystemMemoryBytes))" +
                            (store.gpu.recommendedMaxWorkingSetBytes > 0 ? " / \(Formatters.bytes(store.gpu.recommendedMaxWorkingSetBytes)) max" : ""),
                        icon: "memorychip",
                        accent: .blue
                    )
                }

                // 2x2 GPU Live Oscilloscope Charts
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(title: "GPU Engine Utilization", subtitle: "Renderer (3D/Compute) vs Tiler (%)", icon: "gauge.with.needle", accent: .yellow) {
                        DualRateChart(
                            history: store.history,
                            labelA: "Renderer",
                            colorA: .yellow,
                            valueA: { $0.gpuRendererPercent },
                            labelB: "Tiler",
                            colorB: .orange,
                            valueB: { $0.gpuTilerPercent },
                            unit: "%",
                            fixedMax: 100,
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }

                    SectionCard(title: "GPU Fabric vs DRAM Bandwidth", subtitle: "Apple Fabric (AF BW) vs DRAM Controller (DCS BW) — gap is SLC hit traffic", icon: "waveform.path.ecg", accent: .purple) {
                        DualRateChart(
                            history: store.history,
                            labelA: "Fabric (AF)",
                            colorA: .purple,
                            valueA: { $0.gpuFabricGBs },
                            labelB: "DRAM (DCS)",
                            colorB: .pink,
                            valueB: { $0.gpuDramGBs },
                            unit: "GB/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }

                    SectionCard(title: "GPU Hardware Memory Latency", subtitle: "Average vs p95 memory latency in GPU clock cycles (PMP0 AGX)", icon: "timer", accent: .cyan) {
                        DualRateChart(
                            history: store.history,
                            labelA: "p95",
                            colorA: .orange,
                            valueA: { $0.gpuMemLatencyP95Cyc },
                            labelB: "Avg",
                            colorB: .cyan,
                            valueB: { $0.gpuMemLatencyCyc },
                            unit: "cyc",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }

                    SectionCard(title: "GPU Power Draw (Stacked)", subtitle: "AGX Shader Cores + AFR Memory Fabric (Watts)", icon: "bolt.fill", accent: .red) {
                        DualRateChart(
                            history: store.history,
                            labelA: "AGX Cores",
                            colorA: .red,
                            valueA: { $0.gpuAgxWatts },
                            labelB: "AFR Fabric",
                            colorB: .orange,
                            valueB: { $0.gpuAfrWatts },
                            unit: "W",
                            stacked: true,
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }
                }

                // 3-Column GPU Deep Diagnostics
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(title: "Engine Queue Submissions", subtitle: "Compute (CDM) vs Geometry (GTP) vs Fragment (FRG)", icon: "square.stack.3d.forward.dottedline", accent: .yellow) {
                        let maxQ = max(1.0, max(store.gpu.computeCDMRate, max(store.gpu.geometryGTPRate, store.gpu.fragmentFRGRate)))
                        VStack(spacing: 9) {
                            queueBar("Compute (CDM)", rate: store.gpu.computeCDMRate, maxRate: maxQ, color: .cyan)
                            queueBar("Geometry / Tiler (GTP)", rate: store.gpu.geometryGTPRate, maxRate: maxQ, color: .orange)
                            queueBar("Fragment / 3D (FRG)", rate: store.gpu.fragmentFRGRate, maxRate: maxQ, color: .yellow)
                            Divider()
                            KeyValueRow(label: "Total Submissions", value: Formatters.countRate(store.gpu.totalSubmissionsRate))
                            KeyValueRow(label: "In-Flight Mem Trans", value: store.gpu.memInFlightAvg > 0
                                ? String(format: "%.0f avg / %.0f p95", store.gpu.memInFlightAvg, store.gpu.memInFlightP95)
                                : "—")
                        }
                    }

                    SectionCard(title: "Memory, Tiling & Stability", subtitle: "IOAccelerator & Metal memory structures", icon: "square.grid.3x3.topleft.filled", accent: .blue) {
                        VStack(spacing: 7) {
                            KeyValueRow(label: "In-Use System Memory", value: Formatters.bytes(store.gpu.inUseSystemMemoryBytes))
                            KeyValueRow(label: "Allocated System Memory", value: Formatters.bytes(store.gpu.allocSystemMemoryBytes))
                            KeyValueRow(label: "Parameter Buffer (PB)", value: Formatters.bytes(store.gpu.allocatedPBSizeBytes))
                            KeyValueRow(label: "Tiled Scene Bytes", value: Formatters.bytes(store.gpu.tiledSceneBytes))
                            Divider()
                            KeyValueRow(
                                label: "Split Scene Count",
                                value: "\(store.gpu.splitSceneCount)",
                                valueColor: store.gpu.splitSceneCount > 0 ? .orange : .primary
                            )
                            KeyValueRow(
                                label: "GPU Recoveries / Kills",
                                value: "\(store.gpu.recoveryCount) rec • \(store.gpu.restartsDelta) rst • \(store.gpu.killsDelta) kill",
                                valueColor: (store.gpu.recoveryCount + store.gpu.restartsDelta + store.gpu.killsDelta) > 0 ? .red : .green
                            )
                        }
                    }

                    SectionCard(title: "Throttling & Performance Limiters", subtitle: "GPU PMU_RC, Power Zones & Throttlers", icon: "exclamationmark.triangle", accent: .orange) {
                        VStack(spacing: 7) {
                            KeyValueRow(
                                label: "Lost Perf Reason",
                                value: store.gpu.lostPerfReason.isEmpty ? "NONE" : store.gpu.lostPerfReason,
                                valueColor: store.gpu.lostPerfPercent > 1.0 ? .orange : .green
                            )
                            KeyValueRow(label: "Lost Perf Duty Cycle", value: Formatters.percent(store.gpu.lostPerfPercent))
                            KeyValueRow(label: "Power Zone State", value: store.gpu.powerZone.isEmpty ? "NO_ZONE" : store.gpu.powerZone)
                            Divider()
                            KeyValueRow(label: "CS Throttle (DPE)", value: Formatters.countRate(store.gpu.csThrottleDPERate))
                            KeyValueRow(label: "GPU Throttle Total", value: Formatters.countRate(store.gpu.throttleTotalRate))
                            KeyValueRow(
                                label: "Under-Voltage Warning",
                                value: store.gpu.uvWarnActive ? "ACTIVE" : "Clear",
                                valueColor: store.gpu.uvWarnActive ? .red : .green
                            )
                        }
                    }
                }

                // Top GPU Processes Table
                SectionCard(
                    title: "Top GPU Processes",
                    subtitle: "Live per-process Metal/OpenGL GPU % and cumulative GPU time (IOAccelerator AGXDeviceUserClient)",
                    icon: "list.bullet.rectangle",
                    accent: .yellow
                ) {
                    if store.gpu.topProcesses.isEmpty {
                        Text("No active GPU user clients detected.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 4) {
                            HStack {
                                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                                Text("PID").frame(width: 64, alignment: .trailing)
                                Text("API").frame(width: 68, alignment: .trailing)
                                Text("GPU %").frame(width: 78, alignment: .trailing)
                                Text("Cumulative GPU Time").frame(width: 140, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(store.gpu.topProcesses.prefix(10)) { gp in
                                HStack {
                                    Text(gp.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(gp.pid)").foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                                    Text(gp.api).foregroundStyle(.secondary).frame(width: 68, alignment: .trailing)
                                    Text(String(format: "%.1f%%", gp.gpuPercent))
                                        .fontWeight(gp.gpuPercent > 5 ? .semibold : .regular)
                                        .foregroundStyle(gp.gpuPercent > 25 ? .orange : (gp.gpuPercent > 1 ? .yellow : .primary))
                                        .frame(width: 78, alignment: .trailing)
                                    Text(formatGPUTime(gp.totalGPUTimeSeconds))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 140, alignment: .trailing)
                                }
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                Divider().padding(.vertical, 4)

                // =========================================================
                // NEURAL ENGINE (ANE) HARDWARE SECTION
                // =========================================================
                aneBanner

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "ANE Compute Engagement",
                        value: Formatters.percent(store.ane.computeEngagementPercent),
                        subtitle: "PMP0 Fast-Die CE histogram (ANE0)",
                        icon: "brain.head.profile",
                        accent: .teal,
                        badge: store.ane.isExclaveProxy ? "EXCLAVE" : nil
                    )

                    MetricCard(
                        title: "ANE Fabric Bandwidth",
                        value: Formatters.rateBytes(store.ane.totalFabricBytesPerSec),
                        subtitle: "L0 \(Formatters.rateBytes(store.ane.fabricL0ReadBytesPerSec + store.ane.fabricL0WriteBytesPerSec)) • L1 \(Formatters.rateBytes(store.ane.fabricL1ReadBytesPerSec + store.ane.fabricL1WriteBytesPerSec))",
                        icon: "arrow.left.arrow.right",
                        accent: .mint,
                        badge: "L0 + L1"
                    )

                    MetricCard(
                        title: "ANE DRAM Bandwidth",
                        value: Formatters.rateBytes(store.ane.totalDRAMBytesPerSec),
                        subtitle: "SOC-NI Uplink \(Formatters.rateBytes(store.ane.socNIUplinkBytesPerSec))",
                        icon: "waveform.path.ecg",
                        accent: .indigo
                    )

                    MetricCard(
                        title: "ANE Power & Throttling",
                        value: Formatters.watts(store.ane.powerWatts),
                        subtitle: aneThrottleSummary,
                        icon: "bolt.shield",
                        accent: aneAnyThrottling ? .orange : .green
                    )
                }

                HStack(alignment: .top, spacing: 12) {
                    SectionCard(title: "ANE Fabric vs DRAM Bandwidth", subtitle: "Dual-link L0+L1 Apple Fabric vs DRAM Controller traffic (GB/s)", icon: "brain", accent: .teal) {
                        DualRateChart(
                            history: store.history,
                            labelA: "Fabric (AF)",
                            colorA: .teal,
                            valueA: { $0.aneFabricGBs },
                            labelB: "DRAM (DCS)",
                            colorB: .indigo,
                            valueB: { $0.aneDramGBs },
                            unit: "GB/s",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }

                    SectionCard(title: "ANE Voltage Floors & Hardware Throttles", subtitle: "PMP0 SOC Floor residency + SoC Stats throttle duty cycle", icon: "dial.high", accent: .mint) {
                        VStack(spacing: 8) {
                            KeyValueRow(label: "Voltage Floor VMIN / VNOM", value: "\(Formatters.percent(store.ane.vminPercent)) / \(Formatters.percent(store.ane.vnomPercent))")
                            KeyValueRow(label: "Voltage Floor VMAX / VOVD", value: "\(Formatters.percent(store.ane.vmaxPercent)) / \(Formatters.percent(store.ane.vovdPercent))", valueColor: store.ane.vovdPercent > 1 ? .orange : .primary)
                            Divider()
                            KeyValueRow(label: "HW Throttle Trigger", value: Formatters.percent(store.ane.throttleHWPercent), valueColor: store.ane.throttleHWPercent > 0.1 ? .orange : .green)
                            KeyValueRow(label: "Peak Power (PPT) Throttle", value: Formatters.percent(store.ane.throttlePPTPercent), valueColor: store.ane.throttlePPTPercent > 0.1 ? .orange : .green)
                            KeyValueRow(label: "Clock / Dither Throttle", value: Formatters.percent(store.ane.throttleClkPercent), valueColor: store.ane.throttleClkPercent > 0.1 ? .orange : .green)
                            KeyValueRow(label: "SW Throttle / PWRS Events", value: "\(Formatters.percent(store.ane.throttleSWPercent)) • \(Formatters.countRate(store.ane.powerThrottleRate))")
                        }
                    }
                    .frame(minWidth: 300, maxWidth: 390)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Banners & Helpers

    private var gpuBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.orange, .yellow], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 42, height: 42)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(store.gpu.model.isEmpty ? "Apple Silicon GPU" : "\(store.gpu.model) GPU")
                        .font(.system(size: 15, weight: .bold))
                    if !store.gpu.metalPlugin.isEmpty {
                        Text(store.gpu.metalPlugin)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.yellow.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(store.gpu.coreCount)-Core Integrated GPU • Unified Memory Working Set \(Formatters.bytes(store.gpu.recommendedMaxWorkingSetBytes)) • Zero-root IOReport + PMP0 + IOAccelerator")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var aneBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.teal, .mint], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 38, height: 38)
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Apple Neural Engine (ANE)")
                        .font(.system(size: 14, weight: .bold))
                    if !store.ane.driverName.isEmpty {
                        Text(store.ane.driverName)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.teal.opacity(0.16), in: Capsule())
                            .foregroundStyle(.teal)
                    }
                    if store.ane.isExclaveProxy {
                        Text("Secure Exclave")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.indigo.opacity(0.16), in: Capsule())
                            .foregroundStyle(.indigo)
                    }
                }
                Text("Dual-Link L0/L1 Fabric & DRAM Bandwidth, Compute Engine Engagement & Hardware Throttle Telemetry")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(store.ane.firmwareLoaded ? "Firmware Ready" : (store.ane.available ? "Detected" : "Standby"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.teal)
        }
        .padding(11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func queueBar(_ title: String, rate: Double, maxRate: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(Formatters.countRate(rate))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                    .monospacedDigit()
            }
            GaugeBar(fraction: rate / maxRate, color: color)
        }
    }

    private func formatGPUTime(_ seconds: Double) -> String {
        if seconds >= 3600 {
            let h = Int(seconds) / 3600
            let m = (Int(seconds) % 3600) / 60
            return "\(h)h \(m)m"
        } else if seconds >= 60 {
            let m = Int(seconds) / 60
            let s = Int(seconds) % 60
            return "\(m)m \(s)s"
        }
        return String(format: "%.1fs", seconds)
    }

    private var aneAnyThrottling: Bool {
        store.ane.throttleHWPercent > 0.1 || store.ane.throttlePPTPercent > 0.1 || store.ane.throttleClkPercent > 0.1
    }

    private var aneThrottleSummary: String {
        if aneAnyThrottling {
            return String(format: "HW %.1f%% • PPT %.1f%%", store.ane.throttleHWPercent, store.ane.throttlePPTPercent)
        }
        return "No hardware throttling"
    }
}
