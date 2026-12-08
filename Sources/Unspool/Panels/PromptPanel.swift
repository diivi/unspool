import AppKit

/// A one-line input floating over the window: rename, new person, quick dump text.
final class PromptPanel: NSPanel, NSTextFieldDelegate {
    /// Return an error message to keep the panel open, or nil to close it.
    var onSubmit: ((String) -> String?)?
    var onClose: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private let errorLabel = NSTextField(labelWithString: "")
    /// A grey line under the box for a nudge rather than an error (`PromptPanel.hint(_:)`).
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private var hintHeight: CGFloat = 0

    private var rotation: Timer?

    /// Cycles the empty box's grey example through `examples`, one at a time (a long list would be cut off).
    func rotatePlaceholder(_ examples: [String], every seconds: TimeInterval = 2.2) {
        guard let first = examples.first else { return }
        field.placeholderString = first
        var i = 0
        rotation?.invalidate()
        rotation = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.field.stringValue.isEmpty else { return }
                i = (i + 1) % examples.count
                self.field.placeholderString = examples[i]
                // The field draws its placeholder only when it's redrawn; while editing, that's the field editor.
                self.field.needsDisplay = true
                self.field.currentEditor()?.needsDisplay = true
            }
        }
    }

    /// Return this from `onSubmit` to show `text` as a grey hint under the box instead of a red error.
    static func hint(_ text: String) -> String { "\u{1}" + text }
    private let width: CGFloat = 420
    private static let height: CGFloat = 74
    private let outside = OutsideClick()

    init(title: String, placeholder: String, value: String = "") {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: Self.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = true

        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        fx.material = .popover
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.masksToBounds = true
        contentView = fx

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 16, y: 46, width: 230, height: 16)

        field.stringValue = value
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 18)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.frame = NSRect(x: 16, y: 12, width: width - 32, height: 28)

        // Errors ("That name is taken") appear on the title row, right-aligned: no empty row.
        errorLabel.font = NSFont.systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.alignment = .right
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.frame = NSRect(x: 250, y: 46, width: width - 266, height: 16)

        hintLabel.font = NSFont.systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.isHidden = true
        for v in [titleLabel, field, errorLabel, hintLabel] { fx.addSubview(v) }
    }

    override var canBecomeKey: Bool { true }

    func show(over parent: NSWindow) {
        let pf = parent.frame
        setFrameOrigin(NSPoint(x: pf.midX - width / 2, y: pf.maxY - pf.height * 0.28 - frame.height))
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        outside.start(for: self) { [weak self] in self?.dismiss() }
    }

    func dismiss() {
        rotation?.invalidate()
        rotation = nil
        outside.stop()
        parent?.removeChildWindow(self)
        orderOut(nil)
        onClose?()
    }

    func controlTextDidChange(_ obj: Notification) { errorLabel.stringValue = ""; setHint(nil) }

    /// Grows the panel downward for the hint (the box stays put), or back.
    private func setHint(_ text: String?) {
        let w = frame.width
        var h: CGFloat = 0
        if let text {
            hintLabel.stringValue = text
            h = ceil(hintLabel.sizeThatFits(NSSize(width: w - 32, height: 200)).height) + 10
        }
        guard h != hintHeight, let fx = contentView else { return }
        let delta = h - hintHeight
        hintHeight = h
        var f = frame
        f.origin.y -= delta
        f.size.height += delta
        setFrame(f, display: true)
        fx.frame = NSRect(origin: .zero, size: f.size)
        for v in [titleLabel, field, errorLabel] { v.frame.origin.y += delta }
        hintLabel.frame = NSRect(x: 16, y: 10, width: w - 32, height: max(0, h - 10))
        hintLabel.isHidden = text == nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if let error = onSubmit?(field.stringValue) {
                if error.hasPrefix("\u{1}") { setHint(String(error.dropFirst())) } else { errorLabel.stringValue = error }
            } else {
                dismiss()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func resignKey() {
        super.resignKey()
        if isVisible { dismiss() }
    }
}
