import SwiftUI
import Charts

struct HardwareCountersView: View {
    @ObservedObject var store: TelemetryStore

    private var cacheGroupEnabled: Bool {
        store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .cache)
    }

    private var sourcesGroupEnabled: Bool {
        store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .sources)
    }

    private var memSysEnabled: Bool {
        store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .cache || store.pmuMode == .sources)
    }

    private var pipelineGroupEnabled: Bool {
        store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .pipeline)
    }

    private var smeGroupEnabled: Bool {
        store.pmu.isActive && (store.pmuMode == .allMux || store.pmuMode == .sme)
    }

    private var isSingleProfileMode: Bool {
        store.pmu.isActive && store.pmuMode != .allMux
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PMUStatusBanner(store: store)

                // PMU Counter Group Mode Picker + Active Scope Summary
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("PMU Counter Profile:")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Picker("PMU Mode", selection: $store.pmuMode) {
                            ForEach(PMUMode.allCases) { m in
                                Text(m.title).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 660)

                        Spacer()

                        Text(store.pmuMode.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if isSingleProfileMode {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                                .font(.system(size: 12))
                            Text("Dedicated profile active (\(store.pmuMode.title)): only the 8 configurable counters in this profile are sampled; dimmed sections below have their counters paused. Switch to All (Multiplexed) to sample all groups.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Enable All (Mux)") {
                                store.pmuMode = .allMux
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 1)
                        )
                    }
                }

                // Always-available Non-Root Silicon Hardware Strip + Live PMU KPIs
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: store.pmu.isActive ? "System IPC (kpc)" : "User-Space IPC",
                        value: String(format: "%.2f", store.pmu.isActive ? store.pmu.ipc : store.cpu.userProcessesIPC),
                        subtitle: String(format: "%.2f GIPS • %.2f GHz eff.", store.pmu.isActive ? store.pmu.gips : store.cpu.userProcessesGIPS, store.pmu.effectiveAvgGHz),
                        icon: "speedometer",
                        accent: .cyan,
                        badge: store.pmu.isActive ? "FIXED" : "RUSAGE"
                    )

                    MetricCard(
                        title: "L1D Cache Hit Rate",
                        value: cacheGroupEnabled && store.pmu.hasCacheGroup ? Formatters.percent(store.pmu.l1dHitRatePercent, decimals: 2) : "—",
                        subtitle: cacheGroupEnabled && store.pmu.hasCacheGroup
                            ? "\(String(format: "%.2f", store.pmu.l1dMissMPKI)) MPKI • Miss BW \(Formatters.rateBytes(store.pmu.l1dMissBandwidthBytesPerSec))"
                            : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                        icon: "square.3.layers.3d.top.filled",
                        accent: cacheGroupEnabled ? .blue : .gray,
                        badge: kpiBadge(enabled: cacheGroupEnabled)
                    )
                    .opacity(cacheGroupEnabled || !store.pmu.isActive ? 1.0 : 0.55)

                    MetricCard(
                        title: "L1I Cache Hit Rate",
                        value: cacheGroupEnabled && store.pmu.hasCacheGroup ? Formatters.percent(store.pmu.l1iHitRatePercent, decimals: 2) : "—",
                        subtitle: cacheGroupEnabled && store.pmu.hasCacheGroup
                            ? "\(String(format: "%.2f", store.pmu.l1iMissMPKI)) MPKI • \(Formatters.countRate(store.pmu.l1iMissesPerSec)) misses"
                            : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                        icon: "text.alignleft",
                        accent: cacheGroupEnabled ? .indigo : .gray,
                        badge: kpiBadge(enabled: cacheGroupEnabled)
                    )
                    .opacity(cacheGroupEnabled || !store.pmu.isActive ? 1.0 : 0.55)

                    MetricCard(
                        title: "L2 Cache Hit Rate",
                        value: cacheGroupEnabled && store.pmu.hasCacheGroup && store.pmu.l2AccessesPerSec > 0 ? Formatters.percent(store.pmu.l2HitRatePercent, decimals: 2) : "—",
                        subtitle: cacheGroupEnabled && store.pmu.hasCacheGroup
                            ? "\(String(format: "%.2f", store.pmu.l2MissMPKI)) MPKI • WB \(Formatters.rateBytes(store.pmu.l1dWritebackBandwidthBytesPerSec))"
                            : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                        icon: "square.3.layers.3d.middle.filled",
                        accent: cacheGroupEnabled ? .purple : .gray,
                        badge: kpiBadge(enabled: cacheGroupEnabled)
                    )
                    .opacity(cacheGroupEnabled || !store.pmu.isActive ? 1.0 : 0.55)

                    MetricCard(
                        title: "Branch Prediction",
                        value: pipelineGroupEnabled && store.pmu.hasPipelineGroup && store.pmu.branchesPerSec > 0 ? Formatters.percent(store.pmu.branchAccuracyPercent, decimals: 2) : "—",
                        subtitle: pipelineGroupEnabled && store.pmu.hasPipelineGroup
                            ? "\(String(format: "%.2f", store.pmu.branchMispredMPKI)) MPKI • \(Formatters.countRate(store.pmu.branchMispredictsPerSec)) mispred"
                            : disabledHint(enabled: pipelineGroupEnabled, requiredMode: .pipeline),
                        icon: "arrow.triangle.branch",
                        accent: pipelineGroupEnabled ? .green : .gray,
                        badge: kpiBadge(enabled: pipelineGroupEnabled)
                    )
                    .opacity(pipelineGroupEnabled || !store.pmu.isActive ? 1.0 : 0.55)

                    MetricCard(
                        title: "MemSys / DRAM Loads",
                        value: memSysEnabled ? Formatters.rateBytes(store.pmu.memsysLoadBandwidthBytesPerSec) : "—",
                        subtitle: memSysEnabled
                            ? "\(Formatters.countRate(store.pmu.ldSrcMemsysDramPerSec)) loads × \(store.hardware.cacheLineBytes)B"
                            : disabledHint(enabled: memSysEnabled, requiredMode: .cache),
                        icon: "memorychip",
                        accent: memSysEnabled ? .orange : .gray,
                        badge: kpiBadge(enabled: memSysEnabled)
                    )
                    .opacity(memSysEnabled || !store.pmu.isActive ? 1.0 : 0.55)
                }

                // Visual Cache & Memory Hierarchy Flow Diagram
                SectionCard(
                    title: "CPU Cache & Memory Hierarchy Flow",
                    subtitle: "Hardware topology (\(store.hardware.cacheLineBytes)B cache lines) + real-time miss traffic & derived fill bandwidth",
                    icon: "arrow.right.square",
                    accent: cacheGroupEnabled ? .cyan : .gray
                ) {
                    sectionStatusPill(enabled: cacheGroupEnabled, requiredMode: .cache)
                } content: {
                    HStack(spacing: 10) {
                        hierarchyStage(
                            title: "L1 Instruction",
                            spec: primarySpec(\.l1iCacheBytes),
                            hitRate: cacheGroupEnabled && store.pmu.hasCacheGroup ? store.pmu.l1iHitRatePercent : nil,
                            metric1: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Access: \(Formatters.countRate(store.pmu.l1iAccessesPerSec))" : "Per-core private",
                            metric2: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Miss: \(Formatters.countRate(store.pmu.l1iMissesPerSec))" : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                            color: cacheGroupEnabled ? .indigo : .gray
                        )
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        hierarchyStage(
                            title: "L1 Data Cache",
                            spec: primarySpec(\.l1dCacheBytes),
                            hitRate: cacheGroupEnabled && store.pmu.hasCacheGroup ? store.pmu.l1dHitRatePercent : nil,
                            metric1: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Miss BW: \(Formatters.rateBytes(store.pmu.l1dMissBandwidthBytesPerSec))" : "Per-core private",
                            metric2: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Writeback: \(Formatters.rateBytes(store.pmu.l1dWritebackBandwidthBytesPerSec))" : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                            color: cacheGroupEnabled ? .blue : .gray
                        )
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        hierarchyStage(
                            title: "L2 Cache",
                            spec: primarySpec(\.l2CacheBytes),
                            hitRate: (cacheGroupEnabled && store.pmu.hasCacheGroup && store.pmu.l2AccessesPerSec > 0) ? store.pmu.l2HitRatePercent : nil,
                            metric1: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Access: \(Formatters.countRate(store.pmu.l2AccessesPerSec))" : "Cluster shared / PL2",
                            metric2: cacheGroupEnabled && store.pmu.hasCacheGroup ? "Miss: \(Formatters.countRate(store.pmu.l2MissesPerSec))" : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                            color: cacheGroupEnabled ? .purple : .gray
                        )
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        hierarchyStage(
                            title: "SLC / Unified DRAM",
                            spec: Formatters.bytes(store.hardware.totalMemoryBytes),
                            hitRate: nil,
                            metric1: store.memory.hasIOReportDramBW
                                ? "DRAM: \(Formatters.rateBytes(store.memory.dramTotalBytesPerSec))"
                                : (memSysEnabled ? "CPU Load: \(Formatters.rateBytes(store.pmu.memsysLoadBandwidthBytesPerSec))" : "Unified Memory"),
                            metric2: memSysEnabled ? "Loads: \(Formatters.countRate(store.pmu.ldSrcMemsysDramPerSec))" : "Page \(store.hardware.pageSizeBytes / 1024)KB",
                            color: .orange
                        )
                    }
                    .opacity(cacheGroupEnabled || !store.pmu.isActive ? 1.0 : 0.6)
                }

                // Live Charts: IPC & Cache Hit Rates
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(
                        title: "Instructions Per Cycle (IPC)",
                        subtitle: store.pmu.isActive ? "System-wide hardware retired IPC (fixed counters — always active)" : "User-space process retired IPC (proc_pid_rusage)",
                        icon: "speedometer",
                        accent: .cyan
                    ) {
                        if store.pmu.isActive {
                            statusTag("LIVE (FIXED)", color: .green)
                        }
                    } content: {
                        SingleRateChart(
                            history: store.history,
                            label: "IPC",
                            color: .cyan,
                            value: { $0.ipc },
                            unit: "IPC",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 150
                        )
                    }

                    SectionCard(
                        title: "L1D vs L1I Cache Hit Rate",
                        subtitle: cacheGroupEnabled ? "Percentage of cache accesses satisfied at L1" : disabledHint(enabled: cacheGroupEnabled, requiredMode: .cache),
                        icon: "square.3.layers.3d",
                        accent: cacheGroupEnabled ? .blue : .gray
                    ) {
                        sectionStatusPill(enabled: cacheGroupEnabled, requiredMode: .cache)
                    } content: {
                        if !cacheGroupEnabled && store.pmu.isActive {
                            disabledPlaceholder(
                                title: "Cache counters paused in \(store.pmuMode.title) mode",
                                targetMode: .cache,
                                height: 150
                            )
                        } else {
                            DualRateChart(
                                history: store.history,
                                labelA: "L1D Hit %",
                                colorA: .blue,
                                valueA: { $0.l1dHitRate },
                                labelB: "L1I Hit %",
                                colorB: .indigo,
                                valueB: { $0.l1iHitRate },
                                unit: "%",
                                fixedMax: 100,
                                sampleInterval: store.sampleInterval,
                                maxPoints: store.maxHistory,
                                height: 150
                            )
                        }
                    }
                }

                // Load Data Sources + Pipeline/TLB Breakdown
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(
                        title: "Load Data Source Breakdown",
                        subtitle: "Where retired load data was supplied from (Apple Silicon PMU)",
                        icon: "point.3.connected.trianglepath.dotted",
                        accent: sourcesGroupEnabled ? .purple : .gray
                    ) {
                        sectionStatusPill(enabled: sourcesGroupEnabled, requiredMode: .sources)
                    } content: {
                        if !sourcesGroupEnabled && store.pmu.isActive {
                            disabledPlaceholder(
                                title: "Load Data Source counters disabled in \(store.pmuMode.title) mode",
                                targetMode: .sources,
                                height: 220
                            )
                        } else {
                            let sources = loadSourceItems
                            let maxVal = max(1.0, sources.map(\.rate).max() ?? 1.0)
                            VStack(spacing: 9) {
                                ForEach(sources, id: \.name) { item in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(item.name)
                                                .font(.system(size: 12, weight: .medium))
                                            Spacer()
                                            Text(store.pmu.hasSourcesGroup ? Formatters.countRate(item.rate) : "—")
                                                .font(.system(size: 11, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(item.color)
                                        }
                                        GaugeBar(fraction: store.pmu.hasSourcesGroup ? (item.rate / maxVal) : 0, color: item.color)
                                    }
                                }
                                Divider()
                                KeyValueRow(
                                    label: "Atomic / Lock Contention Fails",
                                    value: store.pmu.hasSourcesGroup ? Formatters.countRate(store.pmu.atomicContentionFailsPerSec) : "—",
                                    valueColor: store.pmu.atomicContentionFailsPerSec > 1000 ? .orange : .primary
                                )
                            }
                        }
                    }

                    SectionCard(
                        title: "Pipeline Stalls, TLB & Instruction Mix",
                        subtitle: "Microarchitectural bottleneck & execution telemetry",
                        icon: "slider.horizontal.3",
                        accent: pipelineGroupEnabled ? .green : .gray
                    ) {
                        sectionStatusPill(enabled: pipelineGroupEnabled, requiredMode: .pipeline)
                    } content: {
                        if !pipelineGroupEnabled && store.pmu.isActive {
                            disabledPlaceholder(
                                title: "Pipeline, Branch & TLB counters disabled in \(store.pmuMode.title) mode",
                                targetMode: .pipeline,
                                height: 220
                            )
                        } else {
                            VStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    KeyValueRow(label: "Frontend Stall Cycles", value: store.pmu.hasPipelineGroup ? Formatters.percent(store.pmu.frontendStallPercent) : "—")
                                    GaugeBar(fraction: store.pmu.hasPipelineGroup ? store.pmu.frontendStallPercent / 100.0 : 0, color: .yellow)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    KeyValueRow(label: "Backend Stall Cycles", value: store.pmu.hasPipelineGroup ? Formatters.percent(store.pmu.backendStallPercent) : "—")
                                    GaugeBar(fraction: store.pmu.hasPipelineGroup ? store.pmu.backendStallPercent / 100.0 : 0, color: .red)
                                }
                                Divider()
                                KeyValueRow(label: "L1 Data TLB Misses", value: store.pmu.hasPipelineGroup ? "\(Formatters.countRate(store.pmu.tlbDMissPerSec)) (\(String(format: "%.2f", store.pmu.tlbDMissMPKI)) MPKI)" : "—")
                                KeyValueRow(label: "L1 Inst TLB Misses", value: store.pmu.hasPipelineGroup ? "\(Formatters.countRate(store.pmu.tlbIMissPerSec)) (\(String(format: "%.2f", store.pmu.tlbIMissMPKI)) MPKI)" : "—")
                                KeyValueRow(
                                    label: "L2 Data TLB Misses",
                                    value: sourcesGroupEnabled && store.pmu.hasSourcesGroup
                                        ? Formatters.countRate(store.pmu.l2TlbDMissPerSec)
                                        : (store.pmu.isActive ? "Disabled (Sources group)" : "—"),
                                    valueColor: sourcesGroupEnabled ? .primary : .secondary
                                )
                                Divider()
                                KeyValueRow(label: "Load/Store Uop Share", value: store.pmu.hasPipelineGroup ? Formatters.percent(store.pmu.ldstSharePercent) : "—")
                                KeyValueRow(label: "SIMD / Vector Uop Share", value: store.pmu.hasPipelineGroup ? Formatters.percent(store.pmu.simdSharePercent) : "—")
                            }
                        }
                    }
                }

                // Apple Silicon Matrix Engine (SME2 — Group 3)
                SectionCard(
                    title: "Apple Silicon Matrix Engine (SME2)",
                    subtitle: "Dedicated kpc hardware counters for SME2 ALU, matrix loads/stores, Streaming Mode & core waits",
                    icon: "square.grid.3x3.topleft.filled",
                    accent: smeGroupEnabled ? .pink : .gray
                ) {
                    sectionStatusPill(enabled: smeGroupEnabled, requiredMode: .sme)
                } content: {
                    if !smeGroupEnabled && store.pmu.isActive {
                        disabledPlaceholder(
                            title: "SME2 Matrix Engine counters disabled in \(store.pmuMode.title) mode",
                            targetMode: .sme,
                            height: 155
                        )
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 10) {
                            VStack(spacing: 8) {
                                KeyValueRow(
                                    label: "SME Matrix ALU Ops",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeAluPerSec) : "—",
                                    valueColor: store.pmu.smeAluPerSec > 100 ? .pink : .primary
                                )
                                KeyValueRow(
                                    label: "SME Matrix Loads",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeLdPerSec) : "—"
                                )
                                KeyValueRow(
                                    label: "SME Matrix Stores",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeStPerSec) : "—"
                                )
                                KeyValueRow(
                                    label: "Mapped Int SME Uops",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeIntUopsPerSec) : "—"
                                )
                                KeyValueRow(
                                    label: "SME Instruction Share",
                                    value: store.pmu.hasSmeGroup ? Formatters.percent(store.pmu.smeSharePercent, decimals: 2) : "—"
                                )
                            }

                            VStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    KeyValueRow(
                                        label: "Core Waiting on SME Engine",
                                        value: store.pmu.hasSmeGroup ? Formatters.percent(store.pmu.smeCoreWaitPercent, decimals: 2) : "—"
                                    )
                                    GaugeBar(fraction: store.pmu.hasSmeGroup ? store.pmu.smeCoreWaitPercent / 100.0 : 0, color: .pink)
                                }
                                KeyValueRow(
                                    label: "Streaming Mode (SM) Enables",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeSmEnablesPerSec) : "—"
                                )
                                KeyValueRow(
                                    label: "Loads Blocked by SME LD/ST",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeLdBlockedPerSec) : "—"
                                )
                                KeyValueRow(
                                    label: "SME Cross-Page (XPG) Uops",
                                    value: store.pmu.hasSmeGroup ? Formatters.countRate(store.pmu.smeXpgPerSec) : "—"
                                )
                            }
                        }
                    }
                }

                // Per-Core Hardware PMU Table
                if store.pmu.isActive && !store.pmu.cores.isEmpty {
                    SectionCard(
                        title: "Per-Core Hardware PMU Counters",
                        subtitle: perCoreSubtitle,
                        icon: "tablecells",
                        accent: .cyan
                    ) {
                        statusTag(store.pmuMode == .allMux ? "MUX" : store.pmuMode.title.uppercased(), color: .cyan)
                    } content: {
                        VStack(spacing: 4) {
                            HStack {
                                Text("Core").frame(width: 54, alignment: .leading)
                                Text("Level").frame(width: 90, alignment: .leading)
                                Text("IPC").frame(width: 56, alignment: .trailing)
                                Text("Eff. GHz").frame(width: 72, alignment: .trailing)
                                Text("GIPS").frame(width: 64, alignment: .trailing)
                                Text(cacheGroupEnabled ? "L1D Hit" : "L1D Hit (off)").frame(width: 78, alignment: .trailing)
                                Text(cacheGroupEnabled ? "L1D MPKI" : "L1D MPKI (off)").frame(width: 82, alignment: .trailing)
                                Text(cacheGroupEnabled ? "L2 Hit" : "L2 Hit (off)").frame(width: 74, alignment: .trailing)
                                Text(memSysEnabled ? "MemSys/s" : "MemSys (off)").frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(store.pmu.cores) { c in
                                HStack {
                                    Text("#\(c.id)").fontWeight(.semibold).frame(width: 54, alignment: .leading)
                                    Text(c.perfLevelName).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                                    Text(String(format: "%.2f", c.ipc)).foregroundStyle(.cyan).frame(width: 56, alignment: .trailing)
                                    Text(String(format: "%.2f", c.effectiveGHz)).frame(width: 72, alignment: .trailing)
                                    Text(String(format: "%.2f", c.gips)).frame(width: 64, alignment: .trailing)
                                    Text(cacheGroupEnabled && c.l1dHitRatePercent > 0 ? Formatters.percent(c.l1dHitRatePercent) : "—")
                                        .foregroundStyle(cacheGroupEnabled ? .primary : .tertiary)
                                        .frame(width: 78, alignment: .trailing)
                                    Text(cacheGroupEnabled && c.l1dMissMPKI > 0 ? String(format: "%.1f", c.l1dMissMPKI) : "—")
                                        .foregroundStyle(cacheGroupEnabled ? .primary : .tertiary)
                                        .frame(width: 82, alignment: .trailing)
                                    Text(cacheGroupEnabled && c.l2HitRatePercent > 0 ? Formatters.percent(c.l2HitRatePercent) : "—")
                                        .foregroundStyle(cacheGroupEnabled ? .primary : .tertiary)
                                        .frame(width: 74, alignment: .trailing)
                                    Text(memSysEnabled && c.memsysLoadsPerSec > 0 ? Formatters.countRate(c.memsysLoadsPerSec) : "—")
                                        .foregroundStyle(memSysEnabled ? .primary : .tertiary)
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Helpers

    private var perCoreSubtitle: String {
        if store.pmuMode == .allMux {
            return "Live per-core fixed (IPC/GHz/GIPS) + multiplexed cache & memory counters"
        }
        return "Fixed counters (IPC/GHz/GIPS) always live; columns marked (off) are disabled in \(store.pmuMode.title) mode"
    }

    private func disabledHint(enabled: Bool, requiredMode: PMUMode) -> String {
        if !store.pmu.isActive { return "Enable Hardware PMU" }
        if !enabled { return "Disabled in \(store.pmuMode.title) mode" }
        return "Sampling \(requiredMode.title)…"
    }

    private func kpiBadge(enabled: Bool) -> String? {
        if !store.pmu.isActive { return "OFF" }
        if !enabled { return "PAUSED" }
        return store.pmuMode == .allMux ? "MUX" : "LIVE"
    }

    private func statusTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func sectionStatusPill(enabled: Bool, requiredMode: PMUMode) -> some View {
        if !store.pmu.isActive {
            statusTag("REQUIRES PMU", color: .orange)
        } else if enabled {
            statusTag(store.pmuMode == .allMux ? "LIVE (MUX)" : "LIVE", color: .green)
        } else {
            HStack(spacing: 6) {
                statusTag("DISABLED IN \(store.pmuMode.title.uppercased())", color: .orange)
                Button("Switch Here") {
                    store.pmuMode = requiredMode
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }
        }
    }

    private func disabledPlaceholder(title: String, targetMode: PMUMode, height: CGFloat) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "pause.circle")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Apple Silicon exposes 8 configurable PMC registers per core simultaneously, so only the selected profile's counters are active.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            HStack(spacing: 8) {
                Button("Switch to \(targetMode.title)") {
                    store.pmuMode = targetMode
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button("Use All (Multiplexed)") {
                    store.pmuMode = .allMux
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
    }

    private func primarySpec(_ kp: KeyPath<PerfLevelInfo, UInt64>) -> String {
        if store.hardware.perfLevels.isEmpty { return "—" }
        let unique = store.hardware.perfLevels.map { Formatters.cacheSize($0[keyPath: kp]) }
        if unique.count >= 2 && unique[0] != unique[1] {
            return "\(unique[0]) / \(unique[1])"
        }
        return unique[0]
    }

    private func hierarchyStage(
        title: String,
        spec: String,
        hitRate: Double?,
        metric1: String,
        metric2: String,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text(spec)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color)
            }
            if let hr = hitRate {
                Text(Formatters.percent(hr, decimals: 2) + " hit")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                GaugeBar(fraction: hr / 100.0, color: color, height: 5)
            } else {
                Text(metric1)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
            Text(metric1)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            Text(metric2)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(color.opacity(0.22), lineWidth: 1)
        )
    }

    private var loadSourceItems: [(name: String, rate: Double, color: Color)] {
        [
            ("Store-to-Load Forwarding", store.pmu.ldSrcStoreFwdPerSec, .green),
            ("Private L2 (PL2 Cache)", store.pmu.ldSrcPL2PerSec, .cyan),
            ("Shared L2 Cache", store.pmu.ldSrcSharedL2PerSec, .blue),
            ("Peer Core (Same Cluster)", store.pmu.ldSrcSameClusterPerSec, .indigo),
            ("Cross-Cluster Coherency", store.pmu.ldSrcOtherClusterPerSec, .purple),
            ("Memory Cache / DRAM", store.pmu.ldSrcMemsysDramPerSec, .orange),
        ]
    }
}
