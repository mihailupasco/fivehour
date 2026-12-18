import Foundation

/// Every number that decides when the usage API is called (docs/design.md, "Usage checks").
/// The scheduler asks this; nothing else picks an interval.
enum PollPolicy {
    struct Context {
        var isActive: Bool
        var dropdownOpen: Bool
        var armed: Bool
        /// The higher of the account's two windows, as last read.
        var usage: Double?
        /// The last reading is known to be out of date: a window reset since, or the active
        /// account's 5-hour window started since the server said none was running.
        var outdated = false
    }

    /// Other accounts' numbers older than this are fetched when the dropdown opens.
    static let otherFreshOnOpen: TimeInterval = 5 * 60
    /// Older than this, numbers are marked estimated and an error is shown.
    static let staleAfter: TimeInterval = 10 * 60
    /// An outdated reading is checked again this soon, for any account.
    static let outdatedInterval: TimeInterval = 30

    static func interval(_ c: Context) -> TimeInterval {
        if c.outdated { return outdatedInterval }
        guard c.isActive else { return 10 * 60 }
        if c.dropdownOpen { return 30 }
        if c.armed || (c.usage ?? 0) >= 80 { return 60 }
        return 2 * 60
    }

    /// Due when the interval has passed since the last attempt and no 429 backoff is running.
    static func isDue(lastAttempt: Date?, retryAfter: Date?, interval: TimeInterval, now: Date) -> Bool {
        if let retryAfter, now < retryAfter { return false }
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }

    /// After the `count`-th 429 in a row: 1, 2, 4, 8, then 15 minutes, or longer if the server says so.
    static func backoff(after count: Int, retryAfterHeader: TimeInterval?) -> TimeInterval {
        let exponential = min(15 * 60, 60 * pow(2, Double(max(0, count - 1))))
        return max(retryAfterHeader ?? 0, exponential)
    }
}
