import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var store: TelemetryStore
    @Binding var selectedSection: SidebarSection
    @ObservedObject private var hud = MiniHUDController.shared
    @State private var exportAlertMessage: String?
    @State private var showAnomaliesPopover = false
    @State private var keyMonitor: Any?

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(store.visibleSections, selection: $selectedSection) { section in
                    Label {
                        HStack(spacing: 6) {
                            Text(section.rawValue)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            sidebarBadge(for: section)
                        }
                    } icon: {
                        Image(systemName: iconName(for: section))
                            .foregroundStyle(iconColor(for: section))
                    }
                    .help(section.rawValue)
                    .tag(section)
                }
                .listStyle(.sidebar)

                Divider()

                // Live Sidebar Telemetry Footer
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle()
                            .fill(store.pmu.isActive ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(store.pmu.isActive ? "Hardware PMU Live" : "Standard Telemetry")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.power.hasPowerData {
                            Text(Formatters.watts(store.power.packageWatts))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        }
                    }
                    Text(store.hardware.cpuBrand)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Text("\(store.hardware.physicalCPUCount) cores • \(Formatters.bytes(store.hardware.totalMemoryBytes)) RAM")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.ultraThinMaterial)
            }
            .navigationSplitViewColumnWidth(min: 225, ideal: 245, max: 280)
        } detail: {
            Group {
                switch selectedSection {
                case .overview:
                    OverviewView(store: store, selectedSection: $selectedSection)
                case .cpu:
                    CPUView(store: store)
                case .hardware:
                    HardwareCountersView(store: store)
                case .gpuAne:
                    GPUAndANEView(store: store)
                case .memory:
                    MemoryView(store: store)
                case .thermals:
                    ThermalsPowerView(store: store)
                case .battery:
                    BatteryView(store: store, selectedSection: $selectedSection)
                case .mediaBuses:
                    MediaBusesAudioView(store: store)
                case .disk:
                    DiskView(store: store)
                case .network:
                    NetworkView(store: store)
                case .kernel:
                    KernelIRQsView(store: store)
                case .processes:
                    ProcessesView(store: store)
                }
            }
            .navigationTitle("MacView — \(selectedSection.rawValue)")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Picker("Interval", selection: $store.sampleInterval) {
                        Text("0.1s").tag(0.1)
                        Text("0.5s").tag(0.5)
                        Text("1s").tag(1.0)
                        Text("2s").tag(2.0)
                        Text("5s").tag(5.0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 215)
                    .help("Telemetry sampling interval")

                    Button {
                        store.isPaused.toggle()
                    } label: {
                        Label(store.isPaused ? "Resume" : "Pause", systemImage: store.isPaused ? "play.fill" : "pause.fill")
                    }
                    .help(store.isPaused ? "Resume live updates" : "Pause live updates")

                    Button {
                        store.toggleRecording()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: store.isRecording ? "stop.circle.fill" : "record.circle")
                                .foregroundColor(store.isRecording ? .red : .primary)
                            if store.isRecording {
                                Text("\(store.recordedPoints.count)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.red)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .help(store.isRecording ? "Stop session recording (\(store.recordedPoints.count) samples captured)" : "Record telemetry time-series for CSV / JSON / Perfetto export")

                    Button {
                        showAnomaliesPopover.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: store.anomalies.isEmpty ? "bell" : "exclamationmark.triangle.fill")
                                .foregroundColor(store.anomalies.isEmpty ? .secondary : .orange)
                            if !store.anomalies.isEmpty {
                                Text("\(store.anomalies.count)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.orange)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .help("Thermal throttling, GPU, memory, audio & network anomaly log")
                    .popover(isPresented: $showAnomaliesPopover) {
                        anomaliesPopoverView
                    }

                    Button {
                        hud.toggle(store: store)
                    } label: {
                        Label("Mini HUD", systemImage: hud.isVisible ? "pip.fill" : "pip")
                    }
                    .tint(hud.isVisible ? .accentColor : nil)
                    .help("Toggle always-on-top floating Mini HUD")

                    Button {
                        if store.pmu.isActive {
                            if !store.pmu.isRootDirect { store.disablePMU() }
                        } else {
                            store.enablePMU()
                        }
                    } label: {
                        Label(
                            store.pmu.isActive ? "PMU On" : "Enable PMU",
                            systemImage: store.pmu.isActive ? "checkmark.shield.fill" : "lock.shield"
                        )
                    }
                    .tint(store.pmu.isActive ? .green : .orange)
                    .disabled(store.isEnablingPMU || store.pmu.isRootDirect)
                    .help("Enable or disable elevated hardware PMU cache & pipeline counters")

                    Menu {
                        Button("Export Current Snapshot (JSON)…") { exportSnapshot() }
                        Divider()
                        let nPts = store.recordedPoints.isEmpty ? store.history.count : store.recordedPoints.count
                        let srcLabel = store.recordedPoints.isEmpty ? "History" : "Recording"
                        Button("Export \(srcLabel) as CSV (\(nPts) pts)…") { exportTimeSeriesCSV() }
                        Button("Export \(srcLabel) as JSON (\(nPts) pts)…") { exportTimeSeriesJSON() }
                        Button("Export Perfetto Trace (ui.perfetto.dev)…") { exportPerfettoTrace() }
                        if !store.recordedPoints.isEmpty {
                            Divider()
                            Button("Clear Recorded Buffer", role: .destructive) { store.clearRecording() }
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .help("Export snapshot or recorded time-series (CSV / JSON / Perfetto)")
                }
            }
        }
        .alert("Snapshot Export", isPresented: Binding(
            get: { exportAlertMessage != nil },
            set: { if !$0 { exportAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportAlertMessage ?? "")
        }
        .onAppear {
            installKeyMonitor()
        }
        .onChange(of: store.battery.hasBattery) { _, hasBattery in
            if !hasBattery && selectedSection == .battery {
                selectedSection = .overview
            }
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])

            // Tab / Shift+Tab (and Ctrl+Tab / Ctrl+Shift+Tab) cycle forward/backward through tabs
            if event.keyCode == 48 {
                if mods.isEmpty || mods == .control {
                    stepTab(by: 1)
                    return nil
                } else if mods == .shift || mods == [.control, .shift] {
                    stepTab(by: -1)
                    return nil
                }
            }

            guard mods.isEmpty else { return event }
            guard let chars = event.charactersIgnoringModifiers,
                  chars.count == 1,
                  let ch = chars.first,
                  let target = SidebarSection.forShortcutKey(ch, in: store.visibleSections) else {
                return event
            }
            selectedSection = target
            return nil
        }
    }

    private func stepTab(by delta: Int) {
        let all = store.visibleSections
        guard let idx = all.firstIndex(of: selectedSection), !all.isEmpty else { return }
        let next = (idx + delta + all.count) % all.count
        selectedSection = all[next]
    }

    @ViewBuilder
    private func sidebarBadge(for section: SidebarSection) -> some View {
        switch section {
        case .overview:
            EmptyView()
        case .cpu:
            Text(String(format: "%.0f%%", store.cpu.totalPercent))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .hardware:
            Text(store.pmu.isActive ? String(format: "%.2f", store.pmu.ipc) : (store.cpu.userProcessesIPC > 0 ? String(format: "%.2f", store.cpu.userProcessesIPC) : "PMU"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(store.pmu.isActive ? .cyan : .secondary)
                .monospacedDigit()
        case .gpuAne:
            Text(String(format: "%.0f%%", store.gpu.deviceUtilizationPercent))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(store.gpu.deviceUtilizationPercent > 20 ? .yellow : .secondary)
                .monospacedDigit()
        case .memory:
            Text(String(format: "%.0f%%", store.memory.usedPercent))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .thermals:
            Text(store.thermals.cpuMaxTempC > 0 ? String(format: "%.0f°", store.thermals.cpuMaxTempC) : "—")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(store.thermals.cpuMaxTempC >= 75 ? .red : .secondary)
                .monospacedDigit()
        case .battery:
            if store.battery.hasBattery {
                Text("\(store.battery.chargePercent)%")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(batteryAccentColor)
                    .monospacedDigit()
            } else {
                Text("AC")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        case .mediaBuses:
            Text(Formatters.rateBytes(store.mediaBuses.totalMediaBytesPerSec + store.mediaBuses.totalDisplayBytesPerSec))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .disk:
            Text(Formatters.rateBytes(store.disk.readBytesPerSec + store.disk.writeBytesPerSec))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .network:
            Text(Formatters.rateBytes(store.network.rxBytesPerSec + store.network.txBytesPerSec))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .kernel:
            Text(Formatters.countRate(store.kernel.totalIRQPerSec))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .processes:
            Text("\(store.processes.count)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func iconName(for section: SidebarSection) -> String {
        guard section == .battery else { return section.icon }
        if !store.battery.hasBattery { return "powerplug.fill" }
        if store.battery.isCharging { return "battery.100percent.bolt" }
        switch store.battery.chargePercent {
        case 88...100: return "battery.100percent"
        case 63..<88:  return "battery.75percent"
        case 38..<63:  return "battery.50percent"
        case 13..<38:  return "battery.25percent"
        default:       return "battery.0percent"
        }
    }

    private var batteryAccentColor: Color {
        if !store.battery.hasBattery { return .secondary }
        if store.battery.isCharging { return .green }
        if store.battery.chargePercent <= 15 { return .red }
        if store.battery.chargePercent <= 30 { return .orange }
        return .green
    }

    private func iconColor(for section: SidebarSection) -> Color {
        switch section {
        case .overview:   return .accentColor
        case .cpu:        return .blue
        case .hardware:   return .cyan
        case .gpuAne:     return .yellow
        case .memory:     return .purple
        case .thermals:   return .red
        case .battery:    return batteryAccentColor
        case .mediaBuses: return .pink
        case .disk:       return .green
        case .network:    return .orange
        case .kernel:     return .teal
        case .processes:  return .indigo
        }
    }

    private var anomaliesPopoverView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("System Anomalies & Throttle Log", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.orange)
                Spacer()
                if !store.anomalies.isEmpty {
                    Button("Clear") { store.clearAnomalies() }
                        .controlSize(.mini)
                }
            }
            Divider()
            if store.anomalies.isEmpty {
                Text("No throttling, memory pressure, audio XRuns, or retransmit spikes detected.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.anomalies.prefix(25)) { ev in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(ev.category.uppercased())
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background((ev.severity == "Critical" ? Color.red : Color.orange).opacity(0.16), in: Capsule())
                                        .foregroundStyle(ev.severity == "Critical" ? .red : .orange)
                                    Text(ev.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ev.timestamp, style: .time)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                }
                                Text(ev.detail)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(7)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(12)
        .frame(width: 360)
    }

    private func exportSnapshot() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "macview-snapshot.json"
        if panel.runModal() == .OK, let url = panel.url {
            let snap = store.buildExportSnapshot()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            do {
                let data = try encoder.encode(snap)
                try data.write(to: url)
                exportAlertMessage = "Saved snapshot to \(url.path)"
            } catch {
                exportAlertMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func exportTimeSeriesCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "macview-recording.csv"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.buildRecordingCSV().write(to: url, atomically: true, encoding: .utf8)
                exportAlertMessage = "Saved time-series CSV to \(url.path)"
            } catch {
                exportAlertMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func exportTimeSeriesJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "macview-recording.json"
        if panel.runModal() == .OK, let url = panel.url {
            let pts = store.recordedPoints.isEmpty ? store.history : store.recordedPoints
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            do {
                let data = try encoder.encode(pts)
                try data.write(to: url)
                exportAlertMessage = "Saved \(pts.count) time-series points to \(url.path)"
            } catch {
                exportAlertMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func exportPerfettoTrace() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "macview-perfetto-trace.json"
        if panel.runModal() == .OK, let url = panel.url {
            guard let data = store.buildPerfettoTraceJSON() else {
                exportAlertMessage = "No telemetry samples available yet."
                return
            }
            do {
                try data.write(to: url)
                exportAlertMessage = "Saved Perfetto trace to \(url.path). Open ui.perfetto.dev and drop this file to inspect."
            } catch {
                exportAlertMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
