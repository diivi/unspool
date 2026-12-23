import AppKit

/// Colors resolve per appearance at draw time, so switching NSApp.appearance
/// re-themes everything without touching any view.
enum Theme {
    private static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func gray(_ w: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(white: w, alpha: a) }

    // Same values as freewrite: white / black background, 0.2 / 0.9 text.
    static let background = dynamic(.white, .black)
    static let text = dynamic(NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1), NSColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
    static let secondary = dynamic(gray(0.5), gray(0.55))
    static let hover = dynamic(.black, .white)
    static let tertiary = dynamic(gray(0.72), gray(0.38))
    static let placeholder = dynamic(gray(0.5, 0.6), gray(0.6, 0.6))
    static let link = dynamic(NSColor(srgbRed: 0.18, green: 0.42, blue: 0.80, alpha: 1), NSColor(srgbRed: 0.45, green: 0.65, blue: 1.0, alpha: 1))
    static let codeBackground = dynamic(gray(0.95), gray(0.13))
    static let card = dynamic(gray(0.965), gray(0.11))
    static let cardBorder = dynamic(gray(0.88), gray(0.2))
    static let sidebarBackground = dynamic(gray(0.985), gray(0.06))
    static let selection = dynamic(gray(0.93), gray(0.16))
    static let divider = dynamic(gray(0.9), gray(0.18))

    // MARK: Highlights (Format › Highlight)

    static let highlightColors = ["yellow", "pink", "green", "blue", "purple"]
    private static let highlights: [String: NSColor] = [
        "yellow": dynamic(NSColor(srgbRed: 1, green: 0.86, blue: 0.2, alpha: 0.45), NSColor(srgbRed: 0.95, green: 0.78, blue: 0.1, alpha: 0.32)),
        "pink": dynamic(NSColor(srgbRed: 1, green: 0.45, blue: 0.65, alpha: 0.3), NSColor(srgbRed: 1, green: 0.4, blue: 0.62, alpha: 0.3)),
        "green": dynamic(NSColor(srgbRed: 0.3, green: 0.85, blue: 0.5, alpha: 0.3), NSColor(srgbRed: 0.25, green: 0.8, blue: 0.45, alpha: 0.28)),
        "blue": dynamic(NSColor(srgbRed: 0.3, green: 0.6, blue: 1, alpha: 0.28), NSColor(srgbRed: 0.35, green: 0.6, blue: 1, alpha: 0.32)),
        "purple": dynamic(NSColor(srgbRed: 0.65, green: 0.45, blue: 1, alpha: 0.28), NSColor(srgbRed: 0.65, green: 0.45, blue: 1, alpha: 0.34)),
    ]
    static func highlight(_ name: String) -> NSColor { highlights[name.lowercased()] ?? highlights["yellow"]! }

    // MARK: Accent

    /// The accents Settings offers for #tags (and anything tag-like added later): setting value,
    /// name, light and dark color (nil: macOS's own). Violet is the original tag color.
    static let accents: [(id: String, name: String, light: UInt32?, dark: UInt32?)] = [
        ("violet", "Violet", 0x7852C7, 0xC2A8FF),
        ("blue", "Blue", 0x2F6FDB, 0x7FB0FF),
        ("green", "Green", 0x2E8B47, 0x5FD383),
        ("pink", "Pink", 0xC93C8E, 0xF493CB),
        ("orange", "Orange", 0xC8621A, 0xF4A462),
        ("graphite", "Graphite", 0x57606A, 0xA8B0BA),
        ("system", "Like macOS", nil, nil),
    ]

    static func accentColor(_ id: String, dark: Bool) -> NSColor {
        guard let a = accents.first(where: { $0.id == id }) ?? accents.first,
              let hex = dark ? a.dark : a.light else { return .controlAccentColor }
        return NSColor(srgbHex: hex)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// The chosen accent, read whenever something is drawn, so a change shows on the next redraw.
    static let accent = NSColor(name: nil) { accentColor(Settings.accent, dark: isDark($0)) }

    /// #tags: the accent (violet unless changed), so they don't read as links.
    static let tag = accent
    static let tagFill = NSColor(name: nil) { appearance in
        accentColor(Settings.accent, dark: isDark(appearance)).withAlphaComponent(isDark(appearance) ? 0.14 : 0.10)
    }

    // GitHub's contribution greens, light and dark.
    static let chartLevels: [NSColor] = [
        dynamic(NSColor(srgbHex: 0xEBEDF0), NSColor(srgbHex: 0x1F2328)),
        dynamic(NSColor(srgbHex: 0x9BE9A8), NSColor(srgbHex: 0x0E4429)),
        dynamic(NSColor(srgbHex: 0x40C463), NSColor(srgbHex: 0x006D32)),
        dynamic(NSColor(srgbHex: 0x30A14E), NSColor(srgbHex: 0x26A641)),
        dynamic(NSColor(srgbHex: 0x216E39), NSColor(srgbHex: 0x39D353)),
    ]

    /// A mood, -1 (very unpleasant) to 1 (very pleasant): reds, a neutral gray, greens; stronger
    /// moods in stronger color.
    static func moodColor(_ v: Double) -> NSColor {
        let s = min(1, abs(v))
        if s < 0.15 { return dynamic(NSColor(srgbHex: 0xB8BCC2), NSColor(srgbHex: 0x5A6068)) }
        let light: [UInt32] = v > 0 ? [0x9BE9A8, 0x40C463, 0x216E39] : [0xF8B4B4, 0xE5534B, 0xA40E26]
        let dark: [UInt32] = v > 0 ? [0x0E4429, 0x26A641, 0x39D353] : [0x5C1A1A, 0xB62324, 0xFF5D5D]
        let i = s < 0.5 ? 0 : s < 0.85 ? 1 : 2
        return dynamic(NSColor(srgbHex: light[i]), NSColor(srgbHex: dark[i]))
    }

    static func applyAppearance() {
        switch Settings.theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    // MARK: Fonts

    static func editorFont(size: CGFloat = Settings.fontSize) -> NSFont { font(for: Settings.font, size: size) }

    /// "sans", "serif", "mono", "rounded", or "family:<name>" ("random:<name>" from older versions).
    static func font(for setting: String, size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        switch setting {
        case "serif", "rounded":
            if let d = base.fontDescriptor.withDesign(setting == "serif" ? .serif : .rounded),
               let f = NSFont(descriptor: d, size: size) { return f }
        case "mono":
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        default:
            if let family = family(in: setting),
               let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return f }
        }
        return base
    }

    private static func family(in setting: String) -> String? {
        for prefix in ["family:", "random:"] where setting.hasPrefix(prefix) { return String(setting.dropFirst(prefix.count)) }
        return nil
    }

    /// The installed family in use, if not one of the four system faces.
    static var customFamily: String? { family(in: Settings.font) }

    /// Short name for the bar.
    static var fontName: String {
        switch Settings.font {
        case "serif": return "Serif"
        case "mono": return "Mono"
        case "rounded": return "Rounded"
        case "sans": return "Sans"
        default: return customFamily ?? "Sans"
        }
    }

    static func uiFont(_ size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }
}

extension NSColor {
    convenience init(srgbHex hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension NSView {
    /// Redraws this view and everything in it (after a color setting changes).
    func setNeedsDisplayEverywhere() {
        needsDisplay = true
        subviews.forEach { $0.setNeedsDisplayEverywhere() }
    }
}
