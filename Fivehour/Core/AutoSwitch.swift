import Foundation

/// When auto-switch switches, and to which account (docs/design.md, "Auto-switch"). Pure: the
/// model gathers the numbers, this decides.
enum AutoSwitch {
    enum Mode: String, CaseIterable {
        /// Armed for one switch, then disarmed.
        case onRequest
        /// Stays armed after each switch.
        case alwaysOn
    }

    struct Candidate: Equatable {
        let id: String
        let usage: PrimaryUsage?
        let dead: Bool
    }

    struct Input {
        var active: PrimaryUsage?
        /// The active account's 5-hour usage including what local logs add since the last read.
        var activeFiveHourEstimate: Double?
        /// Where the 5-hour usage is headed two minutes from now at the current pace.
        var activeFiveHourInTwoMinutes: Double?
        /// The other accounts, in the user's order (a tie goes to the earlier one).
        var candidates: [Candidate]
        var threshold: Double
        var switchEarly: Bool
        var lastAutoSwitch: Date?
        var now: Date
    }

    enum Reason: Equatable {
        case fiveHour(Double)
        case weekly(Double)
        case climbingFast(Double)

        var text: String {
            switch self {
            case .fiveHour(let p): return "5-hour limit at \(Int(p.rounded()))%"
            case .weekly(let p): return "weekly limit at \(Int(p.rounded()))%"
            case .climbingFast(let p): return "5-hour limit at \(Int(p.rounded()))% and climbing fast"
            }
        }
    }

    enum Decision: Equatable {
        case stay
        case switchTo(String, because: Reason)
        /// Time to switch, but no account has room; `freesAt` is when the first one will.
        case noRoom(because: Reason, freesAt: Date?)
    }

    static let cooldown: TimeInterval = 5 * 60

    static func decide(_ input: Input) -> Decision {
        if let last = input.lastAutoSwitch, input.now.timeIntervalSince(last) < cooldown { return .stay }
        guard let reason = trigger(input) else { return .stay }

        var best: (id: String, room: Double)?
        for candidate in input.candidates where !candidate.dead {
            guard let usage = candidate.usage else { continue }   // never read: can't tell its room
            let five = usage.fiveHour?.percent(at: input.now) ?? 0
            let week = usage.sevenDay?.percent(at: input.now) ?? 0
            guard five < input.threshold, week < input.threshold else { continue }
            let room = 100 - max(five, week)
            if best == nil || room > best!.room { best = (candidate.id, room) }
        }
        if let best { return .switchTo(best.id, because: reason) }
        return .noRoom(because: reason, freesAt: firstFree(input))
    }

    /// Why the active account should be left, if it should.
    static func trigger(_ input: Input) -> Reason? {
        let five = input.activeFiveHourEstimate ?? input.active?.fiveHour?.percent(at: input.now)
        let week = input.active?.sevenDay?.percent(at: input.now)
        if let five, five >= input.threshold { return .fiveHour(five) }
        if let week, week >= input.threshold { return .weekly(week) }
        if input.switchEarly, let five, let ahead = input.activeFiveHourInTwoMinutes, ahead >= 100 {
            return .climbingFast(five)
        }
        return nil
    }

    /// When the first account that isn't dead gets under the threshold again: the later reset of the windows holding it back.
    private static func firstFree(_ input: Input) -> Date? {
        input.candidates.filter { !$0.dead }.compactMap { candidate -> Date? in
            guard let usage = candidate.usage else { return nil }
            let blocking = [usage.fiveHour, usage.sevenDay].compactMap { $0 }
                .filter { ($0.percent(at: input.now) ?? 0) >= input.threshold }
            return blocking.compactMap(\.resetsAt).max()
        }.min()
    }

    /// The pace of the 5-hour window from local logs: tokens in the last five minutes, converted
    /// with the percent-per-token ratio seen at the last read, projected two minutes ahead.
    static func fiveHourInTwoMinutes(current: Double?, entries: [TokenEntry], pctPerToken: Double?, now: Date) -> Double? {
        guard let current, let pctPerToken else { return nil }
        let recent = entries.reduce(0) { $1.date > now.addingTimeInterval(-5 * 60) && $1.date <= now ? $0 + $1.tokens : $0 }
        let perMinute = Double(recent) * pctPerToken / 5
        return current + perMinute * 2
    }
}
