import SwiftUI
import Charts

struct DiskView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // KPI Row
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Disk Read",
                        value: Formatters.rateBytes(store.disk.readBytesPerSec),
                        subtitle: String(format: "%.0f IOPS • %.2f ms avg lat", store.disk.readIOPS, store.disk.avgReadLatencyMs),
                        icon: "arrow.down.circle.fill",
                        accent: .green
                    )
                    MetricCard(
                        title: "Disk Write",
                        value: Formatters.rateBytes(store.disk.writeBytesPerSec),
                        subtitle: String(format: "%.0f IOPS • %.2f ms avg lat", store.disk.writeIOPS, store.disk.avgWriteLatencyMs),
                        icon: "arrow.up.circle.fill",
                        accent: .teal
                    )
                    MetricCard(
                        title: "Total IOPS",
                        value: String(format: "%.0f /s", store.disk.readIOPS + store.disk.writeIOPS),
                        subtitle: "\(store.disk.devices.count) physical block drivers",
                        icon: "speedometer",
                        accent: .blue
                    )
                    MetricCard(
                        title: "Mounted Volumes",
                        value: "\(store.disk.volumes.count)",
                        subtitle: primaryVolumeSubtitle,
                        icon: "internaldrive",
                        accent: .indigo
                    )
                }

                // Charts
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SectionCard(title: "Throughput History (MB/s)", subtitle: "Physical block read vs write bandwidth", icon: "waveform.path.ecg", accent: .green) {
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
                            height: 155
                        )
                    }

                    SectionCard(title: "Total IOPS History", subtitle: "Combined read + write operations per second", icon: "chart.bar", accent: .blue) {
                        SingleRateChart(
                            history: store.history,
                            label: "IOPS",
                            color: .blue,
                            value: { $0.diskTotalIOPS },
                            unit: "IOPS",
                            sampleInterval: store.sampleInterval,
                            maxPoints: store.maxHistory,
                            height: 155
                        )
                    }
                }

                // Block Devices Table
                SectionCard(title: "Physical Block Storage Drivers", subtitle: "IOBlockStorageDriver hardware statistics", icon: "externaldrive.connected.to.line.below", accent: .green) {
                    VStack(spacing: 4) {
                        HStack {
                            Text("Device").frame(width: 90, alignment: .leading)
                            Text("Read /s").frame(width: 84, alignment: .trailing)
                            Text("Write /s").frame(width: 84, alignment: .trailing)
                            Text("R-IOPS").frame(width: 68, alignment: .trailing)
                            Text("W-IOPS").frame(width: 68, alignment: .trailing)
                            Text("R-Lat").frame(width: 68, alignment: .trailing)
                            Text("W-Lat").frame(width: 68, alignment: .trailing)
                            Text("Total Read").frame(maxWidth: .infinity, alignment: .trailing)
                            Text("Total Written").frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        Divider()

                        ForEach(store.disk.devices) { dev in
                            HStack {
                                Text(dev.name).fontWeight(.semibold).frame(width: 90, alignment: .leading)
                                Text(Formatters.rateBytes(dev.readBytesPerSec)).foregroundStyle(.green).frame(width: 84, alignment: .trailing)
                                Text(Formatters.rateBytes(dev.writeBytesPerSec)).foregroundStyle(.teal).frame(width: 84, alignment: .trailing)
                                Text(String(format: "%.0f", dev.readIOPS)).frame(width: 68, alignment: .trailing)
                                Text(String(format: "%.0f", dev.writeIOPS)).frame(width: 68, alignment: .trailing)
                                Text(dev.avgReadLatencyMs > 0 ? String(format: "%.2fms", dev.avgReadLatencyMs) : "—").frame(width: 68, alignment: .trailing)
                                Text(dev.avgWriteLatencyMs > 0 ? String(format: "%.2fms", dev.avgWriteLatencyMs) : "—").frame(width: 68, alignment: .trailing)
                                Text(Formatters.bytes(dev.totalBytesRead)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                                Text(Formatters.bytes(dev.totalBytesWritten)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.vertical, 3)
                        }
                    }
                }

                // NVMe SSD SMART Health & Wear
                if !store.disk.nvmeSmart.isEmpty {
                    SectionCard(
                        title: "NVMe SSD SMART Health & Wear",
                        subtitle: "Live hardware diagnostics from IONVMeBlockStorageDevice (zero-root)",
                        icon: "heart.text.square.fill",
                        accent: .green
                    ) {
                        VStack(spacing: 12) {
                            ForEach(store.disk.nvmeSmart) { smart in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text(smart.deviceName)
                                            .font(.system(size: 13, weight: .bold))
                                        Spacer()
                                        let healthOK = smart.criticalWarning == 0 && smart.mediaErrors == 0 && smart.percentageUsed < 90
                                        Text(healthOK ? "HEALTHY" : "CHECK SMART")
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background((healthOK ? Color.green : Color.red).opacity(0.15), in: Capsule())
                                            .foregroundStyle(healthOK ? .green : .red)
                                    }

                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 8) {
                                        smartTile("Temperature", String(format: "%.0f °C", smart.temperatureC), color: smart.temperatureC > 65 ? .orange : .green)
                                        smartTile("Wear Used", "\(smart.percentageUsed)%", color: smart.percentageUsed > 80 ? .orange : .blue)
                                        smartTile("Available Spare", "\(smart.availableSparePercent)% (min \(smart.availableSpareThresholdPercent)%)", color: smart.availableSparePercent <= smart.availableSpareThresholdPercent ? .red : .green)
                                        smartTile("Lifetime Data Read", Formatters.bytes(smart.bytesReadLifetime), color: .teal)
                                        smartTile("Lifetime Data Written", Formatters.bytes(smart.bytesWrittenLifetime), color: .indigo)
                                        smartTile("Power-On Hours", "\(smart.powerOnHours) hrs (\(smart.powerCycles) cycles)", color: .secondary)
                                        smartTile("Unsafe Shutdowns", "\(smart.unsafeShutdowns)", color: smart.unsafeShutdowns > 0 ? .orange : .secondary)
                                        smartTile("Media Errors", "\(smart.mediaErrors)", color: smart.mediaErrors > 0 ? .red : .green)
                                    }
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }

                // Mounted Volumes
                SectionCard(title: "Mounted Volumes", subtitle: "Capacity and filesystem usage", icon: "internaldrive.fill", accent: .indigo) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 10) {
                        ForEach(store.disk.volumes) { vol in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(vol.mountPoint)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(vol.fsType.uppercased())
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.indigo.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.indigo)
                                }
                                GaugeBar(
                                    fraction: vol.usedPercent / 100.0,
                                    color: vol.usedPercent > 85 ? .orange : .indigo
                                )
                                HStack {
                                    Text("\(Formatters.bytes(vol.usedBytes)) used of \(Formatters.bytes(vol.totalBytes))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Formatters.bytes(vol.availableBytes)) free")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .monospacedDigit()
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                // APFS Purgeable Space & Local Snapshots
                if store.disk.purgeableBytes > 0 || !store.disk.apfsSnapshots.isEmpty {
                    SectionCard(
                        title: "APFS Purgeable Space & Local Snapshots",
                        subtitle: "Reclaimable macOS cache/Time Machine space and mounted APFS snapshots",
                        icon: "clock.arrow.circlepath",
                        accent: .purple
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            KeyValueRow(
                                label: "Purgeable / Reclaimable Space",
                                value: Formatters.bytes(store.disk.purgeableBytes),
                                valueColor: store.disk.purgeableBytes > 50_000_000_000 ? .orange : .purple
                            )
                            KeyValueRow(
                                label: "Local APFS Snapshots",
                                value: store.disk.apfsSnapshots.isEmpty ? "None detected (or root-restricted)" : "\(store.disk.apfsSnapshots.count)"
                            )
                            if !store.disk.apfsSnapshots.isEmpty {
                                Divider()
                                ForEach(store.disk.apfsSnapshots.prefix(12), id: \.self) { snap in
                                    Text(snap)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                // Top Disk-Active Processes
                SectionCard(title: "Top Disk I/O Processes", subtitle: "Sorted by live + cumulative disk I/O", icon: "list.bullet", accent: .teal) {
                    VStack(spacing: 4) {
                        HStack {
                            Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                            Text("PID").frame(width: 58, alignment: .trailing)
                            Text("Read /s").frame(width: 85, alignment: .trailing)
                            Text("Write /s").frame(width: 85, alignment: .trailing)
                            Text("Total Read").frame(width: 90, alignment: .trailing)
                            Text("Total Written").frame(width: 90, alignment: .trailing)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        Divider()

                        ForEach(topDiskProcesses) { p in
                            HStack {
                                Text(p.name).fontWeight(.medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(p.pid)").foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
                                Text(Formatters.rateBytes(p.diskReadBytesPerSec)).foregroundStyle(.green).frame(width: 85, alignment: .trailing)
                                Text(Formatters.rateBytes(p.diskWriteBytesPerSec)).foregroundStyle(.teal).frame(width: 85, alignment: .trailing)
                                Text(Formatters.bytes(p.totalDiskReadBytes)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                                Text(Formatters.bytes(p.totalDiskWriteBytes)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                            }
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func smartTile(_ label: String, _ value: String, color: Color) -> some View {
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

    private var primaryVolumeSubtitle: String {
        if let root = store.disk.volumes.first(where: { $0.mountPoint == "/" || $0.mountPoint == "/System/Volumes/Data" }) {
            return "\(Formatters.bytes(root.availableBytes)) available"
        }
        return "APFS / Local storage"
    }

    private var topDiskProcesses: [ProcessEntry] {
        Array(store.processes.sorted {
            let aLive = $0.diskReadBytesPerSec + $0.diskWriteBytesPerSec
            let bLive = $1.diskReadBytesPerSec + $1.diskWriteBytesPerSec
            if abs(aLive - bLive) > 1024 { return aLive > bLive }
            return ($0.totalDiskReadBytes + $0.totalDiskWriteBytes) > ($1.totalDiskReadBytes + $1.totalDiskWriteBytes)
        }.prefix(10))
    }
}
