import Foundation

/// Text rules for the list of briefs.
enum BriefList {
    /// "30 Dec". Brief dates are calendar days, so the phone's time zone and calendar don't change them.
    static func day(_ date: String, locale: Locale = .current) -> String {
        guard let day = try? Date(date, strategy: .iso8601.year().month().day()) else { return date }
        return day.formatted(Date.FormatStyle(locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
            .day().month(.abbreviated))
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
}
