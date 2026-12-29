import SwiftUI
import Charts

struct MediaBusesAudioView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // KPI Strip
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Media Engines BW",
                        value: Formatters.rateBytes(store.mediaBuses.totalMediaBytesPerSec),
                        subtitle: "AVD / AVE / ProRes / MSR / JPEG",
                        icon: "film.stack",
                        accent: .pink,
                        badge: store.mediaBuses.hasMediaStats ? "PMP0" : nil
                    )

                    MetricCard(
                        title: "Display Scanout BW",
                        value: Formatters.rateBytes(store.mediaBuses.totalDisplayBytesPerSec),
                        subtitle: "Int \(Formatters.rateBytes(store.mediaBuses.displayInternalBytesPerSec)) • Ext \(Formatters.rateBytes(store.mediaBuses.displayExternalBytesPerSec))",
                        icon: "display.2",
                        accent: .indigo
                    )

                    MetricCard(
                        title: "Thunderbolt / USB4",
                        value: Formatters.rateBytes(store.mediaBuses.totalThunderboltBytesPerSec),
                        subtitle: "ATC0–ATC3 fabric traffic",
                        icon: "bolt.horizontal.fill",
                        accent: .cyan,
                        badge: store.mediaBuses.hasBusStats ? "SOC-NI" : nil
                    )

                    MetricCard(
                        title: "PCIe & NVMe Fabric",
                        value: Formatters.rateBytes(store.mediaBuses.pcieBytesPerSec + store.mediaBuses.nvmeFabricBytesPerSec),
                        subtitle: store.mediaBuses.pciePortsWatts > 0
                            ? "ANS \(Formatters.rateBytes(store.mediaBuses.nvmeFabricBytesPerSec)) • Ports \(Formatters.watts(store.mediaBuses.pciePortsWatts))"
                            : "ANS \(Formatters.rateBytes(store.mediaBuses.nvmeFabricBytesPerSec)) • PCIe \(Formatters.rateBytes(store.mediaBuses.pcieBytesPerSec))",
                        icon: "point.3.connected.trianglepath.dotted",
                        accent: .green
                    )

                    MetricCard(
                        title: "Real-Time Audio",
                        value: store.mediaBuses.effectiveAudioSampleRateHz > 0
                            ? String(format: "%.1f kHz", store.mediaBuses.effectiveAudioSampleRateHz / 1000.0)
                            : (store.mediaBuses.hasAudioStats ? "Idle" : "—"),
                        subtitle: audioKPISubtitle,
                        icon: store.mediaBuses.isAudioPlaying ? "speaker.wave.3.fill" : "waveform",
                        accent: store.mediaBuses.audioXRunsDelta > 0 ? .red : (store.mediaBuses.isAudioPlaying ? .green : .teal),
                        badge: store.mediaBuses.isAudioPlaying ? "PLAYING" : (store.mediaBuses.hasAudioStats ? "IDLE" : nil)
                    )
                }

                // Live Chart: Media Codecs vs Display Scanout
                SectionCard(
                    title: "Media Engines & Display Scanout Bandwidth (GB/s)",
                    subtitle: "Live Apple Silicon PMP0 fabric/DRAM traffic for video codecs and display controllers",
                    icon: "waveform.path.ecg",
                    accent: .pink
                ) {
                    DualRateChart(
                        history: store.history,
                        labelA: "Media Codecs",
                        colorA: .pink,
                        valueA: { $0.mediaTotalGBs },
                        labelB: "Display Scanout",
                        colorB: .indigo,
                        valueB: { $0.displayTotalGBs },
                        unit: "GB/s",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 165
                    )
                }

                // Media Engines + Display Pipelines
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(
                        title: "Dedicated Media & Video Engines",
                        subtitle: "Hardware ProRes, HEVC/H.264/AV1 decode (AVD), encode (AVE), scalers & JPEG",
                        icon: "video.fill",
                        accent: .pink
                    ) {
                        let engines: [(String, String, Double, Color)] = [
                            ("ProRes Engine", "Hardware ProRes codec", store.mediaBuses.proResBytesPerSec, .pink),
                            ("AVD (Video Decode)", "HEVC / H.264 / AV1 HW decoder", store.mediaBuses.avdDecodeBytesPerSec, .purple),
                            ("AVE (Video Encode)", "HEVC / H.264 HW encoder", store.mediaBuses.aveEncodeBytesPerSec, .blue),
                            ("MSR (Media Scalers)", "Hardware color/resizing & rotation", store.mediaBuses.msrScalerBytesPerSec, .cyan),
                            ("SCODEC", "Secondary hardware video codec", store.mediaBuses.scodecBytesPerSec, .indigo),
                            ("JPEG Engine", "Hardware still image decode/encode", store.mediaBuses.jpegBytesPerSec, .teal),
                        ]
                        let maxVal = max(1_000_000.0, engines.map(\.2).max() ?? 1_000_000.0)
                        VStack(spacing: 10) {
                            ForEach(engines, id: \.0) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.0).font(.system(size: 12, weight: .semibold))
                                            Text(item.1).font(.system(size: 10)).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(Formatters.rateBytes(item.2))
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(item.2 > 1024 ? item.3 : .secondary)
                                            .monospacedDigit()
                                    }
                                    GaugeBar(fraction: item.2 / maxVal, color: item.3, height: 6)
                                }
                            }
                        }
                    }

                    SectionCard(
                        title: "Display Scanout & ProMotion / VRR Pipelines",
                        subtitle: "Live hardware refresh rate (DCP FPS), per-pipe BWR scanout bandwidth & HDR headroom",
                        icon: "display",
                        accent: .indigo
                    ) {
                        let tot = max(1_000_000.0, store.mediaBuses.totalDisplayBytesPerSec)
                        VStack(alignment: .leading, spacing: 10) {
                            if !store.mediaBuses.displays.isEmpty {
                                ForEach(store.mediaBuses.displays) { d in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(d.name)
                                                .font(.system(size: 12, weight: .bold))
                                            if d.isMain {
                                                Text("MAIN")
                                                    .font(.system(size: 8, weight: .bold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color.indigo.opacity(0.16), in: Capsule())
                                                    .foregroundStyle(.indigo)
                                            }
                                            Spacer()
                                            Text("\(d.pixelWidth)×\(d.pixelHeight) @ \(String(format: "%.0f Hz", d.maxRefreshHz))")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(.indigo)
                                                .monospacedDigit()
                                        }
                                        HStack(spacing: 12) {
                                            Text(String(format: "Scale %.0fx", d.backingScale))
                                            Text(String(format: "HDR Headroom %.2fx (Max %.1fx)", d.hdrHeadroom, d.maxPotentialHDR))
                                        }
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    }
                                    .padding(8)
                                    .background(Color.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                }
                            }

                            if !store.mediaBuses.displayPipes.isEmpty {
                                ForEach(store.mediaBuses.displayPipes) { pipe in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(pipe.name)
                                                .font(.system(size: 11, weight: .semibold))
                                            Spacer()
                                            if pipe.liveFPS > 0.5 {
                                                Text(String(format: "%.1f FPS", pipe.liveFPS))
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundStyle(.green)
                                                    .monospacedDigit()
                                            }
                                            Text(Formatters.rateBytes(pipe.scanoutBytesPerSec))
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(.blue)
                                                .monospacedDigit()
                                            if pipe.aplAvg > 0 {
                                                Text(String(format: "APL %.0f", pipe.aplAvg))
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                            }
                                        }
                                        GaugeBar(fraction: pipe.scanoutBytesPerSec / tot, color: .indigo, height: 5)
                                    }
                                }
                            } else {
                                KeyValueRow(
                                    label: "Internal Display (DISPINT)",
                                    value: Formatters.rateBytes(store.mediaBuses.displayInternalBytesPerSec)
                                )
                                KeyValueRow(
                                    label: "External Displays (DISPEXT0–3)",
                                    value: Formatters.rateBytes(store.mediaBuses.displayExternalBytesPerSec)
                                )
                            }

                            Divider()
                            KeyValueRow(
                                label: "Total Display Scanout Bandwidth",
                                value: Formatters.rateBytes(store.mediaBuses.totalDisplayBytesPerSec),
                                valueColor: .primary
                            )
                        }
                    }
                }

                // External Buses + Real-Time Audio
                HStack(alignment: .top, spacing: 12) {
                    SectionCard(
                        title: "External Buses & Storage Fabric",
                        subtitle: "Thunderbolt / USB4 controllers (ATC0–3), PCIe root complexes & NVMe fabric (ANS)",
                        icon: "cable.connector.horizontal",
                        accent: .cyan
                    ) {
                        let buses: [(String, Double, Color)] = [
                            ("Thunderbolt / USB4 Port 0 (ATC0)", store.mediaBuses.tbATC0BytesPerSec, .cyan),
                            ("Thunderbolt / USB4 Port 1 (ATC1)", store.mediaBuses.tbATC1BytesPerSec, .cyan),
                            ("Thunderbolt / USB4 Port 2 (ATC2)", store.mediaBuses.tbATC2BytesPerSec, .cyan),
                            ("Thunderbolt / USB4 Port 3 (ATC3)", store.mediaBuses.tbATC3BytesPerSec, .cyan),
                            ("PCIe Fabric (SOC-NI)", store.mediaBuses.pcieBytesPerSec, .blue),
                            ("NVMe Storage Fabric (ANS)", store.mediaBuses.nvmeFabricBytesPerSec, .green),
                        ]
                        let maxBus = max(1_000_000.0, buses.map(\.1).max() ?? 1_000_000.0)
                        VStack(spacing: 9) {
                            ForEach(buses, id: \.0) { b in
                                VStack(alignment: .leading, spacing: 3) {
                                    KeyValueRow(
                                        label: b.0,
                                        value: Formatters.rateBytes(b.1),
                                        valueColor: b.1 > 1024 ? b.2 : .secondary
                                    )
                                    GaugeBar(fraction: b.1 / maxBus, color: b.2, height: 5)
                                }
                            }
                            if store.mediaBuses.pciePortsWatts > 0 {
                                Divider()
                                KeyValueRow(
                                    label: "PCIe / Thunderbolt Port Power (Energy Model)",
                                    value: Formatters.watts(store.mediaBuses.pciePortsWatts),
                                    valueColor: .orange
                                )
                            }
                        }
                    }

                    SectionCard(
                        title: "Real-Time Audio (CoreAudio & IOAudio2)",
                        subtitle: "Active output/input hardware, PCM format, buffer latency, streaming apps & XRuns",
                        icon: "waveform.and.mic",
                        accent: store.mediaBuses.isAudioPlaying ? .green : .teal
                    ) {
                        Text(store.mediaBuses.isAudioPlaying ? "ACTIVE STREAM" : "IDLE")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((store.mediaBuses.isAudioPlaying ? Color.green : Color.secondary).opacity(0.16), in: Capsule())
                            .foregroundStyle(store.mediaBuses.isAudioPlaying ? .green : .secondary)
                    } content: {
                        VStack(alignment: .leading, spacing: 10) {
                            if let dev = store.mediaBuses.primaryAudioDevice {
                                KeyValueRow(
                                    label: "Active / Default Device",
                                    value: "\(dev.name) (\(dev.transport))",
                                    valueColor: dev.isRunning ? .green : .primary
                                )
                                KeyValueRow(
                                    label: "Sample Rate (Nominal / Actual)",
                                    value: String(format: "%.1f kHz / %.0f Hz", dev.nominalSampleRateHz / 1000.0, dev.actualSampleRateHz)
                                )
                                if dev.channels > 0 && dev.bitsPerChannel > 0 {
                                    KeyValueRow(
                                        label: "Hardware PCM Format",
                                        value: String(format: "%d ch • %d-bit (%.2f Mbps)", dev.channels, dev.bitsPerChannel, dev.pcmBitrateBps / 1e6)
                                    )
                                }
                                KeyValueRow(
                                    label: "Buffer / Pipeline Latency",
                                    value: String(format: "%d frames • %.2f ms total", dev.bufferFrames, dev.totalLatencyMs)
                                )
                                KeyValueRow(
                                    label: "Device / Safety Offset",
                                    value: "\(dev.latencyFrames) / \(dev.safetyOffsetFrames) frames"
                                )
                            } else {
                                KeyValueRow(
                                    label: "Hardware Sample Rate",
                                    value: store.mediaBuses.audioSampleRateHz > 0
                                        ? String(format: "%.1f kHz", store.mediaBuses.audioSampleRateHz / 1000.0)
                                        : "—"
                                )
                            }

                            KeyValueRow(
                                label: "Built-in IOAudio2 XRuns",
                                value: "\(store.mediaBuses.audioXRunsDelta)",
                                valueColor: store.mediaBuses.audioXRunsDelta > 0 ? .red : .green
                            )
                            if store.mediaBuses.audioOutputDMAMargin > 0 || store.mediaBuses.audioInputDMAMargin > 0 {
                                KeyValueRow(
                                    label: "IOAudio2 DMA Margin (Out / In)",
                                    value: String(format: "%.0f / %.0f", store.mediaBuses.audioOutputDMAMargin, store.mediaBuses.audioInputDMAMargin)
                                )
                            }

                            if !store.mediaBuses.activeAudioProcesses.isEmpty {
                                Divider()
                                Text("Active Streaming Apps")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                                ForEach(store.mediaBuses.activeAudioProcesses) { proc in
                                    HStack(spacing: 6) {
                                        Circle().fill(Color.green).frame(width: 6, height: 6)
                                        Text(proc.name)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("PID \(proc.pid)")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                        Spacer()
                                        if proc.isRunningOutput {
                                            Text("OUT")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.green.opacity(0.16), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                        if proc.isRunningInput {
                                            Text("IN")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.orange.opacity(0.16), in: Capsule())
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(minWidth: 300, maxWidth: 420)
                }

                // Connected CoreAudio Devices Table
                if !store.mediaBuses.audioDevices.isEmpty {
                    SectionCard(
                        title: "Connected Audio Hardware Devices",
                        subtitle: "All CoreAudio output & input endpoints (Built-in, USB DAC, DisplayPort, Bluetooth, AirPlay)",
                        icon: "hifispeaker.2.fill",
                        accent: .teal
                    ) {
                        VStack(spacing: 4) {
                            HStack {
                                Text("Device").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Transport").frame(width: 82, alignment: .leading)
                                Text("Status").frame(width: 72, alignment: .center)
                                Text("Sample Rate").frame(width: 82, alignment: .trailing)
                                Text("Format").frame(width: 88, alignment: .trailing)
                                Text("Buffer").frame(width: 76, alignment: .trailing)
                                Text("Latency").frame(width: 74, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(store.mediaBuses.audioDevices) { dev in
                                HStack {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(dev.isRunning ? Color.green : Color.gray.opacity(0.35))
                                            .frame(width: 7, height: 7)
                                        Text(dev.name)
                                            .fontWeight(dev.isRunning || dev.isDefaultOutput ? .semibold : .regular)
                                            .lineLimit(1)
                                        if dev.isDefaultOutput {
                                            Text("DEFAULT")
                                                .font(.system(size: 8, weight: .bold))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.15), in: Capsule())
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(dev.transport)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 82, alignment: .leading)

                                    Text(dev.isRunning ? "PLAYING" : "Idle")
                                        .font(.system(size: 10, weight: dev.isRunning ? .bold : .regular))
                                        .foregroundStyle(dev.isRunning ? .green : .secondary)
                                        .frame(width: 72, alignment: .center)

                                    Text(dev.nominalSampleRateHz > 0 ? String(format: "%.1f kHz", dev.nominalSampleRateHz / 1000.0) : "—")
                                        .frame(width: 82, alignment: .trailing)

                                    Text(dev.channels > 0 ? "\(dev.channels)ch \(dev.bitsPerChannel)b" : "—")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 88, alignment: .trailing)

                                    Text(dev.bufferFrames > 0 ? "\(dev.bufferFrames) fr" : "—")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 76, alignment: .trailing)

                                    Text(dev.totalLatencyMs > 0 ? String(format: "%.1f ms", dev.totalLatencyMs) : "—")
                                        .foregroundStyle(dev.isRunning ? .teal : .secondary)
                                        .frame(width: 74, alignment: .trailing)
                                }
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }

                // Connected USB & PCIe Hardware Topology
                if !store.mediaBuses.usbDevices.isEmpty || !store.mediaBuses.pcieDevices.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        if !store.mediaBuses.usbDevices.isEmpty {
                            SectionCard(
                                title: "Connected USB / USB4 Devices",
                                subtitle: "\(store.mediaBuses.usbDevices.count) live IOKit IOUSBHostDevice endpoints & negotiated link speeds",
                                icon: "cable.connector",
                                accent: .cyan
                            ) {
                                VStack(spacing: 4) {
                                    HStack {
                                        Text("Device").frame(maxWidth: .infinity, alignment: .leading)
                                        Text("Vendor").frame(width: 110, alignment: .leading)
                                        Text("Negotiated Link").frame(width: 125, alignment: .trailing)
                                    }
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    Divider()
                                    ForEach(store.mediaBuses.usbDevices.prefix(16)) { u in
                                        HStack {
                                            Text(u.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                            Text(u.vendor.isEmpty ? "—" : u.vendor).foregroundStyle(.secondary).lineLimit(1).frame(width: 110, alignment: .leading)
                                            Text(u.speedLabel)
                                                .foregroundStyle(u.speedMbps >= 5000 ? .cyan : .secondary)
                                                .frame(width: 125, alignment: .trailing)
                                        }
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }

                        if !store.mediaBuses.pcieDevices.isEmpty {
                            SectionCard(
                                title: "PCIe & Thunderbolt Fabric Devices",
                                subtitle: "\(store.mediaBuses.pcieDevices.count) active IOPCIDevice endpoints",
                                icon: "cpu",
                                accent: .blue
                            ) {
                                VStack(spacing: 4) {
                                    HStack {
                                        Text("Controller / Device").frame(maxWidth: .infinity, alignment: .leading)
                                        Text("Vendor:Device").frame(width: 96, alignment: .trailing)
                                        Text("Link").frame(width: 72, alignment: .trailing)
                                    }
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    Divider()
                                    ForEach(store.mediaBuses.pcieDevices.prefix(16)) { p in
                                        HStack {
                                            Text(p.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                            Text(String(format: "%04x:%04x", p.vendorID, p.deviceID))
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 96, alignment: .trailing)
                                            Text(p.linkGen > 0 ? "Gen\(p.linkGen)\(p.linkWidth > 0 ? " x\(p.linkWidth)" : "")" : "SoC")
                                                .foregroundStyle(p.linkGen > 0 ? .blue : .secondary)
                                                .frame(width: 72, alignment: .trailing)
                                        }
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var audioKPISubtitle: String {
        if let dev = store.mediaBuses.primaryAudioDevice {
            if let app = store.mediaBuses.activeAudioProcesses.first {
                return "\(app.name) → \(dev.name) (\(dev.transport))"
            }
            return "\(dev.name) (\(dev.transport)) • \(String(format: "%.1f ms", dev.totalLatencyMs))"
        }
        return store.mediaBuses.hasAudioStats ? "IOAudio2 DMA telemetry" : "No audio devices"
    }
}
