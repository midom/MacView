import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?
    var openMainWindowScene: (() -> Void)?
    weak var mainWindow: NSWindow?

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

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentMainWindow()
        return false
    }

    func presentMainWindow(fromMenuBar: Bool = false) {
        NSApp.unhide(nil)

        if let win = resolvedMainWindow(), (win.isVisible || win.isMiniaturized) {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            activateAndRaise(win, deferred: fromMenuBar)
            return
        }

        // Main window was closed or not yet created: ask SwiftUI to open the single main Window scene.
        openMainWindowScene?()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            if let win = self?.resolvedMainWindow() {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func activateAndRaise(_ win: NSWindow, deferred: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if deferred {
            // Ensure focus stays on the main window after the MenuBarExtra popover finishes dismissing.
            DispatchQueue.main.async { [weak win] in
                guard let win else { return }
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func resolvedMainWindow() -> NSWindow? {
        if let win = mainWindow, NSApp.windows.contains(win) {
            return win
        }
        return NSApp.windows.first { win in
            !(win is NSPanel) && win.canBecomeMain
        }
    }
}

private struct MainWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let win = view?.window {
                onResolve(win)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let win = nsView.window {
            onResolve(win)
        }
    }
}

private struct MainWindowRootView: View {
    @ObservedObject var store: TelemetryStore
    @Binding var selectedSection: SidebarSection
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(store: store, selectedSection: $selectedSection)
            .frame(minWidth: 1020, minHeight: 680)
            .background(
                MainWindowAccessor { win in
                    appDelegate.mainWindow = win
                }
            )
            .onAppear {
                let s = store
                appDelegate.onTerminate = {
                    Task { @MainActor in
                        s.shutdown()
                    }
                }
                appDelegate.openMainWindowScene = {
                    openWindow(id: MacViewApp.mainWindowID)
                }
            }
    }
}

private struct MenuBarPopoverView: View {
    @ObservedObject var store: TelemetryStore
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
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
                    appDelegate.openMainWindowScene = {
                        openWindow(id: MacViewApp.mainWindowID)
                    }
                    appDelegate.presentMainWindow(fromMenuBar: true)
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
    }
}

@main
struct MacViewApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = TelemetryStore()
    @State private var selectedSection: SidebarSection = .overview

    var body: some Scene {
        Window("MacView", id: Self.mainWindowID) {
            MainWindowRootView(
                store: store,
                selectedSection: $selectedSection,
                appDelegate: appDelegate
            )
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Show MacView Window") {
                    appDelegate.presentMainWindow()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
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
            MenuBarPopoverView(store: store, appDelegate: appDelegate)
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
