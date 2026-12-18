import Foundation

// The usage API's numbers, shared by the app and the core's decisions.

struct LimitWindow: Codable, Equatable {
    var utilization: Double?   // percent, 0–100 (can exceed 100)
    var resetsAt: Date?
}

struct PrimaryUsage: Codable, Equatable {
    var fiveHour: LimitWindow?
    var sevenDay: LimitWindow?
}

struct TokenEntry {
    let date: Date
    let tokens: Int
}

let fiveHours: TimeInterval = 5 * 3600

private let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

/// Parses ISO 8601 with any number of fractional digits ("…00.586985+00:00", "…07.576Z").
func parseISODate(_ string: String) -> Date? {
    var s = string
    if let dot = s.firstIndex(of: ".") {
        let end = s[s.index(after: dot)...].firstIndex(where: { !$0.isNumber }) ?? s.endIndex
        s.removeSubrange(dot..<end)
    }
    return isoFormatter.date(from: s)
}


extension LimitWindow {
    /// The usage as of `now`: a window that has reset since it was read is back at 0.
    func percent(at now: Date) -> Double? {
        if let resetsAt, resetsAt <= now { return 0 }
        return utilization
    }

    /// Reset since it was read: the reading no longer says what the window holds.
    func hasReset(at now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

/// The active account's 5-hour window as shown between usage checks: the last reading moved
/// forward by the tokens Claude Code logged after it (docs/design.md, "Usage checks").
///
/// The server's reading always wins over the local logs. They can't tell where its windows begin
/// (a window starts at the first message after the last one ended, not on the hour), they miss
/// use outside Claude Code on this Mac, and they can't tell which account a request went to
/// around a switch. So the logs only add what the server can't have seen yet.
struct FiveHourEstimate: Equatable {
    var percent: Double?
    var resetsAt: Date?
    /// Tokens Claude Code logged in the window.
    var tokens: Int
    /// Not backed by a reading of this window: it started or reset since, or there is none.
    /// Tokens added to a running window between checks don't count: the next check is minutes away.
    var estimated: Bool

    static func make(reading: LimitWindow?, readAt: Date?, entries: [TokenEntry], pctPerToken: Double?, now: Date) -> FiveHourEstimate {
        guard let reading, let readAt else {
            // Never read: the local logs are all there is.
            let block = currentBlock(entries, now: now)
            let tokens = block?.tokens ?? 0
            return FiveHourEstimate(percent: pctPerToken.map { min(100, Double(tokens) * $0) },
                                    resetsAt: block.map { $0.start + fiveHours }, tokens: tokens, estimated: true)
        }
        if let reset = reading.resetsAt, reset > now {
            // The window the server reported is still running.
            let added = sum(entries, after: readAt, until: now).tokens
            var pct = reading.utilization
            if let base = pct, let ratio = pctPerToken, added > 0 {
                pct = max(base, min(100, base + Double(added) * ratio))
            }
            return FiveHourEstimate(percent: pct, resetsAt: reset, tokens: sum(entries, after: reset - fiveHours, until: now).tokens,
                                    estimated: false)
        }
        // No window running: none had started when the server was asked ("starts with your first
        // message"), or the one it reported has reset since. Only tokens logged after that count.
        let since = max(readAt, reading.resetsAt ?? readAt)
        let new = sum(entries, after: since, until: now)
        guard let first = new.first else {
            return FiveHourEstimate(percent: 0, resetsAt: nil, tokens: 0, estimated: false)
        }
        // A window has started since; the server says exactly when it ends at the next check.
        return FiveHourEstimate(percent: pctPerToken.map { min(100, Double(new.tokens) * $0) },
                                resetsAt: first + fiveHours, tokens: new.tokens, estimated: true)
    }

    private static func sum(_ entries: [TokenEntry], after start: Date, until end: Date) -> (tokens: Int, first: Date?) {
        var tokens = 0
        var first: Date?
        for entry in entries where entry.date > start && entry.date <= end {
            tokens += entry.tokens
            if first == nil || entry.date < first! { first = entry.date }
        }
        return (tokens, first)
    }

    /// Only for an account never read: 5-hour blocks as Claude Code's session windows are commonly
    /// modelled. A block starts at the hour of the first message after the previous block ended
    /// (or after a 5h gap) and lasts 5h. The server's windows don't follow this.
    static func currentBlock(_ entries: [TokenEntry], now: Date) -> (start: Date, tokens: Int)? {
        var start: Date?
        var last: Date?
        var total = 0
        for entry in entries {
            if let s = start, let l = last, entry.date < s + fiveHours, entry.date.timeIntervalSince(l) < fiveHours {
                total += entry.tokens
            } else {
                start = Date(timeIntervalSince1970: (entry.date.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
                total = entry.tokens
            }
            last = entry.date
        }
        guard let s = start, now < s + fiveHours else { return nil }
        return (s, total)
    }
}
