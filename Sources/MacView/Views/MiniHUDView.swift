import SwiftUI
import AppKit

@MainActor
final class MiniHUDController: ObservableObject {
    static let shared = MiniHUDController()
    @Published var isVisible: Bool = false
    private var panel: NSPanel?

    func toggle(store: TelemetryStore) {
        if isVisible {
            hide()
        } else {
            show(store: store)
        }
    }

    func show(store: TelemetryStore) {
        if let p = panel {
            p.orderFrontRegardless()
            isVisible = true
            return
        }

        let content = MiniHUDView(store: store) { [weak self] in
            self?.hide()
        }
        let hosting = NSHostingView(rootView: content)
        let p = NSPanel(
            contentRect: NSRect(x: 40, y: 80, width: 640, height: 56),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.contentView = hosting
        p.orderFrontRegardless()
        self.panel = p
        self.isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }
}

struct MiniHUDView: View {
    @ObservedObject var store: TelemetryStore
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            hudCell("CPU", Formatters.percent(store.cpu.totalPercent, decimals: 0), color: .blue)
            hudCell("GPU", Formatters.percent(store.gpu.deviceUtilizationPercent, decimals: 0), color: .yellow)
            hudCell("MEM", Formatters.percent(store.memory.usedPercent, decimals: 0), color: .purple)
            if store.memory.effectiveBandwidthBytesPerSec > 0 {
                hudCell("BW", Formatters.rateBytes(store.memory.effectiveBandwidthBytesPerSec), color: .pink)
            }
            if store.power.hasPowerData {
                hudCell("PWR", Formatters.watts(store.power.packageWatts), color: .orange)
            }
            if store.thermals.cpuMaxTempC > 0 {
                hudCell("TEMP", String(format: "%.0f°C", store.thermals.cpuMaxTempC), color: store.thermals.cpuMaxTempC >= 80 ? .red : .green)
            }
            if store.pmu.isActive || store.cpu.userProcessesIPC > 0 {
                hudCell("IPC", String(format: "%.2f", store.pmu.isActive ? store.pmu.ipc : store.cpu.userProcessesIPC), color: .cyan)
            }
            if store.mediaBuses.maxLiveDisplayFPS > 1 {
                hudCell("FPS", String(format: "%.0f", store.mediaBuses.maxLiveDisplayFPS), color: .indigo)
            }
            hudCell("NET", "↓\(Formatters.rateBytes(store.network.rxBytesPerSec))", color: .teal)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close Mini HUD")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
        )
    }

    private func hudCell(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}
