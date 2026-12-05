import Foundation

/// Pure-Foundation panel timestamp formatter and sample generator shared by pane views and Settings.
public enum PanelDateFormatting {
    public static let defaultCustomPattern = "yyyy-MM-dd HH:mm:ss"

    /// Trims whitespace and falls back to `defaultCustomPattern` when empty.
    public static func sanitizedCustomPattern(_ pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultCustomPattern : trimmed
    }

    /// Configures a `DateFormatter` for the given `PanelDateFormat` preset or custom pattern.
    public static func configure(
        _ formatter: DateFormatter,
        format: PanelDateFormat,
        customPattern: String = defaultCustomPattern,
        locale: Locale = .current
    ) {
        switch format {
        case .locale:
            formatter.doesRelativeDateFormatting = false
            formatter.dateFormat = nil
            formatter.locale = locale
            formatter.dateStyle = .short
            formatter.timeStyle = .short
        case .iso8601:
            formatter.doesRelativeDateFormatting = false
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
        case .european:
            formatter.doesRelativeDateFormatting = false
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "dd.MM.yyyy HH:mm"
        case .us:
            formatter.doesRelativeDateFormatting = false
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "MM/dd/yyyy h:mm a"
        case .shortDateOnly:
            formatter.doesRelativeDateFormatting = false
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
        case .relative:
            formatter.dateFormat = nil
            formatter.locale = locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
        case .custom:
            formatter.doesRelativeDateFormatting = false
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.locale = locale
            formatter.dateFormat = sanitizedCustomPattern(customPattern)
        }
    }

    /// Returns a formatted sample string for UI labels and live previews.
    public static func previewString(
        for format: PanelDateFormat,
        customPattern: String = defaultCustomPattern,
        date: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        configure(formatter, format: format, customPattern: customPattern, locale: locale)
        return formatter.string(from: date)
    }
}
