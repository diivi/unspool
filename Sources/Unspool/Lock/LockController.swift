import AppKit
import LocalAuthentication

/// Covers the window and asks for Touch ID (or the Mac password) on launch and
/// after the app has been in the background for the chosen time.
@MainActor
final class LockController {
    private unowned let host: MainWindowController
    private(set) var isLocked = false
    private var overlay: NSView?
    private var resignedAt: Date?
    private var authenticating = false

    init(host: MainWindowController) {
        self.host = host
    }

    func lock() {
        guard !isLocked else { return }
        host.editor.saveNow()
        host.closePanels()
        isLocked = true
        guard let container = host.window?.contentView else { return }
        let cover = LockOverlay(target: self)
        cover.frame = container.bounds
        cover.autoresizingMask = [.width, .height]
        container.addSubview(cover, positioned: .above, relativeTo: nil)
        overlay = cover
        host.window?.makeFirstResponder(cover)
        if NSApp.isActive { authenticate() }
    }

    func appDidResignActive() {
        resignedAt = Date()
        if Settings.lockEnabled, Settings.lockAfterMinutes == 0 { lock() }
    }

    func appDidBecomeActive() {
        if isLocked { authenticate(); return }
        guard Settings.lockEnabled, let t = resignedAt else { return }
        if Date().timeIntervalSince(t) >= Double(Settings.lockAfterMinutes * 60) { lock() }
    }

    @objc func authenticate() {
        guard isLocked, !authenticating else { return }
        authenticating = true
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No Touch ID and no password set: nothing to check against.
            authenticating = false
            unlock()
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock your journal") { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.authenticating = false
                    if ok { self.unlock() }
                }
            }
        }
    }

    private func unlock() {
        isLocked = false
        resignedAt = nil
        overlay?.removeFromSuperview()
        overlay = nil
        host.window?.makeFirstResponder(host.editor.textView)
    }
}

private final class LockOverlay: NSView {
    init(target: LockController) {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: "lock", accessibilityDescription: "Locked")!
            .withSymbolConfiguration(.init(pointSize: 28, weight: .light))!)
        icon.contentTintColor = Theme.secondary
        let button = BarButton("Unlock", target: target, action: #selector(LockController.authenticate))
        let stack = NSStackView(views: [icon, button])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.background.cgColor }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    // Swallow everything underneath.
    override func mouseDown(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
