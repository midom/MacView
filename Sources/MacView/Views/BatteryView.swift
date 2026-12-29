import SwiftUI
import Charts

private enum BatteryChartMetric: String, CaseIterable, Identifiable {
    case rate = "Rate (W)"
    case temp = "Temp (°C)"
    case voltage = "Voltage (V)"

    var id: String { rawValue }
}

struct BatteryView: View {
    @ObservedObject var store: TelemetryStore
    @Binding var selectedSection: SidebarSection
    @State private var rightChartMetric: BatteryChartMetric = .rate

    private var batt: BatteryMetrics { store.battery }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !batt.hasBattery {
                    noBatteryView
                } else {
                    kpiGrid
                    chartsRow
                    capacityAndAdapterRow
                    if !batt.cells.isEmpty {
                        cellDiagnosticsSection
                    }
                    lifetimeAndGaugeSection
                }
            }
            .padding(16)
        }
    }

    // MARK: - Desktop / No-Battery State

    private var noBatteryView: some View {
        SectionCard(
            title: "No Internal Battery Detected",
            subtitle: "This Mac is running on external AC power without an internal smart battery pack",
            icon: "powerplug.fill",
            accent: .green
        ) {
            Button("View Thermals & Power") {
                selectedSection = .thermals
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                KeyValueRow(label: "Power Source", value: "AC Power", valueColor: .green)
                if store.power.hasPowerData {
                    KeyValueRow(
                        label: "System Power Draw",
                        value: Formatters.watts(store.power.packageWatts),
                        valueColor: .orange
                    )
                    if store.power.smcDCInWatts > 0 {
                        KeyValueRow(label: "DC-In Total (PDTR)", value: Formatters.watts(store.power.smcDCInWatts))
                    }
                }
                KeyValueRow(label: "Thermal State", value: store.power.thermalState)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Top KPI Row

    private var kpiGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
            MetricCard(
                title: "Charge Level",
                value: "\(batt.chargePercent)%",
                subtitle: capacityShortSubtitle,
                icon: chargeIcon,
                accent: chargeAccent,
                badge: batt.shortBadge
            )

            MetricCard(
                title: "Battery Power",
                value: Formatters.signedWatts(batt.batteryPowerWatts),
                subtitle: electricalSubtitle,
                icon: batt.batteryPowerWatts >= 0.05 ? "bolt.fill" : "minus.circle.fill",
                accent: powerFlowAccent,
                badge: batt.batteryPowerWatts >= 0.05 ? "IN" : (batt.batteryPowerWatts <= -0.05 ? "OUT" : "IDLE")
            )

            MetricCard(
                title: timeRemainingTitle,
                value: timeRemainingValue,
                subtitle: timeRemainingSubtitle,
                icon: "clock.fill",
                accent: batt.isCharging ? .green : .blue
            )

            MetricCard(
                title: "Battery Health",
                value: batt.effectiveHealthPercent > 0 ? String(format: "%.1f%%", batt.effectiveHealthPercent) : "—",
                subtitle: "\(batt.cycleCount) / \(batt.designCycleCount) cycles • \(batt.condition)",
                icon: "heart.fill",
                accent: healthColor,
                badge: batt.condition.uppercased()
            )

            MetricCard(
                title: "Battery Temp",
                value: batt.temperatureC > 0 ? String(format: "%.1f °C", batt.temperatureC) : "—",
                subtitle: tempSubtitle,
                icon: "thermometer.medium",
                accent: tempColor(batt.temperatureC)
            )
        }
    }

    // MARK: - Live Charts Row

    private var chartsRow: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            SectionCard(
                title: batt.hasPowerTelemetry ? "Power Flow History (Watts)" : "Battery Rate History (Watts)",
                subtitle: batt.hasPowerTelemetry
                    ? "Adapter Input (SystemPowerIn) vs System Load (SystemLoad)"
                    : "Live battery charge vs discharge power",
                icon: "bolt.circle.fill",
                accent: .green
            ) {
                if batt.hasPowerTelemetry {
                    DualRateChart(
                        history: store.history,
                        labelA: "Adapter In",
                        colorA: .green,
                        valueA: { $0.batterySystemInWatts },
                        labelB: "System Load",
                        colorB: .orange,
                        valueB: { $0.batterySystemLoadWatts },
                        unit: "W",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 160
                    )
                } else {
                    DualRateChart(
                        history: store.history,
                        labelA: "Charging",
                        colorA: .green,
                        valueA: { $0.batteryChargeWatts },
                        labelB: "Discharging",
                        colorB: .red,
                        valueB: { $0.batteryDischargeWatts },
                        unit: "W",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 160
                    )
                }
            }

            SectionCard(
                title: rightChartTitle,
                subtitle: rightChartSubtitle,
                icon: rightChartIcon,
                accent: rightChartAccent
            ) {
                Picker("Metric", selection: $rightChartMetric) {
                    ForEach(BatteryChartMetric.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 235)
            } content: {
                switch rightChartMetric {
                case .rate:
                    DualRateChart(
                        history: store.history,
                        labelA: "Charging",
                        colorA: .green,
                        valueA: { $0.batteryChargeWatts },
                        labelB: "Discharging",
                        colorB: .red,
                        valueB: { $0.batteryDischargeWatts },
                        unit: "W",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 160
                    )
                case .temp:
                    SingleRateChart(
                        history: store.history,
                        label: "Battery Temp",
                        color: tempColor(batt.temperatureC),
                        value: { $0.batteryTempC },
                        unit: "°C",
                        fixedMax: max(55, (store.history.map(\.batteryTempC).max() ?? 40) + 5),
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 160
                    )
                case .voltage:
                    SingleRateChart(
                        history: store.history,
                        label: "Pack Voltage",
                        color: .blue,
                        value: { $0.batteryVoltageV },
                        unit: "V",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 160
                    )
                }
            }
        }
    }

    // MARK: - Capacity & Adapter Row

    private var capacityAndAdapterRow: some View {
        HStack(alignment: .top, spacing: 12) {
            SectionCard(
                title: "Capacity & Health",
                subtitle: "Gas gauge charge capacity, energy storage (Wh) & cycle wear",
                icon: "battery.100percent",
                accent: chargeAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    // Charge Gauge
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("State of Charge")
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Text(String(format: "%d%% (Raw %.1f%%)", batt.chargePercent, batt.rawChargePercent))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(chargeAccent)
                                .monospacedDigit()
                        }
                        GaugeBar(fraction: Double(batt.chargePercent) / 100.0, color: chargeAccent, height: 8)
                    }

                    // Health Gauge
                    if batt.effectiveHealthPercent > 0 {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Maximum Capacity vs Design")
                                    .font(.system(size: 11, weight: .semibold))
                                Spacer()
                                Text(String(format: "%.1f%%", batt.effectiveHealthPercent))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(healthColor)
                                    .monospacedDigit()
                            }
                            GaugeBar(fraction: min(1.0, batt.effectiveHealthPercent / 100.0), color: healthColor, height: 6)
                        }
                    }

                    Divider()

                    KeyValueRow(
                        label: "Current Charge",
                        value: batt.currentCapacityMah > 0
                            ? String(format: "%d mAh (%.2f Wh)", batt.currentCapacityMah, batt.currentEnergyWh)
                            : "\(batt.chargePercent)%"
                    )
                    if batt.maxCapacityMah > 0 {
                        KeyValueRow(
                            label: "Full Charge Capacity (Raw)",
                            value: String(format: "%d mAh (%.2f Wh • %.1f%%)", batt.maxCapacityMah, batt.maxEnergyWh, batt.healthPercent)
                        )
                    }
                    if batt.nominalCapacityMah > 0 {
                        KeyValueRow(
                            label: "Nominal Capacity (macOS)",
                            value: String(format: "%d mAh (%.1f%%)", batt.nominalCapacityMah, batt.nominalHealthPercent),
                            valueColor: healthColor
                        )
                    }
                    if batt.designCapacityMah > 0 {
                        KeyValueRow(
                            label: "Factory Design Capacity",
                            value: String(format: "%d mAh (%.2f Wh)", batt.designCapacityMah, batt.designEnergyWh)
                        )
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Cycle Count")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(batt.cycleCount) / \(batt.designCycleCount) (\(String(format: "%.1f%%", batt.cycleLifePercent)))")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                        }
                        GaugeBar(
                            fraction: batt.cycleLifePercent / 100.0,
                            color: batt.cycleLifePercent > 80 ? .orange : .blue,
                            height: 5
                        )
                    }

                    if batt.hasDailySoc {
                        KeyValueRow(label: "24h State of Charge Range", value: "\(batt.dailyMinSoc)% – \(batt.dailyMaxSoc)%")
                    }
                    KeyValueRow(label: "Battery Condition", value: batt.condition, valueColor: healthColor)
                }
            }

            SectionCard(
                title: "Power Adapter & Charger",
                subtitle: "USB-C PD / MagSafe negotiation, live DC input & charging controller",
                icon: "powerplug.fill",
                accent: batt.externalConnected ? .green : .secondary
            ) {
                Text(batt.externalConnected ? "CONNECTED" : "UNPLUGGED")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((batt.externalConnected ? Color.green : Color.secondary).opacity(0.15), in: Capsule())
                    .foregroundStyle(batt.externalConnected ? .green : .secondary)
            } content: {
                VStack(alignment: .leading, spacing: 9) {
                    KeyValueRow(label: "Power State", value: batt.stateLabel, valueColor: batt.isCharging ? .green : .primary)

                    if batt.externalConnected {
                        KeyValueRow(
                            label: "Adapter Type",
                            value: batt.adapterDescription.isEmpty ? "AC Power Adapter" : batt.adapterDescription
                        )
                        if batt.adapterWatts > 0 {
                            let spec = batt.adapterVoltageV > 0 && batt.adapterCurrentMa > 0
                                ? String(format: "%d W (%.1f V @ %.2f A)", batt.adapterWatts, batt.adapterVoltageV, Double(batt.adapterCurrentMa) / 1000.0)
                                : "\(batt.adapterWatts) W"
                            KeyValueRow(label: "Adapter Rating", value: spec, valueColor: .green)
                        }
                    } else {
                        KeyValueRow(label: "Adapter", value: "Disconnected — Running on Battery", valueColor: .secondary)
                    }

                    if batt.hasPowerTelemetry {
                        Divider()
                        KeyValueRow(
                            label: "DC Input Power (Live)",
                            value: batt.systemVoltageInV > 0
                                ? String(format: "%.2f W (%.2f V @ %.2f A)", batt.systemPowerInWatts, batt.systemVoltageInV, batt.systemCurrentInMa / 1000.0)
                                : String(format: "%.2f W", batt.systemPowerInWatts),
                            valueColor: batt.systemPowerInWatts > 0.1 ? .green : .secondary
                        )
                        KeyValueRow(
                            label: "System Load",
                            value: String(format: "%.2f W", batt.systemLoadWatts),
                            valueColor: .orange
                        )
                        KeyValueRow(
                            label: "Net Battery Flow",
                            value: Formatters.signedWatts(batt.batteryPowerWatts),
                            valueColor: powerFlowAccent
                        )
                        if batt.adapterEfficiencyLossWatts > 0.01 {
                            KeyValueRow(
                                label: "Adapter / VR Conversion Loss",
                                value: String(format: "%.2f W", batt.adapterEfficiencyLossWatts),
                                valueColor: .secondary
                            )
                        }
                    }

                    Divider()

                    if batt.chargerVoltageV > 0 || batt.chargerCurrentMa > 0 {
                        KeyValueRow(
                            label: "Charger Target",
                            value: String(format: "%.2f V • %@", batt.chargerVoltageV, Formatters.milliamps(batt.chargerCurrentMa, signed: false))
                        )
                    }
                    if batt.pmuConfiguredMa > 0 {
                        KeyValueRow(
                            label: "PMU Current Limit",
                            value: batt.pmuConfigurationMa > 0
                                ? "\(batt.pmuConfiguredMa) / \(batt.pmuConfigurationMa) mA"
                                : "\(batt.pmuConfiguredMa) mA"
                        )
                    }
                    KeyValueRow(
                        label: "Optimized Charging",
                        value: batt.optimizedChargingEngaged ? "Engaged (Holding Charge)" : "Inactive",
                        valueColor: batt.optimizedChargingEngaged ? .blue : .secondary
                    )
                    if batt.notChargingReason != 0 || batt.slowChargingReason != 0 || batt.chargerInhibitReason != 0 {
                        KeyValueRow(
                            label: "Charger Flags",
                            value: chargerReasonSummary,
                            valueColor: .orange
                        )
                    }
                    if batt.timeThermallyLimitedSec > 0 {
                        KeyValueRow(
                            label: "Thermally Limited Charging",
                            value: "\(batt.timeThermallyLimitedSec)s",
                            valueColor: .orange
                        )
                    }
                }
            }
        }
    }

    // MARK: - Per-Cell / Per-Bank Hardware Diagnostics

    private var cellDiagnosticsSection: some View {
        SectionCard(
            title: "Per-Cell / Bank Telemetry",
            subtitle: "\(batt.cells.count)-series pack voltage balance, learned Qmax & internal impedance (AppleSmartBatteryBank)",
            icon: "rectangle.split.3x1.fill",
            accent: cellBalanceColor
        ) {
            if batt.cells.count >= 2 {
                Text(String(format: "Δ %.0f mV • %@", batt.cellVoltageDeltaMv, cellBalanceLabel))
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(cellBalanceColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(cellBalanceColor)
            }
        } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                ForEach(batt.cells) { cell in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Bank \(cell.bankIndex)")
                                .font(.system(size: 12, weight: .bold))
                            Spacer()
                            Text(String(format: "%.3f V", cell.voltageV))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(.blue)
                                .monospacedDigit()
                        }

                        // Cell voltage visual gauge across 3.0 V – 4.45 V Li-ion window
                        let normV = max(0, min(1, (cell.voltageV - 3.0) / 1.45))
                        GaugeBar(fraction: normV, color: .blue, height: 6)

                        VStack(spacing: 4) {
                            if cell.qmaxMah > 0 {
                                KeyValueRow(label: "Qmax (Chem)", value: "\(cell.qmaxMah) mAh")
                            }
                            if cell.weightedRaMOhm > 0 {
                                KeyValueRow(label: "Internal Resistance", value: "\(cell.weightedRaMOhm) mΩ")
                            }
                            if cell.presentDODPercent > 0 {
                                KeyValueRow(label: "Depth of Discharge", value: "\(cell.presentDODPercent)%")
                            }
                            if cell.hasCellCurrent {
                                KeyValueRow(label: "Cell Current", value: Formatters.milliamps(cell.cellCurrentMa))
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - Lifetime & Gas Gauge Hardware Diagnostics

    private var lifetimeAndGaugeSection: some View {
        SectionCard(
            title: "Lifetime Statistics & Gas Gauge Hardware",
            subtitle: "Cumulative pack telemetry & Texas Instruments / Apple gas gauge identity",
            icon: "cpu.fill",
            accent: .indigo
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 10)], spacing: 8) {
                if !batt.deviceName.isEmpty {
                    diagTile("Gas Gauge IC", batt.deviceName, color: .indigo)
                }
                if !batt.serial.isEmpty {
                    diagTile("Pack Serial", batt.serial, color: .primary)
                }
                if batt.totalOperatingMinutes > 0 {
                    diagTile("Operating Time", String(format: "%.1f hrs", batt.operatingHours), color: .blue)
                }
                if batt.lifetimeMinVoltageV > 0 && batt.lifetimeMaxVoltageV > 0 {
                    diagTile(
                        "Lifetime Pack Voltage",
                        String(format: "%.2f – %.2f V", batt.lifetimeMinVoltageV, batt.lifetimeMaxVoltageV),
                        color: .cyan
                    )
                }
                if batt.lifetimeMaxChargeMa > 0 {
                    diagTile("Peak Charge Current", Formatters.milliamps(batt.lifetimeMaxChargeMa), color: .green)
                }
                if batt.lifetimeMaxDischargeMa != 0 {
                    diagTile("Peak Discharge Current", Formatters.milliamps(batt.lifetimeMaxDischargeMa), color: .orange)
                }
                if batt.lifetimeMaxTempC > 0 {
                    diagTile(
                        "Lifetime Temp Range",
                        String(format: "%.0f° – %.0f° C (avg %.1f°)", batt.lifetimeMinTempC, batt.lifetimeMaxTempC, batt.lifetimeAvgTempC),
                        color: tempColor(batt.lifetimeMaxTempC)
                    )
                }
                if batt.chemID > 0 {
                    diagTile("Chemistry ID", String(format: "0x%04X", batt.chemID), color: .secondary)
                }
                if batt.gaugeFWVersion > 0 {
                    diagTile("Gauge Firmware", String(format: "0x%04X", batt.gaugeFWVersion), color: .secondary)
                }
                if batt.dataFlashWriteCount > 0 {
                    diagTile("Data Flash Writes", "\(batt.dataFlashWriteCount)", color: .secondary)
                }
                if batt.nominalPackVoltageV > 0 {
                    diagTile("Nominal Pack Voltage", String(format: "%.2f V", batt.nominalPackVoltageV), color: .secondary)
                }
                diagTile(
                    "Permanent Failure",
                    batt.permanentFailureStatus == 0 ? "None (0x0)" : String(format: "0x%X", batt.permanentFailureStatus),
                    color: batt.permanentFailureStatus == 0 ? .green : .red
                )
            }
        }
    }

    private func diagTile(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Computed Helpers

    private var capacityShortSubtitle: String {
        if batt.maxCapacityMah > 0 {
            return String(format: "%d / %d mAh • %.1f Wh", batt.currentCapacityMah, batt.maxCapacityMah, batt.currentEnergyWh)
        }
        return batt.stateLabel
    }

    private var electricalSubtitle: String {
        if batt.voltageV > 0 {
            return String(format: "%.2f V • %@", batt.voltageV, Formatters.milliamps(batt.amperageMa))
        }
        return "Live pack telemetry"
    }

    private var timeRemainingTitle: String {
        if batt.isCharging { return "Time to Full" }
        if batt.externalConnected { return "Power Status" }
        return "Time to Empty"
    }

    private var timeRemainingValue: String {
        if batt.fullyCharged && batt.externalConnected { return "Full" }
        if batt.isCharging {
            let mins = batt.avgTimeToFullMinutes >= 0 ? batt.avgTimeToFullMinutes : batt.timeRemainingMinutes
            return Formatters.durationMinutes(mins)
        }
        if batt.externalConnected {
            return batt.optimizedChargingEngaged ? "On Hold" : "AC Power"
        }
        let mins = batt.avgTimeToEmptyMinutes >= 0 ? batt.avgTimeToEmptyMinutes : batt.timeRemainingMinutes
        return Formatters.durationMinutes(mins)
    }

    private var timeRemainingSubtitle: String {
        if batt.fullyCharged && batt.externalConnected { return "100% charged on AC" }
        if batt.isCharging {
            return batt.adapterWatts > 0 ? "Charging via \(batt.adapterWatts)W adapter" : "Charging on AC"
        }
        if batt.externalConnected {
            return batt.optimizedChargingEngaged ? "Optimized Battery Charging" : "Running directly from AC"
        }
        return "Estimated runtime at current load"
    }

    private var tempSubtitle: String {
        if batt.lifetimeMaxTempC > 0 {
            return String(format: "Range %.0f° – %.0f° C • Avg %.1f° C", batt.lifetimeMinTempC, batt.lifetimeMaxTempC, batt.lifetimeAvgTempC)
        }
        return "Smart battery pack sensor"
    }

    private var chargeIcon: String {
        if batt.isCharging { return "battery.100percent.bolt" }
        switch batt.chargePercent {
        case 88...100: return "battery.100percent"
        case 63..<88:  return "battery.75percent"
        case 38..<63:  return "battery.50percent"
        case 13..<38:  return "battery.25percent"
        default:       return "battery.0percent"
        }
    }

    private var chargeAccent: Color {
        if batt.isCharging { return .green }
        if batt.chargePercent <= 15 { return .red }
        if batt.chargePercent <= 30 { return .orange }
        return .green
    }

    private var powerFlowAccent: Color {
        if batt.batteryPowerWatts >= 0.05 { return .green }
        if batt.batteryPowerWatts <= -0.05 { return .orange }
        return .secondary
    }

    private var healthColor: Color {
        if batt.permanentFailureStatus != 0 { return .red }
        let h = batt.effectiveHealthPercent
        if h <= 0 { return .secondary }
        if h < 80 { return .red }
        if h < 88 { return .orange }
        return .green
    }

    private var cellBalanceColor: Color {
        if batt.cellVoltageDeltaMv >= 50 { return .red }
        if batt.cellVoltageDeltaMv >= 20 { return .orange }
        return .green
    }

    private var cellBalanceLabel: String {
        if batt.cellVoltageDeltaMv >= 50 { return "Imbalanced" }
        if batt.cellVoltageDeltaMv >= 20 { return "Fair" }
        return "Balanced"
    }

    private var chargerReasonSummary: String {
        var parts: [String] = []
        if batt.notChargingReason != 0 { parts.append(String(format: "NotChg 0x%X", batt.notChargingReason)) }
        if batt.slowChargingReason != 0 { parts.append(String(format: "SlowChg 0x%X", batt.slowChargingReason)) }
        if batt.chargerInhibitReason != 0 { parts.append(String(format: "Inhibit 0x%X", batt.chargerInhibitReason)) }
        return parts.joined(separator: " • ")
    }

    private var rightChartTitle: String {
        switch rightChartMetric {
        case .rate:    return "Battery Charge / Discharge (W)"
        case .temp:    return "Battery Temperature (°C)"
        case .voltage: return "Battery Pack Voltage (V)"
        }
    }

    private var rightChartSubtitle: String {
        switch rightChartMetric {
        case .rate:    return "Net power entering or leaving battery cells"
        case .temp:    return "Live pack thermal sensor history"
        case .voltage: return "Pack voltage across \(max(1, batt.cells.count))S cell stack"
        }
    }

    private var rightChartIcon: String {
        switch rightChartMetric {
        case .rate:    return "waveform.path.ecg"
        case .temp:    return "thermometer.medium"
        case .voltage: return "bolt.batteryblock.fill"
        }
    }

    private var rightChartAccent: Color {
        switch rightChartMetric {
        case .rate:    return .green
        case .temp:    return tempColor(batt.temperatureC)
        case .voltage: return .blue
        }
    }

    private func tempColor(_ c: Double) -> Color {
        if c >= 42 { return .red }
        if c >= 36 { return .orange }
        if c >= 32 { return .yellow }
        return .green
    }
}
