import AppKit

/// Fills the "All Fonts" submenu only when it opens, so ~300 menu items never sit in memory.
@MainActor
final class FontFamiliesMenu: NSObject, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.items.isEmpty else { return }
        let current = Theme.customFamily
        for family in NSFontManager.shared.availableFontFamilies where !family.hasPrefix(".") {
            let item = NSMenuItem(title: family, action: #selector(MainWindowController.setFontFamily(_:)), keyEquivalent: "")
            item.representedObject = family
            item.state = family == current ? .on : .off
            menu.addItem(item)
        }
    }
}
