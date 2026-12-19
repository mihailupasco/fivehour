import Darwin
import Foundation
import Testing
@testable import Core

@Suite struct AppLocationTests {
    @Test func offersOnlyFromTheDiskImageHomebrewOrATranslocatedCopy() {
        #expect(AppLocation.shouldOffer(bundlePath: "/Volumes/Fivehour/Fivehour.app"))
        #expect(AppLocation.shouldOffer(bundlePath: "/opt/homebrew/Cellar/fivehour/1.1.0/Fivehour.app"))
        #expect(AppLocation.shouldOffer(bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/Fivehour.app"))

        #expect(!AppLocation.shouldOffer(bundlePath: "/Applications/Fivehour.app"))
        #expect(!AppLocation.shouldOffer(bundlePath: "/Users/x/Applications/Fivehour.app"))
        #expect(!AppLocation.shouldOffer(bundlePath: "/Users/x/Library/Developer/Xcode/DerivedData/F/Build/Products/Debug/Fivehour.app"))
        #expect(!AppLocation.shouldOffer(bundlePath: "/Users/x/fivehour/build/swiftc/Fivehour.app"))
    }

    @Test func installsReplacesAnOlderCopyAndClearsQuarantine() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fivehour-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeBundle(in: root.appendingPathComponent("image"), version: "new")
        let flag = "0081;00000000;Safari;"
        setxattr(source.path, AppLocation.quarantineAttribute, flag, flag.utf8.count, 0, 0)
        let binary = source.appendingPathComponent("Contents/MacOS/App").path
        setxattr(binary, AppLocation.quarantineAttribute, flag, flag.utf8.count, 0, 0)

        let apps = root.appendingPathComponent("Applications")
        _ = try makeBundle(in: apps, version: "old")
        let installed = try AppLocation.install(from: source, into: apps)

        #expect(installed == apps.appendingPathComponent("Fivehour.app"))
        #expect(try String(contentsOf: installed.appendingPathComponent("Contents/MacOS/App"), encoding: .utf8) == "new")
        #expect(getxattr(installed.path, AppLocation.quarantineAttribute, nil, 0, 0, 0) < 0)
        #expect(getxattr(installed.appendingPathComponent("Contents/MacOS/App").path, AppLocation.quarantineAttribute, nil, 0, 0, 0) < 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: apps.path) == ["Fivehour.app"])   // no staging copy left
    }

    private func makeBundle(in folder: URL, version: String) throws -> URL {
        let app = folder.appendingPathComponent("Fivehour.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try version.write(to: app.appendingPathComponent("Contents/MacOS/App"), atomically: false, encoding: .utf8)
        return app
    }
}
