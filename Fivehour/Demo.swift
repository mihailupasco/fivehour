import Foundation

/// Made-up accounts and numbers for SwiftUI previews and the README screenshots
/// (`scripts/screenshots.sh`). Nothing here is read from this Mac.
struct Demo {
    struct DemoAccount {
        let saved: SavedAccount
        let usage: PrimaryUsage
    }

    var now: Date
    /// The first one is the active account.
    var accounts: [DemoAccount]
    var entries: [TokenEntry] = []
    var pctPerToken: Double? = nil
    var armed = false

    static func account(_ name: String, _ email: String, five: Double?, fiveResetsIn: TimeInterval?, week: Double,
                        weekResetsIn: TimeInterval, now: Date, dead: Bool = false) -> DemoAccount {
        var saved = SavedAccount(account: OAuthAccount(json: ["accountUuid": "demo-\(name)", "emailAddress": email])!, name: name)
        saved.dead = dead
        let usage = PrimaryUsage(fiveHour: LimitWindow(utilization: five, resetsAt: fiveResetsIn.map { now + $0 }),
                                 sevenDay: LimitWindow(utilization: week, resetsAt: now + weekResetsIn))
        return DemoAccount(saved: saved, usage: usage)
    }

    /// Three accounts: the active one mid-session, one with room, one at its limit.
    static func standard(armed: Bool = false) -> Demo {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let minute: TimeInterval = 60, hour = 60 * minute, day = 24 * hour
        let fiveStart = now + 2 * hour + 18 * minute - fiveHours
        // Tokens in the active window, so the dropdown shows a count under the bar.
        let entries = stride(from: 0.0, to: now.timeIntervalSince(fiveStart), by: 4 * minute).map {
            TokenEntry(date: fiveStart + $0 + 30, tokens: 4_200)
        }
        return Demo(now: now, accounts: [
            account("Personal", "alex@example.com", five: 42, fiveResetsIn: 2 * hour + 18 * minute,
                    week: 61, weekResetsIn: 2 * day + 7 * hour, now: now),
            account("Work", "alex@work.example", five: 8, fiveResetsIn: 4 * hour + 41 * minute,
                    week: 23, weekResetsIn: 5 * day + 2 * hour, now: now),
            account("Side project", "alex.side@example.com", five: 100, fiveResetsIn: 1 * hour + 5 * minute,
                    week: 88, weekResetsIn: 3 * day + 11 * hour, now: now),
        ], entries: entries, pctPerToken: 42.0 / Double(entries.reduce(0) { $0 + $1.tokens }), armed: armed)
    }
}
