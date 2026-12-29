import SwiftUI
import Charts

struct NetworkView: View {
    @ObservedObject var store: TelemetryStore
    @State private var showAllInterfaces = false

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
            }
            .padding(16)
        }
    }

    private var displayedInterfaces: [NetworkInterfaceMetrics] {
        if showAllInterfaces { return store.network.interfaces }
        return store.network.interfaces.filter {
            $0.isUp && ($0.totalRxBytes > 0 || $0.totalTxBytes > 0 || !$0.ipv4.isEmpty)
        }
    }
}
