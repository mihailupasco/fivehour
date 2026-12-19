import SwiftUI

/// The dropdown: the active account in full, the other accounts as rows, auto-switch and the buttons.
struct DropdownView: View {
    @ObservedObject var model: UsageModel
    var openSettings: () -> Void = {}

    var body: some View {
        let five = model.fiveHour
        let week = model.weekly
        VStack(alignment: .leading, spacing: 16) {
            if let notice = model.notice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top) {
                if model.activeID != nil, model.accounts.count > 1 {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.name(model.activeID)).font(.system(size: 13, weight: .semibold))
                        if let email = model.account?.email {
                            Text(email).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                Button { Task { await model.refresh(.manual) } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(model.isFetching)
                .help("Refresh now (⌘R)")
            }
            LimitRow(title: "5-hour window",
                     percent: five.percent,
                     estimated: model.isEstimated,
                     leading: five.tokens.map { "\(Format.tokens($0)) tokens" } ?? "",
                     trailing: five.resetsAt.map { "resets in \(Format.countdown(to: $0, from: model.now))" } ?? "not started")
                .help(five.resetsAt.map { "Resets at \(Format.time($0))" } ?? "")
            LimitRow(title: "Weekly limit",
                     percent: week.percent,
                     estimated: model.weeklyEstimated,
                     leading: week.resetsAt.map(Format.dayTime) ?? "",
                     trailing: week.resetsAt.map { "resets in \(Format.countdown(to: $0, from: model.now))" } ?? "")
            HStack(spacing: 6) {
                if model.isFetching {
                    ProgressView().controlSize(.mini)
                }
                Text(model.statusLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(height: 14)

            if !model.otherAccounts.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.otherAccounts) { account in
                        AccountRow(model: model, account: account)
                    }
                }
                .padding(.horizontal, -6)
            }

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { model.armed }, set: { model.setArmed($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Auto-switch").font(.system(size: 13))
                        Text(autoSwitchHint).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                HStack {
                    if model.signingIn {
                        Text("Waiting for sign-in").foregroundStyle(.secondary)
                        Button("Cancel") { model.cancelSignIn() }
                    } else {
                        Button("Add account") { model.signIn() }
                    }
                    Spacer()
                    Button("Settings", action: openSettings)
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
        .padding(18)
        .frame(width: 280)
    }

    private var autoSwitchHint: String {
        let at = "At \(Int(model.prefs.threshold))%\(model.prefs.switchEarly ? " or when climbing fast" : "")"
        return model.prefs.mode == .onRequest ? "\(at), once" : "\(at), always on"
    }
}

/// Another account: click to switch to it.
struct AccountRow: View {
    @ObservedObject var model: UsageModel
    let account: SavedAccount
    @ViewState private var hovering = false

    var body: some View {
        Button {
            if account.dead { model.signIn() } else { Task { await model.switchTo(account.id) } }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(account.name).font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(account.dead ? "Sign in again" : "Switch")
                        .font(.system(size: 11))
                        .foregroundStyle(account.dead ? Color.orange : Color.accentColor)
                        .opacity(hovering || account.dead ? 1 : 0)
                }
                if let status = model.rowStatus(for: account.id) {
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    let windows = model.windows(for: account.id)
                    HStack(spacing: 12) {
                        MiniWindow(label: "5h", window: windows.five, now: model.now)
                        MiniWindow(label: "week", window: windows.week, now: model.now)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(account.dead ? "Its login stopped working: sign in again." : "Switch Claude Code to \(account.email ?? account.name). Open sessions follow within about 30 seconds.")
    }
}

/// "5h ▬▬── 42%" over "resets in 1h 56m", for an account row.
struct MiniWindow: View {
    let label: String
    let window: LimitWindow?
    let now: Date

    var body: some View {
        let percent = window?.percent(at: now)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(label).foregroundStyle(.secondary)
                ProgressBar(fraction: (percent ?? 0) / 100, tint: LimitRow.tint(percent)).frame(width: 44)
                Text(percent.map { "\(Int($0.rounded()))%" } ?? "–").monospacedDigit()
            }
            Text(resetText)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.system(size: 11))
        .help(window?.resetsAt.map { "Resets at \(Format.dayTime($0))" } ?? "")
    }

    private var resetText: String {
        guard let reset = window?.resetsAt else { return window == nil ? " " : "not started" }
        return reset <= now ? "reset" : "resets in \(Format.countdown(to: reset, from: now))"
    }
}

struct LimitRow: View {
    let title: String
    let percent: Double?
    let estimated: Bool
    let leading: String
    let trailing: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(percentText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            ProgressBar(fraction: (percent ?? 0) / 100, tint: tint)
            HStack(alignment: .firstTextBaseline) {
                Text(leading)
                Spacer(minLength: 8)
                Text(trailing)
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private var percentText: String {
        guard let percent else { return "–" }
        return "\(estimated ? "~" : "")\(Int(percent.rounded()))%"
    }

    private var tint: Color { Self.tint(percent) }

    static func tint(_ percent: Double?) -> Color {
        guard let percent else { return .accentColor }
        if percent >= 95 { return .red }
        if percent >= 80 { return .orange }
        return .accentColor
    }
}

struct ProgressBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tint)
                    .frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 4)
        .animation(.easeOut(duration: 0.35), value: fraction)
    }
}

