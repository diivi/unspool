import AppKit

/// Closes a floating panel when you click anywhere else in the app, the way a popover does.
/// Focus changes alone aren't enough: a click on the window behind doesn't always take focus
/// from the panel first.
@MainActor
final class OutsideClick {
    private var monitor: Any?

    func start(for panel: NSWindow, _ close: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak panel] event in
            if let panel, panel.isVisible, event.window !== panel { close() }
            return event  // the click still goes where it was aimed
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
