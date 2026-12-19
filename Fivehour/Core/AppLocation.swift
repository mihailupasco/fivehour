import Darwin
import Foundation

/// Where the running app sits, and installing it into Applications.
///
/// Opened from the disk image, from Homebrew's folder or from a translocated copy (macOS runs a
/// quarantined app from a random read-only path), the app offers to copy itself to Applications:
/// that's where Open at login, Spotlight and the next update expect to find it.
enum AppLocation {
    /// Whether to offer the copy. Never from an Applications folder, and never from a development
    /// build (Xcode's DerivedData, `build/`), which runs from wherever it was built.
    static func shouldOffer(bundlePath: String) -> Bool {
        let path = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
        if path.hasPrefix("/Applications/") || path.contains("/Applications/") { return false }
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") || path.contains("/Cellar/")
    }

    /// `/Applications`, or `~/Applications` when `/Applications` isn't writable.
    static func installFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let system = URL(fileURLWithPath: "/Applications")
        if FileManager.default.isWritableFile(atPath: system.path) { return system }
        return home.appendingPathComponent("Applications")
    }

    /// Copies the app bundle into `folder`, replacing an older copy of the same name, and returns
    /// the new copy's URL.
    ///
    /// The quarantine flag is cleared on the copy. This runs only inside the app, so macOS has
    /// already let this exact bundle open; without it, a copy made from the disk image would be
    /// stopped by Gatekeeper a second time.
    static func install(from bundle: URL, into folder: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(bundle.lastPathComponent)
        let staging = folder.appendingPathComponent(".\(UUID().uuidString)-\(bundle.lastPathComponent)")
        try fm.copyItem(at: bundle, to: staging)
        do {
            clearQuarantine(staging)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return destination
    }

    static let quarantineAttribute = "com.apple.quarantine"

    private static func clearQuarantine(_ root: URL) {
        removexattr(root.path, quarantineAttribute, XATTR_NOFOLLOW)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            removexattr(file.path, quarantineAttribute, XATTR_NOFOLLOW)
        }
    }
}
