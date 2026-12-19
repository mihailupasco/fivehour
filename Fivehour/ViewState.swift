import SwiftUI

/// SwiftUI's `@State` property wrapper under another name.
///
/// From the macOS 27 SDK on, `@State` resolves to a macro whose plugin ships only with Xcode, so
/// a build with the Command Line Tools alone (Homebrew, `install.sh --swiftc`) fails on it. The
/// property wrapper itself is unchanged; this name just reaches it directly.
typealias ViewState<Value> = SwiftUI.State<Value>
