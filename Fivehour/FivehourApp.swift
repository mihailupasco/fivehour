import AppKit
import Combine
import SwiftUI

@main
struct FivehourApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Status item + dropdown panel. Uses NSStatusItem rather than MenuBarExtra because
/// MenuBarExtra can't show a right-click menu or be opened from code.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = UsageModel.shared
    private var statusItem: NSStatusItem!
    private var panel: DropdownPanel!
    private var hosting: NSHostingView<DropdownView>!
    private var observation: AnyCancellable?
    private var closedAt = Date.distantPast
    private var clickMonitors: [Any] = []
    private var settingsWindow: NSWindow?
    private var quitSignal: DispatchSourceSignal?

    /// Right-click: the few things that aren't in the dropdown.
    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let refresh = NSMenuItem(title: "Refresh", action: #selector(refreshAndShow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        let hard = NSMenuItem(title: "Hard Refresh", action: #selector(hardRefreshAndShow), keyEquivalent: "R")
        hard.keyEquivalentModifierMask = [.command, .shift]
        hard.target = self
        hard.toolTip = "Forgets the active account's cached numbers and login, re-reads the Claude Code account, then fetches."
        menu.addItem(hard)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Fivehour", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc func openSettings() {
        closePanel()
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 380),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Fivehour Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model, prefs: model.prefs))
            window.center()
            settingsWindow = window
        }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        hosting = NSHostingView(rootView: DropdownView(model: model, openSettings: { [weak self] in self?.openSettings() }))
        panel = DropdownPanel(content: hosting)
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.closePanel() }
        }

        // The main queue (unlike RunLoop.main) also runs while a menu is open, so the account
        // rows update in place when the other account's numbers arrive.
        observation = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.modelChanged() }
        modelChanged()

        // A newer copy being installed quits this one with SIGTERM (an Apple Event would need
        // Automation permission): quit the normal way instead of dying on the spot.
        signal(SIGTERM, SIG_IGN)
        quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        quitSignal?.setEventHandler { NSApp.terminate(nil) }
        quitSignal?.resume()

        // After launch finishes, so the alert doesn't hold up the menu bar item.
        DispatchQueue.main.async { MoveToApplications.offerIfNeeded() }
    }

    private func modelChanged() {
        statusItem.button?.title = model.menuTitle
        if panel.isVisible { positionPanel() }
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseDown {
            closePanel()
            statusItem.menu = makeMenu()
            statusItem.button?.performClick(nil)   // returns when the menu closes
            statusItem.menu = nil
        } else if panel.isVisible {
            closePanel()
        } else if Date().timeIntervalSince(closedAt) > 0.2 {   // this click is what just closed it
            showPanel()
        }
    }

    /// Opens the dropdown right away (it shows "Updating…") and refreshes behind it.
    @objc private func refreshAndShow() {
        showPanel()
        Task { await model.refresh(.manual) }
    }

    @objc private func hardRefreshAndShow() {
        showPanel()
        Task { await model.refresh(.hard) }
    }

    private func showPanel() {
        guard !panel.isVisible else { return }
        positionPanel()
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        statusItem.button?.highlight(true)
        model.setOpen(true)
        watchClicksOutside()
    }

    private func closePanel() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        model.setOpen(false)
        closedAt = Date()
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    /// Resigning key isn't enough: clicking another app's menu bar item (Wi-Fi, other status
    /// items) doesn't activate that app, so the panel would stay open. Close on any click that
    /// isn't in the panel or on our own status item (which toggles the panel itself).
    private func watchClicksOutside() {
        guard clickMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }) { clickMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel, event.window !== self.statusItem.button?.window {
                    self.closePanel()
                }
            }
            return event
        }) { clickMonitors.append(local) }
    }

    /// Below the status item, left edges aligned, kept on screen.
    private func positionPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = hosting.fittingSize
        var x = anchor.minX
        if let screen = buttonWindow.screen?.visibleFrame {
            x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        }
        panel.setFrame(NSRect(x: x, y: anchor.minY - size.height - 6, width: size.width, height: size.height), display: true)
    }
}

/// Borderless rounded panel with the system popover material, like a menu bar dropdown.
final class DropdownPanel: NSPanel {
    init(content: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .transient]

        let radius: CGFloat = 12
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.maskImage = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        background.maskImage?.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        background.maskImage?.resizingMode = .stretch

        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            content.topAnchor.constraint(equalTo: background.topAnchor),
            content.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        contentView = background
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {   // Esc
        resignKey()
    }
}
