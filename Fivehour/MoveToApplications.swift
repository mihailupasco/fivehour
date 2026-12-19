import AppKit

/// On launch from the disk image or from Homebrew's folder: "Copy Fivehour to Applications?".
/// Yes quits any other running copy, installs this one in Applications and relaunches from there.
@MainActor
enum MoveToApplications {
    static func offerIfNeeded() {
        let bundle = Bundle.main.bundleURL
        guard AppLocation.shouldOffer(bundlePath: bundle.path) else { return }
        let folder = AppLocation.installFolder()

        let alert = NSAlert()
        alert.messageText = "Copy Fivehour to Applications?"
        alert.informativeText = "Fivehour is running from \(bundle.deletingLastPathComponent().path). "
            + "From \(folder.path) it can open at login, and updates replace it in place."
        alert.addButton(withTitle: "Copy to Applications")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            quitOtherCopies()
            let installed = try AppLocation.install(from: bundle, into: folder)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: installed, configuration: configuration) { _, error in
                Task { @MainActor in
                    if let error { show(error) } else { NSApp.terminate(nil) }
                }
            }
        } catch {
            show(error)
        }
    }

    /// An older Fivehour already running (from Applications, before an update) would keep its
    /// menu bar item and hold the bundle that's about to be replaced.
    private static func quitOtherCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while others.contains(where: { !$0.isTerminated }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private static func show(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = "Couldn't copy Fivehour to Applications"
        alert.runModal()
    }
}
