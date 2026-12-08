import UIKit

/// The Mac's colors, resolved per light/dark at draw time.
enum Theme {
    private static func dynamic(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
    private static func gray(_ w: CGFloat, _ a: CGFloat = 1) -> UIColor { UIColor(white: w, alpha: a) }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: r, green: g, blue: b, alpha: a)
    }

    static let background = dynamic(.white, .black)
    static let text = dynamic(rgb(0.2, 0.2, 0.2), rgb(0.9, 0.9, 0.9))
    static let secondary = dynamic(gray(0.5), gray(0.55))
    static let tertiary = dynamic(gray(0.72), gray(0.38))
    static let placeholder = dynamic(gray(0.5, 0.6), gray(0.6, 0.6))
    static let link = dynamic(rgb(0.18, 0.42, 0.80), rgb(0.45, 0.65, 1.0))
    static let tag = dynamic(rgb(0.47, 0.32, 0.78), rgb(0.76, 0.66, 1.0))
    static let tagFill = dynamic(rgb(0.47, 0.32, 0.78, 0.10), rgb(0.76, 0.66, 1.0, 0.14))
    static let codeBackground = dynamic(gray(0.95), gray(0.13))
    static let card = dynamic(gray(0.965), gray(0.11))
    static let cardBorder = dynamic(gray(0.88), gray(0.2))
    static let divider = dynamic(gray(0.9), gray(0.18))

    /// GitHub's contribution greens.
    static let chartLevels: [UIColor] = [
        dynamic(hex(0xEBEDF0), hex(0x1F2328)), dynamic(hex(0x9BE9A8), hex(0x0E4429)),
        dynamic(hex(0x40C463), hex(0x006D32)), dynamic(hex(0x30A14E), hex(0x26A641)),
        dynamic(hex(0x216E39), hex(0x39D353)),
    ]

    static func hex(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    // MARK: Fonts

    static func editorFont(size: CGFloat = Settings.fontSize) -> UIFont { font(for: Settings.font, size: size) }

    /// "sans", "serif", "mono", "rounded".
    static func font(for setting: String, size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        switch setting {
        case "serif", "rounded":
            if let d = base.fontDescriptor.withDesign(setting == "serif" ? .serif : .rounded) { return UIFont(descriptor: d, size: size) }
        case "mono":
            return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        default: break
        }
        return base
    }
}

extension UIFont {
    func adding(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont? {
        guard let d = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else { return nil }
        return UIFont(descriptor: d, size: pointSize)
    }

    /// Height of one line of this font, as TextKit lays it out.
    var lineHeightTK: CGFloat { ceil(ascender - descender + max(0, leading)) }
}
