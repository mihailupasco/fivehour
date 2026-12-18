import Foundation
import Testing
@testable import Core

@Suite struct PollPolicyTests {
    @Test func intervals() {
        typealias C = PollPolicy.Context
        #expect(PollPolicy.interval(C(isActive: true, dropdownOpen: true, armed: false, usage: 10)) == 30)
        #expect(PollPolicy.interval(C(isActive: true, dropdownOpen: false, armed: true, usage: 10)) == 60)
        #expect(PollPolicy.interval(C(isActive: true, dropdownOpen: false, armed: false, usage: 80)) == 60)
        #expect(PollPolicy.interval(C(isActive: true, dropdownOpen: false, armed: false, usage: 79)) == 120)
        #expect(PollPolicy.interval(C(isActive: false, dropdownOpen: true, armed: true, usage: 99)) == 600)
    }

    @Test func backoffDoublesUpToFifteenMinutes() {
        #expect([1, 2, 3, 4, 5, 9].map { PollPolicy.backoff(after: $0, retryAfterHeader: nil) } == [60, 120, 240, 480, 900, 900])
        #expect(PollPolicy.backoff(after: 1, retryAfterHeader: 600) == 600)
    }

    @Test func dueOnlyAfterTheIntervalAndOutsideBackoff() {
        let now = Date()
        #expect(PollPolicy.isDue(lastAttempt: nil, retryAfter: nil, interval: 60, now: now))
        #expect(!PollPolicy.isDue(lastAttempt: now.addingTimeInterval(-30), retryAfter: nil, interval: 60, now: now))
        #expect(PollPolicy.isDue(lastAttempt: now.addingTimeInterval(-60), retryAfter: nil, interval: 60, now: now))
        #expect(!PollPolicy.isDue(lastAttempt: nil, retryAfter: now.addingTimeInterval(5), interval: 60, now: now))
    }
}

@Suite struct AutoSwitchTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func usage(_ five: Double?, _ week: Double?, fiveResets: TimeInterval = 3600, weekResets: TimeInterval = 86400) -> PrimaryUsage {
        PrimaryUsage(fiveHour: five.map { LimitWindow(utilization: $0, resetsAt: now.addingTimeInterval(fiveResets)) },
                     sevenDay: week.map { LimitWindow(utilization: $0, resetsAt: now.addingTimeInterval(weekResets)) })
    }

    func input(active: PrimaryUsage?, estimate: Double? = nil, ahead: Double? = nil,
               _ candidates: [AutoSwitch.Candidate], early: Bool = true, last: Date? = nil) -> AutoSwitch.Input {
        AutoSwitch.Input(active: active, activeFiveHourEstimate: estimate, activeFiveHourInTwoMinutes: ahead,
                         candidates: candidates, threshold: 95, switchEarly: early, lastAutoSwitch: last, now: now)
    }

    @Test func staysBelowTheThreshold() {
        let i = input(active: usage(94, 50), [.init(id: "B", usage: usage(0, 0), dead: false)])
        #expect(AutoSwitch.decide(i) == .stay)
    }

    @Test func switchesToTheAccountWithTheMostRoom() {
        let i = input(active: usage(95, 50), [
            .init(id: "B", usage: usage(10, 60), dead: false),   // room 40
            .init(id: "C", usage: usage(30, 20), dead: false),   // room 70
            .init(id: "D", usage: usage(0, 0), dead: true),
        ])
        #expect(AutoSwitch.decide(i) == .switchTo("C", because: .fiveHour(95)))
    }

    @Test func theWeeklyWindowTriggersToo() {
        let i = input(active: usage(10, 96), [.init(id: "B", usage: usage(0, 0), dead: false)])
        #expect(AutoSwitch.decide(i) == .switchTo("B", because: .weekly(96)))
    }

    @Test func theLocalEstimateCountsBetweenReads() {
        let i = input(active: usage(90, 10), estimate: 95.5, [.init(id: "B", usage: usage(0, 0), dead: false)])
        #expect(AutoSwitch.decide(i) == .switchTo("B", because: .fiveHour(95.5)))
    }

    @Test func switchesEarlyWhenClimbingFast() {
        let i = input(active: usage(90, 10), ahead: 101, [.init(id: "B", usage: usage(0, 0), dead: false)])
        #expect(AutoSwitch.decide(i) == .switchTo("B", because: .climbingFast(90)))
        #expect(AutoSwitch.decide(input(active: usage(90, 10), ahead: 101, [.init(id: "B", usage: usage(0, 0), dead: false)], early: false)) == .stay)
    }

    @Test func aWindowThatResetCountsAsEmpty() {
        let i = input(active: usage(99, 10), [.init(id: "B", usage: usage(99, 10, fiveResets: -60), dead: false)])
        #expect(AutoSwitch.decide(i) == .switchTo("B", because: .fiveHour(99)))
    }

    @Test func noRoomSaysWhenTheFirstAccountFreesUp() {
        let i = input(active: usage(97, 10), [
            .init(id: "B", usage: usage(96, 10, fiveResets: 1800), dead: false),
            .init(id: "C", usage: usage(99, 97, fiveResets: 600, weekResets: 7200), dead: false),   // held by both: frees at 7200
            .init(id: "D", usage: nil, dead: false),
        ])
        #expect(AutoSwitch.decide(i) == .noRoom(because: .fiveHour(97), freesAt: now.addingTimeInterval(1800)))
    }

    @Test func coolsDownAfterASwitch() {
        let i = input(active: usage(99, 10), [.init(id: "B", usage: usage(0, 0), dead: false)], last: now.addingTimeInterval(-120))
        #expect(AutoSwitch.decide(i) == .stay)
    }

    @Test func paceFromRecentTokens() {
        let entries = [TokenEntry(date: now.addingTimeInterval(-60), tokens: 1000),
                       TokenEntry(date: now.addingTimeInterval(-600), tokens: 99999)]   // outside the five minutes
        // 1000 tokens in 5 min at 0.005 %/token = 1 %/min → +2 in two minutes.
        #expect(AutoSwitch.fiveHourInTwoMinutes(current: 90, entries: entries, pctPerToken: 0.005, now: now) == 92)
    }
}

@Suite struct AccountDialogTests {
    @Test func setsAndClearsTheVariableKeepingEverythingElse() throws {
        let f = try Fixture()
        let url = AccountDialog.settingsURL(f.paths)
        try #"{"model": "opus", "env": {"FOO": "1"}}"#.write(to: url, atomically: true, encoding: .utf8)
        #expect(!AccountDialog.isOff(f.paths))
        try AccountDialog.set(off: true, f.paths)
        #expect(AccountDialog.isOff(f.paths))
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(json["model"] as? String == "opus")
        #expect((json["env"] as? [String: String])?["FOO"] == "1")
        try AccountDialog.set(off: false, f.paths)
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(json["env"] as? [String: String] == ["FOO": "1"])
    }

    @Test func createsTheFileAndLeavesAnUnreadableOneAlone() throws {
        let f = try Fixture()
        try AccountDialog.set(off: true, f.paths)
        #expect(AccountDialog.isOff(f.paths))
        try "{ // comment\n}".write(to: AccountDialog.settingsURL(f.paths), atomically: true, encoding: .utf8)
        #expect(throws: AccountDialog.Failure.self) { try AccountDialog.set(off: true, f.paths) }
    }
}
