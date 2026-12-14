import Foundation

/// Number formatting for the UI: decimal point (comma in Spanish), unit separated by a non-breaking space.
nonisolated enum Fmt {
    private static let nbsp = "\u{00A0}"
    private static let formatterLock = NSLock()
    private static let dueFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = ClockModel.locale
        formatter.timeZone = ClockModel.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEd")
        return formatter
    }()

    static func decimal(_ value: Double, digits: Int) -> String {
        let text = String(format: "%.\(digits)f", value)
        return ClockModel.isSpanish ? text.replacingOccurrences(of: ".", with: ",") : text
    }

    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))\(nbsp)%"
    }

    /// Memory sizes, binary units like Activity Monitor: "9,2 GB", "850 MB".
    static func memory(_ bytes: Double) -> String {
        let gigabytes = bytes / 1_073_741_824
        if gigabytes >= 1 { return "\(decimal(gigabytes, digits: gigabytes >= 100 ? 0 : 1))\(nbsp)GB" }
        return "\(Int((bytes / 1_048_576).rounded()))\(nbsp)MB"
    }

    /// Storage sizes, decimal units like Finder: "107 GB".
    static func storage(_ bytes: Double) -> String {
        let gigabytes = bytes / 1e9
        if gigabytes >= 1000 { return "\(decimal(gigabytes / 1000, digits: 2))\(nbsp)TB" }
        return "\(Int(gigabytes.rounded()))\(nbsp)GB"
    }

    /// Transfer rates: "0 kB/s", "340 kB/s", "1,2 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        let kilobytes = bytesPerSecond / 1000
        if kilobytes < 999.5 { return "\(Int(kilobytes.rounded()))\(nbsp)kB/s" }
        let megabytes = kilobytes / 1000
        if megabytes < 999.5 { return "\(decimal(megabytes, digits: megabytes >= 100 ? 0 : 1))\(nbsp)MB/s" }
        return "\(decimal(megabytes / 1000, digits: 1))\(nbsp)GB/s"
    }

    static func degrees(_ celsius: Double) -> String {
        "\(Int(celsius.rounded()))\(nbsp)°C"
    }

    /// "for 4 min", "for less than 1 min", "for 1 h 5 min" ("desde hace …" in Spanish).
    static func since(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return locOffMain("for less than 1\(nbsp)min", "desde hace menos de 1\(nbsp)min") }
        if minutes < 60 { return locOffMain("for \(minutes)\(nbsp)min", "desde hace \(minutes)\(nbsp)min") }
        return locOffMain("for \(minutes / 60)\(nbsp)h \(minutes % 60)\(nbsp)min", "desde hace \(minutes / 60)\(nbsp)h \(minutes % 60)\(nbsp)min")
    }

    /// "3:05 PM" ("3:05 p. m." in Spanish) in the configured time zone.
    static func time(_ date: Date) -> String {
        let parts = ClockModel.calendar.dateComponents([.hour, .minute], from: date)
        let hour = ((parts.hour ?? 0) + 11) % 12 + 1
        let morning = (parts.hour ?? 0) < 12
        let period = ClockModel.isSpanish ? (morning ? "a.\u{00A0}m." : "p.\u{00A0}m.") : (morning ? "AM" : "PM")
        return "\(hour):\(String(format: "%02d", parts.minute ?? 0))\u{00A0}\(period)"
    }

    /// Compact 24h time for narrow cards: "15:05".
    static func timeCompact(_ date: Date) -> String {
        let parts = ClockModel.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "in 23 min", "in 1 h 5 min" ("en …" in Spanish).
    static func countdown(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return locOffMain("in \(minutes)\(nbsp)min", "en \(minutes)\(nbsp)min") }
        return locOffMain("in \(minutes / 60)\(nbsp)h \(minutes % 60)\(nbsp)min", "en \(minutes / 60)\(nbsp)h \(minutes % 60)\(nbsp)min")
    }

    /// "now", "5 min ago", "2 h ago", "yesterday", "3 d ago" (Spanish: "ahora", "hace 5 min", …).
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return locOffMain("now", "ahora") }
        if seconds < 3600 { return locOffMain("\(Int(seconds / 60))\(nbsp)min ago", "hace \(Int(seconds / 60))\(nbsp)min") }
        if seconds < 86_400 { return locOffMain("\(Int(seconds / 3600))\(nbsp)h ago", "hace \(Int(seconds / 3600))\(nbsp)h") }
        let days = Int(seconds / 86_400)
        return days == 1 ? locOffMain("yesterday", "ayer") : locOffMain("\(days)\(nbsp)d ago", "hace \(days)\(nbsp)d")
    }

    /// Compact age for narrow cards: "now" ("ahora"), "10m", "5h", "3d".
    static func agoCompact(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return locOffMain("now", "ahora") }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86_400))d"
    }

    /// Short due date: "today 3:00 PM", "tomorrow", "Mon 16" (Spanish: "hoy …", "mañana", "lun 16").
    static func due(_ date: Date, now: Date = Date()) -> String {
        let calendar = ClockModel.calendar
        let hasTime = calendar.dateComponents([.hour, .minute], from: date) != DateComponents(hour: 0, minute: 0)
        let suffix = hasTime ? " \(time(date))" : ""
        if calendar.isDate(date, inSameDayAs: now) { return locOffMain("today", "hoy") + suffix }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return locOffMain("tomorrow", "mañana") + suffix }
        formatterLock.lock()
        defer { formatterLock.unlock() }
        dueFormatter.timeZone = ClockModel.timeZone
        if dueFormatter.locale != ClockModel.locale {
            dueFormatter.locale = ClockModel.locale
            dueFormatter.setLocalizedDateFormatFromTemplate("EEEd")
        }
        return dueFormatter.string(from: date)
    }
}
