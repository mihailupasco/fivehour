// swift-tools-version: 6.0
// The app's non-UI core (Fivehour/Core) as a package, so its tests run with `swift test`
// without starting the app or touching the real Keychain. The app compiles the same files itself.
import PackageDescription

let package = Package(
    name: "FivehourCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "Core", path: "Fivehour/Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
