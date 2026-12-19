import SwiftUI

/// Settings → Accounts and General (docs/design.md, "Screens").
struct SettingsView: View {
    @ObservedObject var model: UsageModel
    @ObservedObject var prefs: Preferences

    var body: some View {
        TabView {
            AccountsTab(model: model)
                .tabItem { Text("Accounts") }
            GeneralTab(model: model, prefs: prefs)
                .tabItem { Text("General") }
        }
        .padding(16)
        .frame(width: 480, height: 380)
    }
}

struct AccountsTab: View {
    @ObservedObject var model: UsageModel
    @ViewState private var removing: SavedAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(Array(model.accounts.enumerated()), id: \.element.id) { index, account in
                    AccountSettingsRow(model: model, account: account, index: index, count: model.accounts.count,
                                       remove: { removing = account })
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            HStack {
                if model.signingIn {
                    Text("Waiting for the sign-in in Terminal…").foregroundStyle(.secondary)
                    Button("Cancel") { model.cancelSignIn() }
                } else {
                    Button("Add account…") { model.signIn() }
                }
                Spacer()
                Text("The order here is the order in the dropdown.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .alert(item: $removing) { account in
            Alert(title: Text("Remove \(account.name)?"),
                  message: Text("Its saved login is deleted from this Mac. Claude Code and the account itself are not touched; add it again by signing in."),
                  primaryButton: .destructive(Text("Remove")) { model.remove(account.id) },
                  secondaryButton: .cancel())
        }
    }
}

private struct AccountSettingsRow: View {
    @ObservedObject var model: UsageModel
    let account: SavedAccount
    let index: Int
    let count: Int
    let remove: () -> Void
    @ViewState private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $name, onCommit: { model.rename(account.id, to: name) })
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                HStack(spacing: 6) {
                    Text(account.email ?? "").foregroundStyle(.secondary)
                    if account.id == model.activeID { Text("· active").foregroundStyle(Color.accentColor) }
                    if account.dead { Text("· sign in again").foregroundStyle(.orange) }
                }
                .font(.system(size: 11))
            }
            Spacer()
            if account.dead {
                Button("Sign in again") { model.signIn() }.disabled(model.signingIn)
            }
            Button { model.move(account.id, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0).help("Move up")
            Button { model.move(account.id, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == count - 1).help("Move down")
            Button(action: remove) { Image(systemName: "trash") }
                .disabled(account.id == model.activeID)
                .help(account.id == model.activeID ? "Switch to another account before removing this one." : "Remove")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3)
        .onAppear { name = account.name }
        .onChange(of: account.name) { name = $0 }
    }
}

struct GeneralTab: View {
    @ObservedObject var model: UsageModel
    @ObservedObject var prefs: Preferences
    @ViewState private var openAtLogin = OpenAtLogin.isOn
    @ViewState private var loginError: String?

    var body: some View {
        Form {
            Section {
                Picker("Auto-switch", selection: $prefs.mode) {
                    Text("On request: once, then it turns off").tag(AutoSwitch.Mode.onRequest)
                    Text("Always on: stays on after each switch").tag(AutoSwitch.Mode.alwaysOn)
                }
                Stepper(value: $prefs.threshold, in: 50...99, step: 1) {
                    Text("Switch at \(Int(prefs.threshold))% of the 5-hour or weekly limit")
                }
                Toggle("Switch early when usage climbs fast", isOn: $prefs.switchEarly)
                    .help("Switches before the threshold when the local logs say the 5-hour limit will pass 100% within two minutes.")
            }
            Section {
                Toggle("Open sessions continue after a switch", isOn: Binding(get: { model.accountDialogOff },
                                                                                 set: { model.setAccountDialogOff($0) }))
                    .help("Turns off Claude Code's \"This session belongs to another account\" prompt (CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG in ~/.claude/settings.json). A conversation then continues on the account you switched to. Applies to sessions started afterwards.")
                Toggle("Notifications", isOn: $prefs.notifications)
                    .help("For automatic switches, when no account has room, and when a login stops working.")
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { on in
                        loginError = OpenAtLogin.set(on)
                        openAtLogin = OpenAtLogin.isOn || (on && loginError == nil)
                    }
                if let loginError {
                    Text(loginError).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
