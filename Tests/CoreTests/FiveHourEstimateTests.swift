import Foundation
import Testing
@testable import Core

@Suite struct FiveHourEstimateTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    func entry(_ minutes: Double, _ tokens: Int) -> TokenEntry { TokenEntry(date: at(minutes), tokens: tokens) }

    /// 2026-12-18: the server's window ended, it said none was running, and the app showed ~35%
    /// from tokens logged before that, in a window of its own guessing.
    @Test func noWindowRunningIgnoresTokensTheServerAlreadySaw() {
        let e = FiveHourEstimate.make(reading: LimitWindow(utilization: 0, resetsAt: nil), readAt: at(-1),
                                      entries: [entry(-22, 41_000), entry(-19, 24_000), entry(-17, 26_000), entry(-13, 2_000)],
                                      pctPerToken: 0.000_38, now: now)
        #expect(e == FiveHourEstimate(percent: 0, resetsAt: nil, tokens: 0, estimated: false))
    }

    @Test func aWindowStartedSinceTheReadingIsEstimatedFromItsTokens() {
        let e = FiveHourEstimate.make(reading: LimitWindow(utilization: 0, resetsAt: nil), readAt: at(-5),
                                      entries: [entry(-10, 50_000), entry(-2, 10_000), entry(-1, 10_000)],
                                      pctPerToken: 0.0001, now: now)
        #expect(e.estimated)
        #expect(e.tokens == 20_000)
        #expect(abs(e.percent! - 2) < 1e-9)
        #expect(e.resetsAt == at(-2) + fiveHours)
    }

    @Test func aRunningWindowMovesForwardByTokensLoggedAfterTheReading() {
        let window = LimitWindow(utilization: 40, resetsAt: at(120))
        let entries = [entry(-60, 100_000), entry(-3, 1_000), entry(-1, 9_000)]
        let e = FiveHourEstimate.make(reading: window, readAt: at(-2), entries: entries, pctPerToken: 0.0001, now: now)
        #expect(abs(e.percent! - 40.9) < 1e-9)          // only the 9K logged after the reading
        #expect(e.resetsAt == at(120))
        #expect(e.tokens == 110_000)                      // everything since the window began
        #expect(!e.estimated)
    }

    @Test func aRunningWindowNeverGoesBelowTheReadingNorAbove100() {
        let window = LimitWindow(utilization: 99, resetsAt: at(60))
        let e = FiveHourEstimate.make(reading: window, readAt: at(-2), entries: [entry(-1, 1_000_000)], pctPerToken: 0.001, now: now)
        #expect(e.percent == 100)
        let over = FiveHourEstimate.make(reading: LimitWindow(utilization: 104, resetsAt: at(60)), readAt: at(-2),
                                         entries: [entry(-1, 10)], pctPerToken: 0.001, now: now)
        #expect(over.percent == 104)
    }

    @Test func afterAResetOnlyTokensSinceTheResetCount() {
        let window = LimitWindow(utilization: 87, resetsAt: at(-10))
        let quiet = FiveHourEstimate.make(reading: window, readAt: at(-30), entries: [entry(-20, 80_000)], pctPerToken: 0.0001, now: now)
        #expect(quiet == FiveHourEstimate(percent: 0, resetsAt: nil, tokens: 0, estimated: false))

        let busy = FiveHourEstimate.make(reading: window, readAt: at(-30), entries: [entry(-20, 80_000), entry(-4, 5_000)],
                                         pctPerToken: 0.0001, now: now)
        #expect(busy.estimated)
        #expect(busy.tokens == 5_000)
        #expect(busy.resetsAt == at(-4) + fiveHours)
    }

    @Test func neverReadFallsBackToLocalBlocks() {
        let e = FiveHourEstimate.make(reading: nil, readAt: nil, entries: [entry(-30, 1_000), entry(-10, 2_000)],
                                      pctPerToken: nil, now: now)
        #expect(e.estimated)
        #expect(e.tokens == 3_000)
        #expect(e.percent == nil)
    }

    @Test func outdatedReadingsAreCheckedWithin30Seconds() {
        let c = PollPolicy.Context(isActive: false, dropdownOpen: false, armed: false, usage: 10, outdated: true)
        #expect(PollPolicy.interval(c) == 30)
    }
}
