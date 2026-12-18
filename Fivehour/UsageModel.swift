import Foundation

// MARK: - Types

struct LimitDisplay {
    var percent: Double?
    var resetsAt: Date?
    var tokens: Int?
}

/// The claude.ai account Claude Code is signed in to, from `~/.claude.json`.
struct Account: Equatable {
    let id: String
    let email: String?
}

enum UsageError: Error {
    case notLoggedIn, expired, signInAgain, offline, rateLimited(TimeInterval?), http(Int), badResponse

    var message: String {
        switch self {
        case .notLoggedIn: return "Not signed in to Claude Code"
        case .expired: return "Login expired. Run claude to renew"
        case .signInAgain: return "Login expired for good: sign in again"
        case .offline: return "Offline"
        case .rateLimited: return "Usage API busy"
        case .http(let code): return "Usage API error \(code)"
        case .badResponse: return "Unexpected response from usage API"
        }
    }

    /// Errors the user has to act on; shown even when the cached numbers are fresh.
    var needsUser: Bool {
        switch self {
        case .notLoggedIn, .expired, .signInAgain: return true
        default: return false
        }
    }
}

let home = FileManager.default.homeDirectoryForCurrentUser

// MARK: - Usage API (runs off the main thread)

/// Whose token a `UsageAPI` uses: the live login (the active account, owned by Claude Code) or an
/// account's saved login (renewed by the app when needed).
enum LoginSource: Equatable {
    case live
    case saved(String)
}

/// The User-Agent Claude Code sends, with its version from `~/.claude.json`.
enum UserAgent {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = "claude-code/2.1.345"
    static var value: String {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The endpoint behind Claude Code's /usage, called the way Claude Code calls it, for one account.
actor UsageAPI {
    let source: LoginSource
    private let service: AccountService

    init(source: LoginSource, service: AccountService) {
        self.source = source
        self.service = service
    }

    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage?skip_spend=1")!
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    /// Live login only: re-read from the Keychain at least this often, so a token Claude Code
    /// renewed or replaced is picked up without waiting for the old one to expire.
    private let tokenMaxAge: TimeInterval = 300
    private var token: (value: String, expiresAt: Date, readAt: Date)?

    private var configModified: Date?
    private var account: Account?

    func forgetToken() { token = nil }

    /// The account Claude Code is signed in to, from `~/.claude.json`. Parsed again only when the
    /// file's modification date changes, so calling this every tick costs one `stat`.
    func currentAccount(force: Bool = false) -> Account? {
        let url = service.live.paths.configJSON
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard force || modified != configModified else { return account }
        // Claude Code rewrites this file often; a half-written copy fails to parse, and is
        // retried on the next call because configModified isn't updated.
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return account }
        configModified = modified
        if let version = json["lastReleaseNotesSeen"] as? String, !version.isEmpty {
            UserAgent.value = "claude-code/\(version)"
        }
        account = OAuthAccount(json: json["oauthAccount"]).map { Account(id: $0.id, email: $0.email) }
        return account
    }

    func fetch() async throws -> PrimaryUsage {
        let current = try await bearer(forceNew: false)
        var (data, status, retryAfter) = try await request(current)
        if status == 401 || status == 403 {
            // Live: Claude Code may have renewed the token since we read it. Saved: renew it now.
            let fresh = try await bearer(forceNew: true)
            guard fresh != current else { throw UsageError.expired }
            (data, status, retryAfter) = try await request(fresh)
            if status == 401 || status == 403 { throw UsageError.expired }
        }
        if status == 429 { throw UsageError.rateLimited(retryAfter) }
        guard status == 200 else { throw UsageError.http(status) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageError.badResponse
        }
        let usage = PrimaryUsage(fiveHour: Self.window(json["five_hour"]), sevenDay: Self.window(json["seven_day"]))
        guard usage.fiveHour != nil || usage.sevenDay != nil else { throw UsageError.badResponse }
        return usage
    }

    private func bearer(forceNew: Bool) async throws -> String {
        switch source {
        case .live:
            let now = Date()
            if !forceNew, let t = token, t.expiresAt > now.addingTimeInterval(30), now.timeIntervalSince(t.readAt) < tokenMaxAge {
                return t.value
            }
            let service = self.service
            let read: Login?
            do { read = try await service.run { try service.live.readLogin() } } catch { read = nil }
            guard let login = read else { throw UsageError.notLoggedIn }
            token = (login.accessToken, login.expiresAt ?? .distantFuture, now)
            guard !login.isExpired(at: now) else { throw UsageError.expired }
            return login.accessToken
        case .saved(let id):
            do {
                return try await service.validLogin(id, forceRenewal: forceNew).accessToken
            } catch let error as AccountError {
                switch error {
                case .dead, .noSavedLogin: throw UsageError.signInAgain
                case .renewalFailed: throw UsageError.offline
                default: throw UsageError.badResponse
                }
            }
        }
    }

    private func request(_ bearer: String) async throws -> (Data, Int, TimeInterval?) {
        var req = URLRequest(url: usageURL)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(UserAgent.value, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw UsageError.badResponse }
            // The endpoint often sends "Retry-After: 0" with a 429; treat that as "unknown".
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil }
            return (data, http.statusCode, retryAfter)
        } catch is URLError {
            throw UsageError.offline
        }
    }

    private static func window(_ any: Any?) -> LimitWindow? {
        guard let d = any as? [String: Any] else { return nil }
        return LimitWindow(utilization: (d["utilization"] as? NSNumber)?.doubleValue,
                           resetsAt: (d["resets_at"] as? String).flatMap(parseISODate))
    }
}

// MARK: - Local logs (runs off the main thread, separately from the API)

/// Incremental scan of ~/.claude/projects/**/*.jsonl. Account 2's `projects` is a symlink to the
/// same folder, so this sees both accounts; the model splits them by the switch log.
actor LocalLogs {
    private let projectsRoot = home.appendingPathComponent(".claude/projects")
    private let horizon: TimeInterval = 30 * 3600
    private var offsets: [URL: UInt64] = [:]
    private var entries: [String: TokenEntry] = [:]   // keyed by message id + request id to drop streaming duplicates
    private static let usageMarker = Data("\"usage\"".utf8)

    func scan() -> [TokenEntry] {
        let cutoff = Date().addingTimeInterval(-horizon)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        if let files = FileManager.default.enumerator(at: projectsRoot, includingPropertiesForKeys: Array(keys)) {
            for case let url as URL in files where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: keys),
                      let modified = values.contentModificationDate, modified > cutoff,
                      let size = values.fileSize.map(UInt64.init) else { continue }
                var offset = offsets[url] ?? 0
                if size < offset { offset = 0 }
                if size > offset { offsets[url] = read(url, from: offset, cutoff: cutoff) }
            }
        }
        entries = entries.filter { $0.value.date > cutoff }
        return entries.values.sorted { $0.date < $1.date }
    }

    /// Parses complete lines appended since `offset`; returns the new offset.
    private func read(_ url: URL, from offset: UInt64, cutoff: Date) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd(),
              let lastNewline = data.lastIndex(of: 0x0A) else { return offset }
        for line in data[..<lastNewline].split(separator: 0x0A) where line.range(of: Self.usageMarker) != nil {
            parse(line, cutoff: cutoff)
        }
        return offset + UInt64(lastNewline - data.startIndex + 1)
    }

    private func parse(_ line: Data, cutoff: Date) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let date = (obj["timestamp"] as? String).flatMap(parseISODate), date > cutoff
        else { return }
        let n = { (key: String) in (usage[key] as? NSNumber)?.intValue ?? 0 }
        let tokens = n("input_tokens") + n("output_tokens") + n("cache_creation_input_tokens")
        let key = "\(message["id"] as? String ?? "")|\(obj["requestId"] as? String ?? obj["uuid"] as? String ?? "")"
        entries[key] = TokenEntry(date: date, tokens: tokens)
    }
}

// MARK: - Model

@MainActor
final class UsageModel: ObservableObject {
    enum RefreshKind {
        /// Scheduler tick: calls the API for the accounts that are due.
        case auto
        /// After the active account changed: fetches it now.
        case switched
        /// Refresh: calls the API for the active account now, even during a 429 backoff.
        case manual
        /// Hard Refresh: also drops the active account's cached numbers, calibration, backoff and token.
        case hard
    }

    /// One account's numbers and fetch state.
    struct AccountUsage {
        var usage: PrimaryUsage?
        var fetchedAt: Date?
        var lastAttempt: Date?
        var retryAfter: Date?
        var consecutive429 = 0
        var error: UsageError?
        /// A Refresh the user asked for failed: say so even if the numbers are fresh.
        var manualFailed = false
        var fetching = false
    }

    @Published private(set) var now = Date()
    @Published private(set) var entries: [TokenEntry] = []
    @Published private(set) var account: Account?

    /// Every account the app knows, in the user's order, and which one Claude Code uses.
    @Published private(set) var accounts: [SavedAccount] = []
    @Published private(set) var activeID: String?
    @Published private(set) var usage: [String: AccountUsage] = [:]
    /// Shown at the top of the dropdown, until the dropdown closes.
    @Published private(set) var notice: String?
    @Published private(set) var signingIn = false
    private var currentSignIn: SignIn?
    private var signInTask: Task<Void, Never>?
    /// Auto-switch will switch when the threshold or the early trigger is reached.
    @Published private(set) var armed: Bool
    /// Claude Code's "This session belongs to another account" prompt is off.
    @Published private(set) var accountDialogOff = false

    let prefs = Preferences()
    let service = AccountService.standard()
    private let liveAPI: UsageAPI
    private var savedAPIs: [String: UsageAPI] = [:]
    private let logs = LocalLogs()
    private let defaults = UserDefaults.standard
    private var switchLog: SwitchLog
    private var allEntries: [TokenEntry] = []    // every account's; `entries` is the active one's share
    private var pctPerToken: Double?             // the active account's calibration for interpolation and the estimate
    /// The active account was read: calibrate once the local logs are scanned up to that moment.
    private var calibrationPending = false
    private var ticking = false
    private var lastBackUp = Date.distantPast
    private var lastScan = Date.distantPast
    private var lastAutoSwitch: Date?
    private var noRoomNotified = false
    private var knownDead: Set<String> = []
    private var isOpen = false

    private let openTick: UInt64 = 5             // countdown, local logs and due checks while the dropdown is open
    private let backgroundTick: UInt64 = 15
    private let backgroundScan: TimeInterval = 30
    /// How often the live login is checked for a renewal or a /login made inside Claude Code.
    private let backUpInterval: TimeInterval = 120

    static let shared = UsageModel()

    /// Fixed made-up numbers and no I/O: for SwiftUI previews and `scripts/screenshots.sh`.
    init(demo: Demo) {
        switchLog = SwitchLog(entries: [])
        liveAPI = UsageAPI(source: .live, service: service)
        armed = demo.armed
        accountDialogOff = true
        now = demo.now
        accounts = demo.accounts.map(\.saved)
        activeID = demo.accounts.first?.saved.id
        account = demo.accounts.first.map { Account(id: $0.saved.id, email: $0.saved.email) }
        entries = demo.entries
        pctPerToken = demo.pctPerToken
        for account in demo.accounts {
            var state = AccountUsage()
            state.usage = account.usage
            state.fetchedAt = demo.now.addingTimeInterval(-20)
            usage[account.saved.id] = state
        }
    }

    private init() {
        switchLog = SwitchLog()
        liveAPI = UsageAPI(source: .live, service: service)
        armed = UserDefaults.standard.bool(forKey: "autoswitch.armed")
        lastAutoSwitch = UserDefaults.standard.object(forKey: "autoswitch.last") as? Date
        accountDialogOff = AccountDialog.isOff(service.live.paths)
        // Show the last known account's numbers at once; the first tick confirms it.
        activeID = defaults.string(forKey: "activeID")
        if let id = activeID { usage[id] = loadUsage(id); loadCalibration(id) }
        Task { [weak self] in
            await self?.reloadAccounts()
            self?.resumeSignIns()
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(nanoseconds: (self.isOpen ? self.openTick : self.backgroundTick) * 1_000_000_000)
            }
        }
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if open {
            // Other accounts' numbers older than 5 minutes are fetched now.
            for account in accounts where account.id != activeID {
                if let fetchedAt = usage[account.id]?.fetchedAt, now.timeIntervalSince(fetchedAt) < PollPolicy.otherFreshOnOpen { continue }
                usage[account.id, default: loadUsage(account.id)].lastAttempt = nil
            }
            Task { await refresh() }
        } else {
            notice = nil
        }
    }

    func name(_ id: String?) -> String {
        guard let id else { return "–" }
        return accounts.first { $0.id == id }?.name ?? (account?.id == id ? account?.email : nil) ?? "Account"
    }

    var otherAccounts: [SavedAccount] { accounts.filter { $0.id != activeID } }

    private func reloadAccounts() async {
        let snapshot = await service.snapshot()
        if snapshot.accounts != accounts { accounts = snapshot.accounts }
        for account in accounts where usage[account.id] == nil { usage[account.id] = loadUsage(account.id) }
        // A login that just died: one notification.
        for account in accounts where account.dead && !knownDead.contains(account.id) {
            knownDead.insert(account.id)
            notify("\(account.name): sign in again", "Its login stopped working, so auto-switch skips it. Right-click Fivehour → Settings → Accounts.")
        }
        knownDead = knownDead.filter { id in accounts.contains { $0.id == id && $0.dead } }
    }

    // MARK: Switching

    /// Makes `id` the account Claude Code uses: open sessions follow within Claude Code's ~30 s Keychain cache.
    @discardableResult
    func switchTo(_ id: String, auto: Bool = false) async -> Bool {
        guard id != activeID else { return true }
        do {
            try await service.switchTo(id)
        } catch {
            let reason = (error as? AccountError)?.message ?? error.localizedDescription
            notice = "Couldn't switch to \(name(id)): \(reason)."
            if auto { notify("Couldn't switch to \(name(id))", reason) }
            await reloadAccounts()
            return false
        }
        await liveAPI.forgetToken()
        await reloadAccounts()
        activeChanged(to: id, external: false)
        notice = accountDialogOff
            ? "Switched to \(name(id)). Open Claude Code sessions continue on it within about 30 seconds."
            : "Switched to \(name(id)). Open Claude Code sessions follow within about 30 seconds and ask before they continue."
        Task { await refresh(.switched) }
        return true
    }

    /// The active account changed: by a switch here, or by a login made in Claude Code.
    private func activeChanged(to id: String, external: Bool) {
        guard id != activeID else { return }
        switchLog.record(id)
        activeID = id
        defaults.set(id, forKey: "activeID")
        if usage[id] == nil { usage[id] = loadUsage(id) }
        usage[id]?.error = nil
        usage[id]?.manualFailed = false
        loadCalibration(id)
        entries = allEntries.filter { switchLog.id(at: $0.date) == id }
        noRoomNotified = false
        if external { notice = "Claude Code is now signed in to \(name(id))." }
    }

    // MARK: Auto-switch

    func setArmed(_ on: Bool) {
        guard on != armed else { return }
        armed = on
        defaults.set(on, forKey: "autoswitch.armed")
        noRoomNotified = false
        guard on else { return }
        // An unattended switch must not stop the task it exists for (docs/adr/0003).
        if !accountDialogOff { setAccountDialogOff(true) }
        if prefs.notifications { Notifier.requestPermission() }
        if otherAccounts.filter({ !$0.dead }).isEmpty {
            notice = "Auto-switch is on, but there is no other account to switch to: add one first."
        }
    }

    func setAccountDialogOff(_ off: Bool) {
        do {
            try AccountDialog.set(off: off, service.live.paths)
            accountDialogOff = off
            if off { notice = "Open Claude Code sessions now continue after a switch (from their next start)." }
        } catch {
            notice = "Couldn't change ~/.claude/settings.json (is it plain JSON?): add \"env\": {\"\(AccountDialog.variable)\": \"1\"} by hand."
        }
    }

    private func autoSwitchIfNeeded() async {
        guard armed, let activeID, usage[activeID]?.usage != nil else { return }
        let current = fiveHour.percent
        let input = AutoSwitch.Input(
            active: primary,
            activeFiveHourEstimate: isEstimated ? nil : current,
            activeFiveHourInTwoMinutes: AutoSwitch.fiveHourInTwoMinutes(current: current, entries: entries, pctPerToken: pctPerToken, now: now),
            candidates: otherAccounts.map { AutoSwitch.Candidate(id: $0.id, usage: usage[$0.id]?.usage, dead: $0.dead) },
            threshold: prefs.threshold, switchEarly: prefs.switchEarly, lastAutoSwitch: lastAutoSwitch, now: now)
        switch AutoSwitch.decide(input) {
        case .stay:
            noRoomNotified = false
        case let .switchTo(target, reason):
            let from = name(activeID)
            lastAutoSwitch = Date()
            defaults.set(lastAutoSwitch, forKey: "autoswitch.last")
            guard await switchTo(target, auto: true) else { return }
            let room = usage[target]?.usage.map { u in
                "5h \(Int((u.fiveHour?.percent(at: now) ?? 0).rounded()))% · week \(Int((u.sevenDay?.percent(at: now) ?? 0).rounded()))%"
            }
            notify("Switched to \(name(target))" + (room.map { " (\($0))" } ?? ""), "\(from): \(reason.text).")
            notice = "Auto-switched to \(name(target)): \(from)'s \(reason.text)."
            if prefs.mode == .onRequest { setArmed(false) }
        case let .noRoom(reason, freesAt):
            guard !noRoomNotified else { return }
            noRoomNotified = true
            let when = freesAt.map { "The first one frees up at \(Format.time($0))" } ?? "None has fresh numbers yet"
            notify("No account has room", "\(name(activeID)): \(reason.text). \(when); auto-switch stays on and switches then.")
        }
    }

    private func notify(_ title: String, _ body: String) {
        guard prefs.notifications else { return }
        Notifier.send(title: title, body: body)
    }

    // MARK: Accounts

    func rename(_ id: String, to name: String) { Task { try? await service.rename(id, to: name); await reloadAccounts() } }
    func move(_ id: String, by offset: Int) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        Task { try? await service.move(id, to: index + offset); await reloadAccounts() }
    }
    func remove(_ id: String) {
        Task {
            do { try await service.remove(id) } catch { notice = "Couldn't remove \(name(id)): \((error as? AccountError)?.message ?? error.localizedDescription)." }
            usage[id] = nil
            for key in ["primary", "fetchedAt", "pctPerToken", "retryAfter"] { defaults.removeObject(forKey: self.key(key, id)) }
            await reloadAccounts()
        }
    }

    /// "Add account…" and "Sign in again": Terminal runs `claude auth login` against a temporary
    /// folder; once Claude Code stored the login there, it is saved and the folder deleted.
    func signIn() {
        guard !signingIn else { return }
        let signIn: SignIn
        do {
            signIn = try SignIn.make(keychain: service.store.keychain)
            try SignInTerminal.open(signIn)
        } catch {
            notice = "Couldn't open Terminal: \(error.localizedDescription)"
            return
        }
        notice = "Opened Terminal: sign in in the browser. The account is added here when you're done."
        watch(signIn)
    }

    /// Sign-ins started before the app quit: the newest is picked up again, the rest removed.
    private func resumeSignIns() {
        var leftovers = SignIn.leftovers(keychain: service.store.keychain)
            .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        guard let newest = leftovers.popLast() else { return }
        leftovers.forEach { $0.cleanUp() }
        watch(newest)
    }

    /// Cancel: stops waiting, ends `claude auth login` in Terminal, removes the temporary folder.
    func cancelSignIn() {
        guard let signIn = currentSignIn else { return }
        signInTask?.cancel()
        signIn.stopTerminal()
        endSignIn(signIn, notice: "Sign-in cancelled.")
    }

    private func endSignIn(_ signIn: SignIn, notice text: String?) {
        guard currentSignIn?.folder == signIn.folder else { return }
        signIn.cleanUp()
        currentSignIn = nil
        signInTask = nil
        signingIn = false
        if let text { notice = text }
    }

    /// Waits for Claude Code to store the login, until the Terminal window closes, Cancel, or 5 minutes.
    private func watch(_ signIn: SignIn) {
        currentSignIn = signIn
        signingIn = true
        signInTask = Task { [weak self] in
            let deadline = (signIn.startedAt ?? Date()).addingTimeInterval(SignIn.giveUpAfter)
            var closed = false
            while !Task.isCancelled, Date() < deadline {
                guard let self else { return }
                let service = self.service
                // Read before the window check: a sign-in that just finished also ends its shell.
                let gone = signIn.terminalGone
                let found: (login: Login, account: OAuthAccount)?
                do { found = try await service.run { signIn.result() } } catch { found = nil }
                if Task.isCancelled { return }
                if let result = found {
                    do {
                        try await service.adoptSignIn(login: result.login, account: result.account)
                        await self.reloadAccounts()
                        self.usage[result.account.id]?.error = nil
                        self.usage[result.account.id]?.lastAttempt = nil   // fetch its numbers now
                        if result.account.id == self.activeID { await self.liveAPI.forgetToken() }
                        self.endSignIn(signIn, notice: "Added \(self.name(result.account.id)) (\(result.account.email ?? "signed in")).")
                    } catch {
                        self.endSignIn(signIn, notice: "Couldn't save the login: \((error as? AccountError)?.message ?? error.localizedDescription).")
                    }
                    return
                }
                if gone { closed = true; break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            if !closed { signIn.stopTerminal() }
            self.endSignIn(signIn, notice: closed ? "Sign-in stopped: the Terminal window was closed." : "Sign-in timed out after 5 minutes.")
        }
    }

    private func key(_ name: String, _ id: String) -> String { "\(name).\(id)" }

    // MARK: Refresh

    /// One scheduler tick: who is active, the local logs, every account that is due (docs/design.md,
    /// "Usage checks"), then auto-switch.
    func refresh(_ kind: RefreshKind = .auto) async {
        if kind != .auto {
            while ticking { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        guard !ticking else { now = Date(); return }
        ticking = true
        defer { ticking = false }

        if kind == .manual || kind == .hard { await liveAPI.forgetToken() }
        if kind == .hard, let id = activeID { resetUsage(id) }

        // Who Claude Code is signed in to: one `stat` per tick unless ~/.claude.json changed.
        let current = await liveAPI.currentAccount(force: kind == .hard)
        var fetchActiveNow = kind != .auto
        if let current, current.id != activeID {
            activeChanged(to: current.id, external: activeID != nil)
            fetchActiveNow = true
        }
        if current != account { account = current }

        // Keep the saved copy of the active login current, and add an account logged in inside Claude Code.
        if kind != .auto || Date().timeIntervalSince(lastBackUp) >= backUpInterval {
            lastBackUp = Date()
            if await service.backUpLiveLogin() != nil { await reloadAccounts() }
        }

        // Local logs and the API run concurrently; the logs don't wait for the network. A check of
        // the active account always comes with a scan, so calibration sees the same tokens the server did.
        let fetchActive = activeID.map { fetchActiveNow || isDue($0) } ?? false
        let scanDue = fetchActive || isOpen || kind != .auto || Date().timeIntervalSince(lastScan) >= backgroundScan
        async let scanned: [TokenEntry]? = scanDue ? logs.scan() : nil

        // Other accounts: in the background, each on its own.
        for account in otherAccounts where !account.dead && isDue(account.id) {
            usage[account.id, default: loadUsage(account.id)].fetching = true   // not picked again by the next tick
            Task { await fetch(account.id, manual: false) }
        }
        if let id = activeID, fetchActive {
            await fetch(id, manual: kind == .manual || kind == .hard)
        } else if activeID == nil {
            usage["none", default: AccountUsage()].error = .notLoggedIn
        }

        if let scanned = await scanned {
            lastScan = Date()
            allEntries = scanned
            entries = allEntries.filter { (switchLog.id(at: $0.date) ?? activeID) == activeID }
        }
        if calibrationPending, let id = activeID, let fetched = usage[id]?.usage {
            calibrationPending = false
            calibrate(fetched, id)
        }
        now = Date()
        await autoSwitchIfNeeded()
    }

    private func isDue(_ id: String) -> Bool {
        let state = usage[id] ?? AccountUsage()
        guard !state.fetching else { return false }
        let now = Date()
        // A window reset since the last reading, or the active account's 5-hour window started
        // since the server said none was running: the reading is out of date, check again soon.
        let outdated = state.usage.map { u in
            u.fiveHour?.hasReset(at: now) == true || u.sevenDay?.hasReset(at: now) == true
                || (id == activeID && fiveHourEstimate.estimated)
        } ?? false
        let context = PollPolicy.Context(isActive: id == activeID, dropdownOpen: isOpen, armed: armed,
                                         usage: state.usage.map { max($0.fiveHour?.percent(at: now) ?? 0, $0.sevenDay?.percent(at: now) ?? 0) },
                                         outdated: outdated)
        return PollPolicy.isDue(lastAttempt: state.lastAttempt, retryAfter: state.retryAfter, interval: PollPolicy.interval(context), now: Date())
    }

    private func fetch(_ id: String, manual: Bool) async {
        let wasActive = id == activeID
        let api: UsageAPI
        if wasActive {
            api = liveAPI
        } else {
            api = savedAPIs[id] ?? UsageAPI(source: .saved(id), service: service)
            savedAPIs[id] = api
        }
        usage[id, default: loadUsage(id)].fetching = true
        usage[id]?.lastAttempt = Date()
        let result = await Self.attempt(api)
        usage[id]?.fetching = false
        // The live login changed hands meanwhile: the answer may be the other account's.
        guard wasActive == (id == activeID) else { return }
        var state = usage[id] ?? AccountUsage()
        switch result {
        case .success(let fetched):
            state.usage = fetched
            state.fetchedAt = Date()
            state.error = nil
            state.manualFailed = false
            state.consecutive429 = 0
            state.retryAfter = nil
            defaults.set(try? JSONEncoder().encode(fetched), forKey: key("primary", id))
            defaults.set(state.fetchedAt, forKey: key("fetchedAt", id))
            defaults.removeObject(forKey: key("retryAfter", id))
            if wasActive { calibrationPending = true }
        case .failure(let error):
            let error = error as? UsageError ?? .badResponse
            state.error = error
            state.manualFailed = manual
            if case .rateLimited(let header) = error {
                state.consecutive429 += 1
                state.retryAfter = Date().addingTimeInterval(PollPolicy.backoff(after: state.consecutive429, retryAfterHeader: header))
                defaults.set(state.retryAfter, forKey: key("retryAfter", id))
            }
            if case .signInAgain = error { await reloadAccounts() }
        }
        usage[id] = state
        now = Date()
    }

    private nonisolated static func attempt(_ api: UsageAPI) async -> Result<PrimaryUsage, Error> {
        do { return .success(try await api.fetch()) } catch { return .failure(error) }
    }

    /// An account's cached numbers and backoff, as saved by earlier runs.
    private func loadUsage(_ id: String) -> AccountUsage {
        var state = AccountUsage()
        state.usage = defaults.data(forKey: key("primary", id)).flatMap { try? JSONDecoder().decode(PrimaryUsage.self, from: $0) }
        state.fetchedAt = defaults.object(forKey: key("fetchedAt", id)) as? Date
        // Respect the API's pacing across relaunches too.
        state.lastAttempt = state.fetchedAt
        state.retryAfter = defaults.object(forKey: key("retryAfter", id)) as? Date
        return state
    }

    private func loadCalibration(_ id: String) {
        pctPerToken = defaults.object(forKey: key("pctPerToken", id)) as? Double
        calibrationPending = false
    }

    /// Hard Refresh: nothing from before is kept for this account.
    private func resetUsage(_ id: String) {
        usage[id] = AccountUsage()
        calibrationPending = false
        pctPerToken = nil
        for name in ["primary", "fetchedAt", "pctPerToken", "retryAfter"] { defaults.removeObject(forKey: key(name, id)) }
    }

    /// Percent per logged token, from a reading of a running 5-hour window and the tokens logged in it.
    private func calibrate(_ fetched: PrimaryUsage, _ id: String) {
        guard let window = fetched.fiveHour, let reset = window.resetsAt else { return }
        let tokens = tokens(since: reset - fiveHours)
        if let pct = window.utilization, pct >= 2, tokens > 0 { pctPerToken = pct / Double(tokens) }
        defaults.set(pctPerToken, forKey: key("pctPerToken", id))
    }

    private func tokens(since date: Date) -> Int {
        entries.reduce(0) { $1.date >= date ? $0 + $1.tokens : $0 }
    }

    // MARK: Display

    private var active: AccountUsage { activeID.flatMap { usage[$0] } ?? usage["none"] ?? AccountUsage() }
    var primary: PrimaryUsage? { active.usage }
    var fetchedAt: Date? { active.fetchedAt }
    var lastError: UsageError? { active.error }
    var isFetching: Bool { active.fetching }
    private var manualFailed: Bool { active.manualFailed }
    private var retryAfter: Date { active.retryAfter ?? .distantPast }
    private let staleAfter = PollPolicy.staleAfter

    /// The 5-hour window from the last reading and the tokens logged since (`FiveHourEstimate`).
    private var fiveHourEstimate: FiveHourEstimate {
        // A reading without a 5-hour window says none is running.
        let reading = fetchedAt == nil ? nil : primary.map { $0.fiveHour ?? LimitWindow(utilization: 0, resetsAt: nil) }
        return FiveHourEstimate.make(reading: reading, readAt: fetchedAt, entries: entries, pctPerToken: pctPerToken, now: now)
    }

    /// The 5-hour number isn't the server's: its reading is older than `staleAfter`, or the window
    /// started or reset since (until the check that follows within 30 s).
    var isEstimated: Bool {
        guard let fetchedAt, primary != nil else { return true }
        return now.timeIntervalSince(fetchedAt) > staleAfter || fiveHourEstimate.estimated
    }

    var weeklyEstimated: Bool {
        guard let fetchedAt, let window = primary?.sevenDay else { return true }
        return now.timeIntervalSince(fetchedAt) > staleAfter || window.hasReset(at: now)
    }

    var fiveHour: LimitDisplay {
        let e = fiveHourEstimate
        return LimitDisplay(percent: e.percent, resetsAt: e.resetsAt, tokens: e.tokens)
    }

    /// The weekly reading; back at 0 once it has reset, until the next check.
    var weekly: LimitDisplay {
        guard let window = primary?.sevenDay else { return LimitDisplay() }
        return LimitDisplay(percent: window.percent(at: now), resetsAt: window.resetsAt.flatMap { $0 > now ? $0 : nil })
    }

    /// Footer of the dropdown. A failed background call is only mentioned once the numbers
    /// are stale; until then the cached and interpolated values are good enough.
    var statusLine: String {
        var error = lastError.map { e -> String in
            if case .rateLimited = e, retryAfter > now {
                return "\(e.message), retrying in \(Format.countdown(to: retryAfter, from: now))"
            }
            return e.message
        }
        guard let fetchedAt, primary != nil else {
            if isFetching { return "Updating…" }
            return error ?? "Estimated from local logs"
        }
        let age = now.timeIntervalSince(fetchedAt)
        if let e = lastError, !e.needsUser, !manualFailed, age <= staleAfter { error = nil }
        if isFetching { return "Updating…" }
        let updated = "Updated \(Format.ago(fetchedAt, now: now))"
        return error.map { "\(updated) · \($0)" } ?? updated
    }

    /// `47% · 57m`, the same for every account; `47% ⇄ 57m` while auto-switch is armed.
    var menuTitle: String {
        let five = fiveHour
        let mark = isEstimated ? "~" : ""
        var parts: [String] = []
        if let pct = five.percent { parts.append("\(mark)\(Int(pct.rounded()))%") }
        else if let tokens = five.tokens, tokens > 0 { parts.append(mark + Format.tokens(tokens)) }
        if let reset = five.resetsAt { parts.append(Format.countdown(to: reset, from: now)) }
        if parts.isEmpty { return armed ? "⇄ –%" : "–%" }
        if parts.count == 1 { return armed ? "\(parts[0]) ⇄" : parts[0] }
        return parts.joined(separator: armed ? " ⇄ " : " · ")
    }

    /// Another account's two windows as of now, for its row in the dropdown.
    func windows(for id: String) -> (five: LimitWindow?, week: LimitWindow?) {
        let u = usage[id]?.usage
        return (u?.fiveHour, u?.sevenDay)
    }

    /// What an account's row says instead of numbers, if anything: an error or "Updating…".
    func rowStatus(for id: String) -> String? {
        if accounts.first(where: { $0.id == id })?.dead == true { return UsageError.signInAgain.message }
        let state = usage[id]
        if let error = state?.error, error.needsUser || state?.usage == nil { return error.message }
        if state?.usage == nil { return state?.fetching == true ? "Updating…" : "No numbers yet" }
        return nil
    }
}

// MARK: - Formatting

enum Format {
    private static func formatter(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }
    private static let timeFormatter = formatter("jmm")
    private static let dayTimeFormatter = formatter("EEEjmm")

    /// "3:40pm" (or "15:40" with a 24-hour clock).
    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date).replacingOccurrences(of: " am", with: "am").replacingOccurrences(of: " pm", with: "pm")
    }

    static func dayTime(_ date: Date) -> String {
        dayTimeFormatter.string(from: date).replacingOccurrences(of: " am", with: "am").replacingOccurrences(of: " pm", with: "pm")
    }

    static func countdown(to date: Date, from now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return m > 0 ? "\(m)m" : "<1m"
    }

    /// "just now", "4m ago", "1h 5m ago".
    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        return "\(minutes / 60)h \(minutes % 60)m ago"
    }

    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000...: return String(format: "%.2fM", Double(n) / 1_000_000)
        case 10_000...: return "\(n / 1000)K"
        case 1000...: return String(format: "%.1fK", Double(n) / 1000)
        default: return "\(n)"
        }
    }
}
