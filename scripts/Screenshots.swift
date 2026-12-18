// Renders the README images in docs/images from the app's real views and made-up data (Demo.swift).
// Run through scripts/screenshots.sh, which compiles it together with the app's sources.
import AppKit
import SwiftUI

@main
struct Screenshots {
    @MainActor static func main() {
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "docs/images")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            render(DesktopScene(model: UsageModel(demo: .standard()), dark: dark), dark: dark, to: out.appendingPathComponent("dropdown-\(suffix).png"))
            render(MenuBarStates(dark: dark), dark: dark, to: out.appendingPathComponent("menubar-\(suffix).png"))
            // The tab bar doesn't draw offscreen, so each tab is shown on its own.
            let model = UsageModel(demo: .standard())
            renderWindow(GeneralTab(model: model, prefs: model.prefs).frame(width: 480, height: 330), title: "Fivehour Settings",
                         dark: dark, to: out.appendingPathComponent("settings-\(suffix).png"))
        }
    }

    /// Draws a view the way the screen would (AppKit controls included) in an offscreen window, at 2x.
    @MainActor static func render<V: View>(_ view: V, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        write(host, to: url)
    }

    /// A real titled window: its title bar is drawn too.
    @MainActor static func renderWindow<V: View>(_ view: V, title: String, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.title = title
        window.contentView = host
        write(window.contentView!.superview!, to: url)
    }

    @MainActor static func write(_ view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))   // let SwiftUI settle
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("wrote \(url.path)")
    }
}

/// A wallpaper, a menu bar with the app's title highlighted, and the dropdown open under it.
struct DesktopScene: View {
    @ObservedObject var model: UsageModel
    let dark: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Wallpaper(dark: dark)
            VStack(spacing: 0) {
                MenuBar(title: model.menuTitle, highlighted: true, dark: dark)
                DropdownView(model: model)
                    .background(RoundedRectangle(cornerRadius: 12).fill(dark ? Color(white: 0.17, opacity: 0.94) : Color(white: 0.97, opacity: 0.95)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(dark ? 0.12 : 0.6), lineWidth: 0.5))
                    .shadow(color: .black.opacity(dark ? 0.5 : 0.25), radius: 24, y: 10)
                    .padding(.top, 6)
                    .padding(.leading, MenuBar.itemX)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, 56)
        }
        .frame(width: 720)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The menu bar title in its three states.
struct MenuBarStates: View {
    let dark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("42% · 2h 18m", "5-hour usage · time until it resets")
            row("42% ⇄ 2h 18m", "auto-switch armed")
            row("~42% · 2h 18m", "estimated: the last check is over 10 minutes old")
        }
        .padding(22)
        .background(Wallpaper(dark: dark))
    }

    private func row(_ title: String, _ caption: String) -> some View {
        HStack(spacing: 16) {
            MenuBar.item(title, highlighted: false, dark: dark)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(dark ? Color.black.opacity(0.45) : Color.white.opacity(0.6)))
                .frame(width: 130, alignment: .leading)
            Text(caption)
                .font(.system(size: 13))
                .foregroundStyle(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.75))
        }
    }
}

struct MenuBar: View {
    static let itemX: CGFloat = 300
    let title: String
    let highlighted: Bool
    let dark: Bool

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "apple.logo").font(.system(size: 14, weight: .medium)).padding(.leading, 18)
            Spacer().frame(width: MenuBar.itemX - 32)
            Self.item(title, highlighted: highlighted, dark: dark)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(highlighted ? 0.18 : 0)))
            Spacer()
            HStack(spacing: 16) {
                Image(systemName: "battery.75percent")
                Image(systemName: "wifi")
                Image(systemName: "magnifyingglass")
                Image(systemName: "switch.2")
                Text("Sat 15 Jan  9:41").font(.system(size: 13, weight: .medium))
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.trailing, 14)
        }
        .foregroundStyle(dark ? Color.white : Color.black)
        .frame(height: 26)
        .background(dark ? Color.black.opacity(0.35) : Color.white.opacity(0.45))
    }

    static func item(_ title: String, highlighted: Bool, dark: Bool) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .regular).monospacedDigit())
            .foregroundStyle(dark ? Color.white : Color.black)
    }
}

struct Wallpaper: View {
    let dark: Bool

    var body: some View {
        LinearGradient(colors: dark
                       ? [Color(red: 0.16, green: 0.10, blue: 0.22), Color(red: 0.42, green: 0.20, blue: 0.16), Color(red: 0.78, green: 0.42, blue: 0.26)]
                       : [Color(red: 0.98, green: 0.86, blue: 0.74), Color(red: 0.93, green: 0.68, blue: 0.56), Color(red: 0.72, green: 0.70, blue: 0.90)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
