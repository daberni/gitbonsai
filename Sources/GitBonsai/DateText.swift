import Foundation
import SwiftUI
import GitBonsaiCore

/// The app's shared date formatters, in the app language.
@MainActor
enum DateText {
    /// "5 minutes ago" in the history, the detail panel and the toolbar.
    static func relative(_ date: Date) -> String {
        fullRelative.localizedString(for: date, relativeTo: Date())
    }

    /// "5 min. ago" in the narrower lists of panels and the ref picker.
    static func shortRelative(_ date: Date) -> String {
        shortRelativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    /// "now", "5 minutes ago", "yesterday" for a moment that has just passed, such as a remote's last fetch; the system's reference style, without seconds.
    /// From a week on it counts whole weeks, months or years, which stay as short as the rest where the reference style would name a date.
    static func reference(_ date: Date) -> String {
        let now = max(Date(), date)
        var calendar = Calendar.current
        calendar.locale = AppLanguage.locale
        let age = calendar.dateComponents([.year, .month, .day], from: date, to: now)
        if let years = age.year, years >= 1 { return fullRelative.localizedString(from: DateComponents(year: -years)) }
        if let months = age.month, months >= 1 { return fullRelative.localizedString(from: DateComponents(month: -months)) }
        if let days = age.day, days >= 7 { return fullRelative.localizedString(from: DateComponents(weekOfMonth: -(days / 7))) }
        let style = SystemFormatStyle.DateReference(to: date).locale(AppLanguage.locale)
        return String(style.format(now).characters)
    }

    /// The exact date in tooltips.
    static func exact(_ date: Date) -> String {
        exactFormatter.string(from: date)
    }

    /// "14.03.2024", as short as the language writes a whole date, in the blame column.
    static func day(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMdd")
        return formatter
    }()

    private static let fullRelative = relativeFormatter(.full)
    private static let shortRelativeFormatter = relativeFormatter(.short)

    private static func relativeFormatter(_ style: RelativeDateTimeFormatter.UnitsStyle) -> RelativeDateTimeFormatter {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = style
        formatter.locale = AppLanguage.locale
        return formatter
    }

    private static let exactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale
        // A pattern per language rather than a template, so the German pattern stays exactly the one the history has always shown.
        formatter.dateFormat = String(localized: "history.row.dateFormat", defaultValue: "EEE, MMM d, yyyy, HH:mm", bundle: .module, comment: "Date format pattern (Unicode/ICU) for a commit's exact date in tooltips")
        return formatter
    }()
}
