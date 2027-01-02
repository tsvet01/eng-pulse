import Foundation

/// What Apple said about a test alert, and what happened to the last daily one.
struct PilotAlertReport: Decodable, Equatable {
    struct LastAlert: Decodable, Equatable {
        let date: String
        let state: String
        let reason: String?
        let at: String
    }
    /// One entry per phone: why Apple refused it, or nil.
    let phones: [String?]
    let last_alert: LastAlert?

    var test: String {
        guard !phones.isEmpty else { return "No phone is set up for alerts. Turn on Daily brief alerts first." }
        let refusals = phones.compactMap { $0 }
        let accepted = phones.count - refusals.count
        let sent = accepted == 0 ? [] : ["Apple accepted it for \(accepted == 1 ? "1 phone" : "\(accepted) phones")."]
        return (sent + refusals.map { "Not sent: \($0)." }).joined(separator: "\n")
    }

    func lastDaily(timeZone: TimeZone = .current) -> String {
        guard let last = last_alert else { return "No daily alert has been queued yet." }
        let outcome: String
        switch (last.state, last.reason) {
        case ("sent", _): outcome = "Apple accepted it at \(time(last.at, in: timeZone))"
        case ("pending", let reason): outcome = reason.map { "trying again, \($0)" } ?? "waiting to be sent"
        case ("skipped", "no_device"): outcome = "not sent, no phone was set up"
        case ("skipped", "preference_off"): outcome = "not sent, alerts were off"
        case (_, let reason): outcome = "not sent, \(reason ?? "no reason given")"
        }
        return "Last daily alert, for \(last.date): \(outcome)."
    }

    private func time(_ text: String, in timeZone: TimeZone) -> String {
        guard let date = ISO8601DateFormatter().date(from: text) else { return text }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_GB")
        clock.timeZone = timeZone
        clock.dateFormat = "HH:mm"
        return clock.string(from: date)
    }
}
