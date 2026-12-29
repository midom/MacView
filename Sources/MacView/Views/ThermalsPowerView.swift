import SwiftUI
import Charts

struct ThermalsPowerView: View {
    @ObservedObject var store: TelemetryStore
    @State private var selectedTempCategory: String = "All"

    private let tempCategories = ["All", "CPU / SoC", "GPU", "NAND / SSD", "Memory / VR", "Power", "Board"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Top KPIs
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "System Power (SMC)",
                        value: store.power.hasPowerData ? Formatters.watts(store.power.packageWatts) : "—",
                        subtitle: store.power.smcDCInWatts > 0
                            ? "DC-In \(Formatters.watts(store.power.smcDCInWatts)) • Compute \(Formatters.watts(store.power.smcComputeWatts))"
                            : (store.power.powerSource.isEmpty ? "AppleSMC power rails" : store.power.powerSource),
                        icon: "bolt.fill",
                        accent: .orange,
                        badge: store.power.onACPower ? "AC" : "BAT"
                    )

                    MetricCard(
                        title: "Peak CPU / SoC Temp",
                        value: store.thermals.cpuMaxTempC > 0 ? String(format: "%.1f °C", store.thermals.cpuMaxTempC) : "—",
                        subtitle: store.thermals.boardAvgTempC > 0
                            ? String(format: "Board Avg %.1f °C • NAND %.1f °C", store.thermals.boardAvgTempC, store.thermals.nandMaxTempC)
                            : "\(store.thermals.temps.count) SMC sensors",
                        icon: "thermometer.high",
                        accent: tempColor(store.thermals.cpuMaxTempC)
                    )

                    MetricCard(
                        title: "GPU Die Temp",
                        value: effectiveGPUTemp > 0 ? String(format: "%.1f °C", effectiveGPUTemp) : "—",
                        subtitle: store.gpu.totalWatts > 0 ? "GPU Power \(Formatters.watts(store.gpu.totalWatts))" : "SMC & GPU thermal diode",
                        icon: "flame.fill",
                        accent: tempColor(effectiveGPUTemp)
                    )

                    MetricCard(
                        title: "Cooling Fans",
                        value: fanSummaryValue,
                        subtitle: fanSummarySubtitle,
                        icon: "fanblades.fill",
                        accent: .cyan,
                        badge: store.thermals.fans.isEmpty ? "PASSIVE" : "\(store.thermals.fans.count) FANS"
                    )

                    MetricCard(
                        title: "CPU Speed Limit",
                        value: "\(store.thermals.cpuSpeedLimitPercent)%",
                        subtitle: "Thermal: \(store.power.thermalState) • Sched \(store.thermals.cpuSchedulerLimitPercent)%",
                        icon: "gauge.with.needle",
                        accent: store.thermals.cpuSpeedLimitPercent < 95 ? .red : .green,
                        badge: store.power.thermalState.uppercased()
                    )
                }

                // Live Power & Thermal Charts
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(
                        title: "Power Draw History (Watts)",
                        subtitle: "AppleSMC Total System (PSTR) vs SoC Compute Rail (PHPC)",
                        icon: "bolt.circle.fill",
                        accent: .orange
                    ) {
                        DualRateChart(
                            history: store.history,
                            labelA: "System Total",
                            colorA: .orange,
                            valueA: { $0.packageWatts },
                            labelB: "SoC Compute",
                            colorB: .yellow,
                            valueB: { $0.smcComputeWatts },
                            unit: "W",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 160
                        )
                    }

                    SectionCard(
                        title: "Thermal Envelope (°C)",
                        subtitle: "Peak CPU / SoC Die vs GPU Temperature",
                        icon: "thermometer.medium",
                        accent: .red
                    ) {
                        DualRateChart(
                            history: store.history,
                            labelA: "CPU Peak",
                            colorA: .red,
                            valueA: { $0.cpuMaxTempC },
                            labelB: "GPU Die",
                            colorB: .orange,
                            valueB: { $0.gpuTempC },
                            unit: "°C",
                            fixedMax: 110,
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 160
                        )
                    }
                }

                // Cooling Fans + SMC Power Rails
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(
                        title: "Hardware Cooling Fans",
                        subtitle: "Live AppleSMC tachometer (RPM, target & duty cycle)",
                        icon: "fanblades",
                        accent: .cyan
                    ) {
                        if store.thermals.fans.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("No active hardware fans reported by AppleSMC.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text("Fanless Apple Silicon Macs (e.g. MacBook Air) use passive thermal dissipation.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 8)
                        } else {
                            VStack(spacing: 12) {
                                ForEach(store.thermals.fans) { fan in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text("Fan \(fan.index)")
                                                .font(.system(size: 12, weight: .semibold))
                                            Spacer()
                                            Text(String(format: "%.0f RPM", fan.currentRPM))
                                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                                .foregroundStyle(.cyan)
                                                .monospacedDigit()
                                            Text(String(format: "(%.0f%%)", fan.speedPercent))
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                        GaugeBar(fraction: fan.speedPercent / 100.0, color: fan.speedPercent > 70 ? .orange : .cyan, height: 8)
                                        HStack {
                                            Text(String(format: "Target: %.0f RPM", fan.targetRPM))
                                            Spacer()
                                            Text(String(format: "Range: %.0f – %.0f RPM", fan.minRPM, fan.maxRPM))
                                        }
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                    .frame(minWidth: 280, maxWidth: 370)

                    SectionCard(
                        title: "AppleSMC Power Rails",
                        subtitle: "\(store.thermals.rails.count) live voltage/current power sensors (Watts)",
                        icon: "powerplug.fill",
                        accent: .orange
                    ) {
                        if store.thermals.rails.isEmpty {
                            Text("Waiting for AppleSMC power rails…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            let maxW = max(1.0, store.thermals.rails.map(\.watts).max() ?? 1.0)
                            VStack(spacing: 6) {
                                ForEach(store.thermals.rails.prefix(16)) { rail in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(rail.key)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(.orange)
                                            Text(rail.label)
                                                .font(.system(size: 11, weight: .medium))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(String(format: "%.2f W", rail.watts))
                                                .font(.system(size: 11, weight: .semibold))
                                                .monospacedDigit()
                                        }
                                        GaugeBar(fraction: rail.watts / maxW, color: .orange, height: 4)
                                    }
                                }
                            }
                        }
                    }
                }

                // Thermal Sensor Matrix
                SectionCard(
                    title: "Thermal Sensor Matrix",
                    subtitle: "\(filteredTemps.count) active AppleSMC temperature diodes across CPU, GPU, NAND, Memory & Board",
                    icon: "cpu.fill",
                    accent: .red
                ) {
                    Picker("Category", selection: $selectedTempCategory) {
                        ForEach(tempCategories, id: \.self) { cat in
                            Text(cat).tag(cat)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 540)
                } content: {
                    if filteredTemps.isEmpty {
                        Text("No thermal sensors in this category.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 175, maximum: 230), spacing: 8)], spacing: 8) {
                            ForEach(filteredTemps.prefix(64)) { sensor in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(sensor.key)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                            Text(sensor.category)
                                                .font(.system(size: 9))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                        Text(sensor.label)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(String(format: "%.1f°", sensor.celsius))
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .foregroundStyle(tempColor(sensor.celsius))
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(tempColor(sensor.celsius).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(tempColor(sensor.celsius).opacity(0.2), lineWidth: 1)
                                )
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var effectiveGPUTemp: Double {
        store.thermals.gpuMaxTempC > 0 ? store.thermals.gpuMaxTempC : store.gpu.tempCelsius
    }

    private var fanSummaryValue: String {
        if store.thermals.fans.isEmpty { return "Passive" }
        let avg = store.thermals.fans.map(\.currentRPM).reduce(0, +) / Double(store.thermals.fans.count)
        return String(format: "%.0f RPM", avg)
    }

    private var fanSummarySubtitle: String {
        if store.thermals.fans.isEmpty { return "Zero-fan / passive thermal design" }
        return store.thermals.fans.map { String(format: "F%d: %.0f", $0.index, $0.currentRPM) }.joined(separator: " • ")
    }

    private var filteredTemps: [TempSensorMetric] {
        let base = selectedTempCategory == "All"
            ? store.thermals.temps
            : store.thermals.temps.filter { $0.category == selectedTempCategory }
        return base.sorted { $0.celsius > $1.celsius }
    }

    private func tempColor(_ c: Double) -> Color {
        if c >= 80 { return .red }
        if c >= 65 { return .orange }
        if c >= 48 { return .yellow }
        return .green
    }
}
