import SwiftUI
import Charts

struct MetricCard: View {
    let title: String
    let value: String
    var subtitle: String = ""
    var icon: String
    var accent: Color = .accentColor
    var badge: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let badge = badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.15))
                        .foregroundStyle(accent)
                        .clipShape(Capsule())
                }
            }
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct SectionCard<Content: View, HeaderAccessory: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var accent: Color = .accentColor
    @ViewBuilder let headerAccessory: () -> HeaderAccessory
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        accent: Color = .accentColor,
        @ViewBuilder headerAccessory: @escaping () -> HeaderAccessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.accent = accent
        self.headerAccessory = headerAccessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                headerAccessory()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct GaugeBar: View {
    let fraction: Double
    var color: Color = .blue
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(color)
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: height)
    }
}

struct KeyValueRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(valueColor)
        }
    }
}

struct DualSeriesPoint: Identifiable {
    let id: Int
    let timestamp: Date
    let series: String
    let yStart: Double
    let yEnd: Double
}

struct DualRateChart: View {
    let history: [HistoryPoint]
    let labelA: String
    let colorA: Color
    let valueA: (HistoryPoint) -> Double
    let labelB: String
    let colorB: Color
    let valueB: (HistoryPoint) -> Double
    var unit: String = ""
    var fixedMax: Double? = nil
    var stacked: Bool = false
    var sampleInterval: Double = 1.0
    var maxPoints: Int = 120
    var height: CGFloat = 150
    var anomalyDates: [Date] = []

    @State private var hoveredPoint: HistoryPoint?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var xDomain: ClosedRange<Date> {
        let end = history.last?.timestamp ?? Date()
        let span = max(sampleInterval * Double(max(10, maxPoints)), 1.0)
        return end.addingTimeInterval(-span)...end
    }

    private var visibleHistory: [HistoryPoint] {
        let start = xDomain.lowerBound
        return history.filter { $0.timestamp >= start }
    }

    private var visibleAnomalies: [Date] {
        let start = xDomain.lowerBound
        let end = xDomain.upperBound
        return anomalyDates.filter { $0 >= start && $0 <= end }
    }

    private var points: [DualSeriesPoint] {
        let vis = visibleHistory
        var res: [DualSeriesPoint] = []
        res.reserveCapacity(vis.count * 2)
        for (idx, h) in vis.enumerated() {
            let a = max(0, valueA(h))
            let b = max(0, valueB(h))
            if stacked {
                // Series B sits on the bottom (0..b), Series A stacks cleanly on top (b..b+a)
                let topB = fixedMax != nil ? min(fixedMax!, b) : b
                let topA = fixedMax != nil ? min(fixedMax!, b + a) : (b + a)
                res.append(DualSeriesPoint(id: idx * 2, timestamp: h.timestamp, series: labelB, yStart: 0, yEnd: topB))
                res.append(DualSeriesPoint(id: idx * 2 + 1, timestamp: h.timestamp, series: labelA, yStart: topB, yEnd: topA))
            } else {
                res.append(DualSeriesPoint(id: idx * 2, timestamp: h.timestamp, series: labelA, yStart: 0, yEnd: a))
                res.append(DualSeriesPoint(id: idx * 2 + 1, timestamp: h.timestamp, series: labelB, yStart: 0, yEnd: b))
            }
        }
        return res
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Chart {
                ForEach(points) { pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        yStart: .value(unit, pt.yStart),
                        yEnd: .value(unit, pt.yEnd)
                    )
                    .foregroundStyle(by: .value("Series", pt.series))
                    .opacity(stacked ? 0.45 : 0.18)
                    .interpolationMethod(.linear)

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value(unit, pt.yEnd)
                    )
                    .foregroundStyle(by: .value("Series", pt.series))
                    .lineStyle(StrokeStyle(lineWidth: stacked ? 1.5 : 2))
                    .interpolationMethod(.linear)
                }

                ForEach(visibleAnomalies, id: \.self) { ts in
                    RuleMark(x: .value("Anomaly", ts))
                        .foregroundStyle(Color.red.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                if let hp = hoveredPoint {
                    RuleMark(x: .value("Hover", hp.timestamp))
                        .foregroundStyle(Color.primary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale([
                labelA: colorA,
                labelB: colorB,
            ])
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartPlotStyle { plot in
                plot.clipped()
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let d = val.as(Double.self) {
                            Text(String(format: d >= 10 ? "%.0f" : "%.1f", d) + (unit.isEmpty ? "" : " \(unit)"))
                                .font(.system(size: 10))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartLegend(position: .top, alignment: .trailing)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard let plotFrame = proxy.plotFrame else { return }
                                let xPos = loc.x - geo[plotFrame].origin.x
                                if let date: Date = proxy.value(atX: xPos) {
                                    hoveredPoint = nearestPoint(to: date)
                                }
                            case .ended:
                                hoveredPoint = nil
                            }
                        }
                }
            }
            .frame(height: height)
            .animation(nil, value: history.count)

            if let hp = hoveredPoint {
                let va = valueA(hp)
                let vb = valueB(hp)
                HStack(spacing: 8) {
                    Text(Self.timeFormatter.string(from: hp.timestamp))
                        .foregroundStyle(.secondary)
                    Text("\(labelA): \(formatVal(va))")
                        .foregroundStyle(colorA)
                    Text("\(labelB): \(formatVal(vb))")
                        .foregroundStyle(colorB)
                }
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .padding(.leading, 46)
                .padding(.top, 2)
                .allowsHitTesting(false)
            }
        }
    }

    private func formatVal(_ v: Double) -> String {
        let s = v >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v)
        return unit.isEmpty ? s : "\(s) \(unit)"
    }

    private func nearestPoint(to date: Date) -> HistoryPoint? {
        let vis = visibleHistory
        return vis.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) })
    }

    private var yDomain: ClosedRange<Double> {
        if let fixed = fixedMax {
            return 0...fixed
        }
        let maxVal = visibleHistory.reduce(0.1) { acc, h in
            let v = stacked ? (max(0, valueA(h)) + max(0, valueB(h))) : max(valueA(h), valueB(h))
            return max(acc, v)
        }
        return 0...(maxVal * 1.15)
    }
}

struct SingleRateChart: View {
    let history: [HistoryPoint]
    let label: String
    let color: Color
    let value: (HistoryPoint) -> Double
    var unit: String = ""
    var fixedMax: Double? = nil
    var sampleInterval: Double = 1.0
    var maxPoints: Int = 120
    var height: CGFloat = 140
    var anomalyDates: [Date] = []

    @State private var hoveredPoint: HistoryPoint?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var xDomain: ClosedRange<Date> {
        let end = history.last?.timestamp ?? Date()
        let span = max(sampleInterval * Double(max(10, maxPoints)), 1.0)
        return end.addingTimeInterval(-span)...end
    }

    private var visibleHistory: [HistoryPoint] {
        let start = xDomain.lowerBound
        return history.filter { $0.timestamp >= start }
    }

    private var visibleAnomalies: [Date] {
        let start = xDomain.lowerBound
        let end = xDomain.upperBound
        return anomalyDates.filter { $0 >= start && $0 <= end }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Chart {
                ForEach(visibleHistory) { pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value(label, value(pt))
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [color.opacity(0.32), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.linear)

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value(label, value(pt))
                    )
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.linear)
                }

                ForEach(visibleAnomalies, id: \.self) { ts in
                    RuleMark(x: .value("Anomaly", ts))
                        .foregroundStyle(Color.red.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                if let hp = hoveredPoint {
                    RuleMark(x: .value("Hover", hp.timestamp))
                        .foregroundStyle(Color.primary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartPlotStyle { plot in
                plot.clipped()
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let d = val.as(Double.self) {
                            Text(String(format: d >= 10 ? "%.0f" : "%.2f", d) + (unit.isEmpty ? "" : " \(unit)"))
                                .font(.system(size: 10))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard let plotFrame = proxy.plotFrame else { return }
                                let xPos = loc.x - geo[plotFrame].origin.x
                                if let date: Date = proxy.value(atX: xPos) {
                                    hoveredPoint = visibleHistory.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) })
                                }
                            case .ended:
                                hoveredPoint = nil
                            }
                        }
                }
            }
            .frame(height: height)
            .animation(nil, value: history.count)

            if let hp = hoveredPoint {
                let v = value(hp)
                let vs = v >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v)
                HStack(spacing: 8) {
                    Text(Self.timeFormatter.string(from: hp.timestamp))
                        .foregroundStyle(.secondary)
                    Text("\(label): \(unit.isEmpty ? vs : "\(vs) \(unit)")")
                        .foregroundStyle(color)
                }
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .padding(.leading, 46)
                .padding(.top, 2)
                .allowsHitTesting(false)
            }
        }
    }

    private var yDomain: ClosedRange<Double> {
        if let fixed = fixedMax { return 0...fixed }
        let maxVal = visibleHistory.reduce(0.1) { max($0, value($1)) }
        return 0...(maxVal * 1.15)
    }
}

struct PMUStatusBanner: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(store.pmu.isActive ? Color.green : Color.orange)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(store.pmu.isActive ? "Hardware PMU Counters Active" : "Hardware PMU Counters Standby")
                        .font(.system(size: 12, weight: .semibold))
                    if !store.hardware.kpepDBName.isEmpty {
                        Text("\(store.hardware.kpepDBName) • \(store.hardware.kpepEventCount) PMU events")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(store.pmu.isActive
                     ? "\(store.pmu.statusMessage) — Live L1I/L1D/L2 caches, TLB, branch predictor, stalls & DRAM loads"
                     : "\(store.pmu.statusMessage). Click Enable for full per-core kpc cache & pipeline counters.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if store.pmu.isActive {
                if !store.pmu.isRootDirect {
                    Button("Disable PMU") {
                        store.disablePMU()
                    }
                    .controlSize(.small)
                }
            } else {
                Button {
                    store.enablePMU()
                } label: {
                    if store.isEnablingPMU {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Authorizing…")
                        }
                    } else {
                        Label("Enable Hardware PMU", systemImage: "lock.shield")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isEnablingPMU)
            }
        }
        .padding(12)
        .background(
            (store.pmu.isActive ? Color.green : Color.orange).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((store.pmu.isActive ? Color.green : Color.orange).opacity(0.25), lineWidth: 1)
        )
    }
}
