import AppKit

/// Gray text (or symbol) button that darkens on hover, like freewrite's bar.
class BarButton: NSButton {
    var isCurrent = false { didSet { refresh() } }
    private var hovering = false { didSet { refresh() } }
    private var area: NSTrackingArea?
    var label: String { didSet { refresh() } }
    var fontSize: CGFloat = 13

    init(_ label: String, symbol: String? = nil, leadingSymbol: String? = nil, trailingSymbol: String? = nil,
         target: AnyObject?, action: Selector?) {
        self.label = label
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .none
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            imagePosition = .imageOnly
            toolTip = label
        } else if let leadingSymbol {
            image = NSImage(systemSymbolName: leadingSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
            imagePosition = .imageLeading
            imageHugsTitle = true
        } else if let trailingSymbol {
            image = NSImage(systemSymbolName: trailingSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            imagePosition = .imageTrailing
            imageHugsTitle = true
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ name: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        refresh()
    }

    func refresh() {
        let color = hovering || isCurrent ? Theme.hover : Theme.secondary
        if image != nil { contentTintColor = color }
        if image == nil || imagePosition != .imageOnly {
            attributedTitle = NSAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: color,
            ])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // Mac convention: buttons keep the arrow and show hover by changing color.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
}

/// Click starts/stops, double-click resets, scroll changes the length (when stopped).
final class TimerButton: BarButton {
    var onReset: (() -> Void)?
    var onScroll: ((Int) -> Void)?
    private var scrollAccumulator: CGFloat = 0

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        scrollAccumulator += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.1 : 1)
        while abs(scrollAccumulator) >= 1 {
            let step = scrollAccumulator > 0 ? 1 : -1
            onScroll?(step)
            scrollAccumulator -= CGFloat(step)
        }
    }
}

/// The bar under the text, freewrite's: size · font · autocorrect on the left, timer · light/dark (full screen is the window's green button, and View ▸ Enter Full Screen)
/// on the right. The name, word count, New Entry and History live in the toolbar at the top.
/// It fades out while the timer runs and you type; hovering brings it back.
final class BottomBar: NSView {
    let sizeButton: BarButton
    let fontButton: BarButton
    let autocorrectButton: BarButton
    let timerButton: TimerButton
    let themeButton: BarButton
    private var hoverArea: NSTrackingArea?
    /// Mouse entered/left the bar (it stays hoverable while faded out).
    var onHover: ((Bool) -> Void)?

    /// nil target: the actions travel the responder chain to MainWindowController.
    init() {
        sizeButton = BarButton("18px", trailingSymbol: "chevron.up.chevron.down", target: nil,
                               action: #selector(MainWindowController.showSizeMenu(_:)))
        sizeButton.toolTip = "Font size, for every note (⌘+ / ⌘−)"
        fontButton = BarButton("Sans", trailingSymbol: "chevron.up.chevron.down", target: nil,
                               action: #selector(MainWindowController.showFontMenu(_:)))
        fontButton.toolTip = "Font"
        autocorrectButton = BarButton("Autocorrect on", target: nil, action: #selector(MainWindowController.toggleAutocorrect(_:)))
        autocorrectButton.toolTip = "Fix typos as you type (⌥⌘;)"
        timerButton = TimerButton("15:00", leadingSymbol: "hourglass", target: nil, action: #selector(MainWindowController.toggleTimer(_:)))
        timerButton.toolTip = "Focus timer: click to start or stop, double-click to reset, scroll to change"
        themeButton = BarButton("Light or dark (⇧⌘L)", symbol: "moon", target: nil, action: #selector(MainWindowController.toggleTheme(_:)))
        super.init(frame: .zero)

        let left = NSStackView(views: Self.interleave([sizeButton, fontButton, autocorrectButton]))
        let right = NSStackView(views: Self.interleave([timerButton, themeButton]))
        for stack in [left, right] {
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 16),
        ])
        refreshFonts()
        refreshThemeIcon()
        refreshAutocorrect()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func interleave(_ views: [NSView]) -> [NSView] {
        var out: [NSView] = []
        for (i, v) in views.enumerated() {
            if i > 0 {
                let dot = NSTextField(labelWithString: "•")
                dot.font = NSFont.systemFont(ofSize: 13)
                dot.textColor = Theme.secondary
                out.append(dot)
            }
            out.append(v)
        }
        return out
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        hoverArea = a
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.background.cgColor }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        refreshThemeIcon()
    }

    func refreshFonts() {
        sizeButton.label = "\(Int(Settings.fontSize))px"
        fontButton.label = Theme.fontName
    }

    func refreshAutocorrect() {
        autocorrectButton.label = Settings.autocorrect ? "Autocorrect on" : "Autocorrect off"
    }

    func refreshThemeIcon() {
        themeButton.setSymbol(Theme.isDark ? "sun.max" : "moon")
    }

    func setVisible(_ visible: Bool) {
        let target: CGFloat = visible ? 1 : 0
        guard alphaValue != target else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = visible ? 0.2 : 0.8
            animator().alphaValue = target
        }
    }
}
