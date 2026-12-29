import SwiftUI
import Charts

struct NetworkView: View {
    @ObservedObject var store: TelemetryStore
    @State private var showAllInterfaces = false
    @State private var socketFilter = "All"
    @State private var socketSearch = ""

    private let socketFilters = ["All", "TCP", "UDP", "LISTEN", "ESTABLISHED"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // KPI Cards
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Download (RX)",
                        value: Formatters.rateBytes(store.network.rxBytesPerSec),
                        subtitle: "\(Formatters.countRate(store.network.rxPacketsPerSec)) pkt • Total \(Formatters.bytes(store.network.totalRxBytes))",
                        icon: "arrow.down.circle.fill",
                        accent: .orange
                    )
                    MetricCard(
                        title: "Upload (TX)",
                        value: Formatters.rateBytes(store.network.txBytesPerSec),
                        subtitle: "\(Formatters.countRate(store.network.txPacketsPerSec)) pkt • Total \(Formatters.bytes(store.network.totalTxBytes))",
                        icon: "arrow.up.circle.fill",
                        accent: .yellow
                    )
                    MetricCard(
                        title: "TCP Retransmits",
                        value: Formatters.percent(store.network.protocols.tcpRetransmitPercent, decimals: 2),
                        subtitle: "\(Formatters.countRate(store.network.protocols.tcpRetransmitPacketsPerSec)) • Total \(store.network.protocols.totalTcpRetransmits)",
                        icon: "arrow.triangle.2.circlepath",
                        accent: store.network.protocols.tcpRetransmitPercent > 2.0 ? .red : .green
                    )
                    MetricCard(
                        title: "Active Interfaces",
                        value: "\(store.network.interfaces.filter { $0.isUp && !$0.isLoopback }.count)",
                        subtitle: "TCP \(Formatters.countRate(store.network.protocols.tcpRxPacketsPerSec + store.network.protocols.tcpTxPacketsPerSec))",
                        icon: "network",
                        accent: .blue
                    )
                }

                // Live Throughput Chart
                SectionCard(title: "Network Throughput (MB/s)", subtitle: "Aggregate RX vs TX across active non-loopback interfaces", icon: "waveform.path.ecg", accent: .orange) {
                    DualRateChart(
                        history: store.history,
                        labelA: "RX (Down)",
                        colorA: .orange,
                        valueA: { $0.netRxMBs },
                        labelB: "TX (Up)",
                        colorB: .yellow,
                        valueB: { $0.netTxMBs },
                        unit: "MB/s",
                        sampleInterval: store.sampleInterval,
                        maxPoints: store.maxHistory,
                        height: 165
                    )
                }

                // Wi-Fi PHY Radio Telemetry (CoreWLAN)
                if !store.network.wifi.interfaceName.isEmpty {
                    SectionCard(
                        title: "Wi-Fi PHY Radio (\(store.network.wifi.interfaceName))",
                        subtitle: store.network.wifi.connected
                            ? "Live CoreWLAN radio link quality, signal-to-noise ratio & PHY rate"
                            : "Wi-Fi interface present (disconnected)",
                        icon: "wifi",
                        accent: store.network.wifi.connected ? .cyan : .gray
                    ) {
                        if store.network.wifi.connected {
                            VStack(alignment: .leading, spacing: 10) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 8) {
                                    wifiTile("Network / SSID", store.network.wifi.ssid.isEmpty ? "(Hidden / Redacted)" : store.network.wifi.ssid, color: .primary)
                                    wifiTile("PHY Link Rate", String(format: "%.0f Mbps", store.network.wifi.txRateMbps), color: .cyan)
                                    wifiTile("RSSI / Noise", "\(store.network.wifi.rssiDBm) / \(store.network.wifi.noiseDBm) dBm", color: store.network.wifi.rssiDBm > -65 ? .green : .orange)
                                    wifiTile("SNR", "\(store.network.wifi.snrDB) dB", color: store.network.wifi.snrDB >= 25 ? .green : .orange)
                                    wifiTile("Channel / Band", "Ch \(store.network.wifi.channel) • \(store.network.wifi.band)", color: .blue)
                                    wifiTile("Channel Width", "\(store.network.wifi.channelWidthMHz) MHz", color: .indigo)
                                }

                                if store.network.wifiAirtime.valid {
                                    let wa = store.network.wifiAirtime
                                    Divider()
                                    HStack {
                                        Text("Deep Wi-Fi Airtime & Contention (IOReport)")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if !wa.linkQuality.isEmpty {
                                            Text("LQM: \(wa.linkQuality)")
                                                .font(.system(size: 10, weight: .bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background((wa.linkQuality == "Good" ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                                                .foregroundStyle(wa.linkQuality == "Good" ? .green : .orange)
                                        }
                                    }
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 8) {
                                        wifiTile("Channel Busy (CCA)", String(format: "%.1f%%", wa.ccaTotalPercent), color: wa.ccaTotalPercent > 50 ? .red : (wa.ccaTotalPercent > 25 ? .orange : .green))
                                        wifiTile("OBSS / Interference", String(format: "%.1f%% / %.1f%%", wa.ccaOBSSPercent, wa.ccaInterferencePercent), color: wa.ccaOBSSPercent > 30 ? .orange : .secondary)
                                        wifiTile("PHY Mode / MIMO", "\(wa.phyMode.isEmpty ? "Wi-Fi" : wa.phyMode)\(wa.nss > 0 ? " • \(wa.nss)×\(wa.nss)" : "")", color: .cyan)
                                        wifiTile("Expected Peak Lat.", wa.expectedLatencyMs > 0 ? String(format: "%.0f ms", wa.expectedLatencyMs) : "—", color: wa.expectedLatencyMs > 100 ? .orange : .primary)
                                        wifiTile("Link Open Ratio", String(format: "%.1f%%", wa.linkOpenPercent), color: .blue)
                                        wifiTile("BT Coexistence", wa.btCoexEnabled ? "Active" : (wa.btCoexTDM ? "TDM Standby" : "Off"), color: wa.btCoexEnabled ? .orange : .secondary)
                                    }
                                }
                            }
                        } else {
                            Text("Wi-Fi radio is currently not associated with an access point.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // Kernel Protocol Stack Counters
                SectionCard(title: "Kernel Protocol Stack Counters", subtitle: "Live XNU sysctl net.inet.{tcp,udp,ip}.stats", icon: "square.stack.3d.down.right", accent: .blue) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                        VStack(spacing: 6) {
                            Text("TCP Stack").font(.system(size: 11, weight: .bold)).foregroundStyle(.blue).frame(maxWidth: .infinity, alignment: .leading)
                            KeyValueRow(label: "Segments RX", value: Formatters.countRate(store.network.protocols.tcpRxPacketsPerSec))
                            KeyValueRow(label: "Segments TX", value: Formatters.countRate(store.network.protocols.tcpTxPacketsPerSec))
                            KeyValueRow(label: "Retransmits", value: Formatters.countRate(store.network.protocols.tcpRetransmitPacketsPerSec))
                            KeyValueRow(label: "Conn Attempts", value: Formatters.countRate(store.network.protocols.tcpConnAttemptsPerSec))
                            KeyValueRow(label: "TCP Drops", value: Formatters.countRate(store.network.protocols.tcpDropsPerSec))
                        }
                        VStack(spacing: 6) {
                            Text("UDP Stack").font(.system(size: 11, weight: .bold)).foregroundStyle(.teal).frame(maxWidth: .infinity, alignment: .leading)
                            KeyValueRow(label: "Datagrams RX", value: Formatters.countRate(store.network.protocols.udpRxPacketsPerSec))
                            KeyValueRow(label: "Datagrams TX", value: Formatters.countRate(store.network.protocols.udpTxPacketsPerSec))
                            KeyValueRow(label: "UDP Drops", value: Formatters.countRate(store.network.protocols.udpDropsPerSec))
                        }
                        VStack(spacing: 6) {
                            Text("IPv4 / IP Stack").font(.system(size: 11, weight: .bold)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                            KeyValueRow(label: "Packets RX", value: Formatters.countRate(store.network.protocols.ipRxPacketsPerSec))
                            KeyValueRow(label: "Packets TX", value: Formatters.countRate(store.network.protocols.ipTxPacketsPerSec))
                            KeyValueRow(label: "Retransmit Ratio", value: Formatters.percent(store.network.protocols.tcpRetransmitPercent, decimals: 2))
                        }
                    }
                }

                // Interfaces Table
                SectionCard(title: "Network Interfaces", subtitle: "Per-interface link state, IP addresses, throughput & errors", icon: "cable.connector", accent: .orange) {
                    Toggle("Show All / Inactive", isOn: $showAllInterfaces)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                } content: {
                    VStack(spacing: 4) {
                        HStack {
                            Text("Interface").frame(width: 82, alignment: .leading)
                            Text("IPv4 Address").frame(width: 115, alignment: .leading)
                            Text("Speed / MTU").frame(width: 100, alignment: .trailing)
                            Text("RX /s").frame(width: 82, alignment: .trailing)
                            Text("TX /s").frame(width: 82, alignment: .trailing)
                            Text("Total RX").frame(width: 80, alignment: .trailing)
                            Text("Total TX").frame(width: 80, alignment: .trailing)
                            Text("Err / Drop").frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        Divider()

                        ForEach(displayedInterfaces) { iface in
                            HStack {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(iface.isUp && iface.isRunning ? Color.green : Color.gray.opacity(0.4))
                                        .frame(width: 7, height: 7)
                                    Text(iface.name).fontWeight(.semibold)
                                }
                                .frame(width: 82, alignment: .leading)

                                Text(iface.ipv4.isEmpty ? (iface.ipv6.isEmpty ? "—" : "IPv6") : iface.ipv4)
                                    .foregroundStyle(iface.ipv4.isEmpty ? .tertiary : .primary)
                                    .lineLimit(1)
                                    .frame(width: 115, alignment: .leading)

                                Text("\(Formatters.linkSpeed(iface.baudrate)) / \(iface.mtu)")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 100, alignment: .trailing)

                                Text(Formatters.rateBytes(iface.rxBytesPerSec))
                                    .foregroundStyle(.orange)
                                    .frame(width: 82, alignment: .trailing)

                                Text(Formatters.rateBytes(iface.txBytesPerSec))
                                    .foregroundStyle(.yellow)
                                    .frame(width: 82, alignment: .trailing)

                                Text(Formatters.bytes(iface.totalRxBytes))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 80, alignment: .trailing)

                                Text(Formatters.bytes(iface.totalTxBytes))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 80, alignment: .trailing)

                                Text("\(iface.errors) / \(iface.drops)")
                                    .foregroundStyle((iface.errors + iface.drops) > 0 ? .red : .secondary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.vertical, 3)
                        }
                    }
                }
                // Per-Process Network Traffic (NetworkStatistics)
                SectionCard(
                    title: "Per-Process Network Traffic",
                    subtitle: "Live RX/TX bytes per second from macOS NetworkStatistics.framework (zero-root)",
                    icon: "arrow.up.arrow.down.circle.fill",
                    accent: .orange
                ) {
                    if store.network.topProcesses.isEmpty {
                        Text("Monitoring per-process network sockets… active traffic will appear here.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 4) {
                            HStack {
                                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                                Text("PID").frame(width: 60, alignment: .trailing)
                                Text("RX /s").frame(width: 88, alignment: .trailing)
                                Text("TX /s").frame(width: 88, alignment: .trailing)
                                Text("Total RX").frame(width: 88, alignment: .trailing)
                                Text("Total TX").frame(width: 88, alignment: .trailing)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(store.network.topProcesses.prefix(15)) { p in
                                HStack {
                                    Text(p.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(p.pid)").foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                                    Text(Formatters.rateBytes(p.rxBytesPerSec)).foregroundStyle(p.rxBytesPerSec > 0 ? .orange : .secondary).frame(width: 88, alignment: .trailing)
                                    Text(Formatters.rateBytes(p.txBytesPerSec)).foregroundStyle(p.txBytesPerSec > 0 ? .yellow : .secondary).frame(width: 88, alignment: .trailing)
                                    Text(Formatters.bytes(p.totalRxBytes)).foregroundStyle(.secondary).frame(width: 88, alignment: .trailing)
                                    Text(Formatters.bytes(p.totalTxBytes)).foregroundStyle(.secondary).frame(width: 88, alignment: .trailing)
                                }
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                // Active Network Sockets (PROC_PIDFDSOCKETINFO)
                SectionCard(
                    title: "Active Network Sockets",
                    subtitle: "\(filteredSockets.count) of \(store.network.sockets.count) open TCP/UDP sockets across accessible processes",
                    icon: "point.topleft.down.to.point.bottomright.curvepath.fill",
                    accent: .blue
                ) {
                    HStack(spacing: 8) {
                        Picker("Filter", selection: $socketFilter) {
                            ForEach(socketFilters, id: \.self) { f in
                                Text(f).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 310)

                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                            TextField("Search process, IP, port…", text: $socketSearch)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        .frame(width: 170)
                    }
                } content: {
                    if filteredSockets.isEmpty {
                        Text("No matching TCP/UDP sockets found.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 4) {
                            HStack {
                                Text("Process").frame(width: 130, alignment: .leading)
                                Text("PID").frame(width: 52, alignment: .trailing)
                                Text("Proto").frame(width: 48, alignment: .center)
                                Text("State").frame(width: 92, alignment: .leading)
                                Text("Local Endpoint").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Remote Endpoint").frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            Divider()

                            ForEach(filteredSockets.prefix(40)) { s in
                                HStack {
                                    Text(s.processName).fontWeight(.medium).lineLimit(1).frame(width: 130, alignment: .leading)
                                    Text("\(s.pid)").foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                                    Text(s.proto)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(s.proto.hasPrefix("TCP") ? .blue : .teal)
                                        .frame(width: 48, alignment: .center)
                                    Text(s.state)
                                        .foregroundStyle(s.state == "LISTEN" ? .green : (s.state == "ESTABLISHED" ? .orange : .secondary))
                                        .lineLimit(1)
                                        .frame(width: 92, alignment: .leading)
                                    Text("\(s.localAddr):\(s.localPort)")
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(s.remotePort > 0 ? "\(s.remoteAddr):\(s.remotePort)" : "—")
                                        .foregroundStyle(s.remotePort > 0 ? .primary : .tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func wifiTile(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }

    private var filteredSockets: [SocketMetric] {
        var list = store.network.sockets
        switch socketFilter {
        case "TCP": list = list.filter { $0.proto.hasPrefix("TCP") }
        case "UDP": list = list.filter { $0.proto.hasPrefix("UDP") }
        case "LISTEN": list = list.filter { $0.state == "LISTEN" }
        case "ESTABLISHED": list = list.filter { $0.state == "ESTABLISHED" }
        default: break
        }
        if !socketSearch.isEmpty {
            let q = socketSearch.lowercased()
            list = list.filter {
                $0.processName.lowercased().contains(q) ||
                $0.localAddr.lowercased().contains(q) ||
                $0.remoteAddr.lowercased().contains(q) ||
                String($0.localPort).contains(q) ||
                String($0.remotePort).contains(q) ||
                String($0.pid).contains(q)
            }
        }
        return list
    }

    private var displayedInterfaces: [NetworkInterfaceMetrics] {
        if showAllInterfaces { return store.network.interfaces }
        return store.network.interfaces.filter {
            $0.isUp && ($0.totalRxBytes > 0 || $0.totalTxBytes > 0 || !$0.ipv4.isEmpty)
        }
    }
}
