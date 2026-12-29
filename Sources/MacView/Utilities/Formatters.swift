import Foundation

enum Formatters {
    static func bytes(_ b: UInt64) -> String {
        bytes(Double(b))
    }

    static func bytes(_ b: Double) -> String {
        let absB = abs(b)
        if absB >= 1_099_511_627_776 {
            return String(format: "%.2f TB", b / 1_099_511_627_776.0)
        } else if absB >= 1_073_741_824 {
            return String(format: "%.2f GB", b / 1_073_741_824.0)
        } else if absB >= 1_048_576 {
            return String(format: "%.1f MB", b / 1_048_576.0)
        } else if absB >= 1_024 {
            return String(format: "%.0f KB", b / 1_024.0)
        } else {
            return String(format: "%.0f B", b)
        }
    }

    static func cacheSize(_ b: UInt64) -> String {
        if b == 0 { return "—" }
        if b >= 1_048_576 {
            let mb = Double(b) / 1_048_576.0
            return mb.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(mb)) MB" : String(format: "%.1f MB", mb)
        }
        return "\(b / 1024) KB"
    }

    static func rateBytes(_ bps: Double) -> String {
        let absB = abs(bps)
        if absB >= 1_000_000_000 {
            return String(format: "%.2f GB/s", bps / 1e9)
        } else if absB >= 1_000_000 {
            return String(format: "%.1f MB/s", bps / 1e6)
        } else if absB >= 1_000 {
            return String(format: "%.1f KB/s", bps / 1e3)
        } else {
            return String(format: "%.0f B/s", bps)
        }
    }

    static func countRate(_ v: Double) -> String {
        let a = abs(v)
        if a >= 1e9 { return String(format: "%.2f G/s", v / 1e9) }
        if a >= 1e6 { return String(format: "%.2f M/s", v / 1e6) }
        if a >= 1e3 { return String(format: "%.1f K/s", v / 1e3) }
        return String(format: "%.0f /s", v)
    }

    static func freqMHz(_ mhz: Double) -> String {
        if mhz <= 0 { return "—" }
        if mhz >= 1000 {
            return String(format: "%.2f GHz", mhz / 1000.0)
        }
        return String(format: "%.0f MHz", mhz)
    }

    static func percent(_ p: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f%%", p)
    }

    static func watts(_ w: Double) -> String {
        if w <= 0.01 { return "0.0 W" }
        return String(format: "%.1f W", w)
    }

    static func signedWatts(_ w: Double) -> String {
        if abs(w) < 0.01 { return "0.00 W" }
        return String(format: "%+.2f W", w)
    }

    static func durationMinutes(_ minutes: Int) -> String {
        guard minutes >= 0 else { return "Calculating…" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    static func milliamps(_ ma: Int, signed: Bool = true) -> String {
        if abs(ma) >= 1000 {
            let amps = Double(ma) / 1000.0
            return signed ? String(format: "%+.2f A", amps) : String(format: "%.2f A", abs(amps))
        }
        return signed ? String(format: "%+d mA", ma) : "\(abs(ma)) mA"
    }

    static func uptime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let d = total / 86400
        let h = (total % 86400) / 3600
        let m = (total % 3600) / 60
        if d > 0 { return "\(d)d \(h)h \(m)m" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    static func linkSpeed(_ baudrate: UInt64) -> String {
        if baudrate == 0 { return "—" }
        if baudrate >= 1_000_000_000 {
            return String(format: "%.0f Gbps", Double(baudrate) / 1e9)
        } else if baudrate >= 1_000_000 {
            return String(format: "%.0f Mbps", Double(baudrate) / 1e6)
        }
        return "\(baudrate) bps"
    }
}
