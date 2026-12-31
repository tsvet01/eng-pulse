import Foundation

/// What the list shows, in order: the two newest briefs large, then one row each.
enum BriefListItem: Identifiable, Equatable {
    case large(Summary, label: String)
    case month(String, id: String)
    case row(Summary, day: String, spokenDate: String)

    var id: String {
        switch self {
        case .large(let summary, _), .row(let summary, _, _): summary.id
        case .month(_, let id): id
        }
    }

    var summary: Summary? {
        switch self {
        case .large(let summary, _), .row(let summary, _, _): summary
        case .month: nil
        }
    }

    /// `summaries` is newest first. Dates are calendar days, so they are compared as text in the phone's time zone.
    static func items(for summaries: [Summary], searching: Bool, now: Date,
                      timeZone: TimeZone = .current, locale: Locale = .current) -> [BriefListItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        let today = text(now, calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now).map { text($0, calendar) }

        var items: [BriefListItem] = []
        var month: Substring?
        for (index, summary) in summaries.enumerated() {
            let date = date(summary.date, calendar)
            let spoken = date?.formatted(style.day().month(.wide)) ?? summary.date
            let isLarge = index < 2 && !searching
            if isLarge {
                let label = summary.date == today ? "Today" : summary.date == yesterday ? "Yesterday" : spoken
                items.append(.large(summary, label: label))
            }
            if let date {
                let current = summary.date.prefix(7)
                if !isLarge, month != current {
                    items.append(.month(date.formatted(style.month(.wide)), id: "month-\(current)"))
                }
                month = current
            }
            if !isLarge {
                let day = date.map { String(calendar.component(.day, from: $0)) } ?? summary.date
                items.append(.row(summary, day: day, spokenDate: spoken))
            }
        }
        return items
    }

    static func matching(_ query: String, in summaries: [Summary]) -> [Summary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return summaries }
        return summaries.filter { summary in
            // "blog.cloudflare", without the ending that every address has.
            let site = summary.originalHost?.split(separator: ".").dropLast().joined(separator: ".")
            return [summary.title, summary.summarySnippet, site].contains { $0?.localizedStandardContains(query) == true }
        }
    }

    private static func text(_ date: Date, _ calendar: Calendar) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private static func date(_ text: String, _ calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let day = DateComponents(calendar: calendar, year: parts[0], month: parts[1], day: parts[2])
        return day.isValidDate ? day.date : nil
    }
}
