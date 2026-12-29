import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct MacViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = TelemetryStore()
    @State private var selectedSection: SidebarSection = .overview

    var body: some Scene {
        WindowGroup("MacView") {
            ContentView(store: store, selectedSection: $selectedSection)
                .frame(minWidth: 1020, minHeight: 680)
                .onAppear {
                    let s = store
                    appDelegate.onTerminate = {
                        Task { @MainActor in
                            s.shutdown()
                        }
                    }
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .sidebar) {
                Divider()
                ForEach(store.visibleSections) { section in
                    if let key = SidebarSection.shortcutKey(for: section, in: store.visibleSections) {
                        Button(section.rawValue) {
                            selectedSection = section
                        }
                        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
                    } else {
                        Button(section.rawValue) {
                            selectedSection = section
                        }
                    }
                }
            }
        }

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 8) {
                Text("MacView — \(store.hardware.cpuBrand)")
                    .font(.system(size: 12, weight: .bold))
                Divider()
                KeyValueRow(label: "CPU", value: Formatters.percent(store.cpu.totalPercent))
                KeyValueRow(label: "GPU", value: Formatters.percent(store.gpu.deviceUtilizationPercent))
                KeyValueRow(label: "Memory", value: "\(Formatters.bytes(store.memory.usedBytes)) (\(Formatters.percent(store.memory.usedPercent)))")
                if store.memory.effectiveBandwidthBytesPerSec > 0 {
                    KeyValueRow(label: "Mem BW", value: Formatters.rateBytes(store.memory.effectiveBandwidthBytesPerSec))
                }
                if store.pmu.isActive {
                    KeyValueRow(label: "IPC / L1D", value: String(format: "%.2f / %.1f%%", store.pmu.ipc, store.pmu.l1dHitRatePercent))
                }
                KeyValueRow(label: "Disk", value: Formatters.rateBytes(store.disk.readBytesPerSec + store.disk.writeBytesPerSec))
                KeyValueRow(label: "Net", value: "↓\(Formatters.rateBytes(store.network.rxBytesPerSec)) ↑\(Formatters.rateBytes(store.network.txBytesPerSec))")
                if store.power.hasPowerData {
                    KeyValueRow(label: "Power", value: Formatters.watts(store.power.packageWatts))
                }
                if store.battery.hasBattery {
                    let b = store.battery
                    let flow = abs(b.batteryPowerWatts) >= 0.05 ? " • \(Formatters.signedWatts(b.batteryPowerWatts))" : ""
                    KeyValueRow(
                        label: "Battery",
                        value: "\(b.chargePercent)%\(flow)",
                        valueColor: b.isCharging ? .green : (b.chargePercent <= 20 ? .red : .primary)
                    )
                }
                Divider()
                Text("Menu Bar Readouts")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                    Toggle("CPU", isOn: $store.showMenuCPU)
                    Toggle("GPU", isOn: $store.showMenuGPU)
                    Toggle("Power", isOn: $store.showMenuPower)
                    Toggle("Temp", isOn: $store.showMenuTemp)
                    Toggle("MemBW", isOn: $store.showMenuMemBW)
                    Toggle("Net", isOn: $store.showMenuNet)
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 10))
                Divider()
                HStack {
                    Button("Open MacView") {
                        NSApp.activate(ignoringOtherApps: true)
                        for win in NSApp.windows {
                            if win.canBecomeMain {
                                win.makeKeyAndOrderFront(nil)
                            }
                        }
                    }
                    Spacer()
                    Button("Mini HUD") {
                        MiniHUDController.shared.toggle(store: store)
                    }
                }
                Button("Quit MacView") {
                    store.shutdown()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(12)
            .frame(width: 268)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                Text(store.menuBarLabelText)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}
