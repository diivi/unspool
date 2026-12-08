import AppKit
import AVFoundation

/// A short looping recording of Unspool itself, muted: Resources/Onboarding/<name>-light.mp4 and
/// <name>-dark.mp4, picked by the view's appearance. Plays only while it's in a window.
final class ClipView: NSView {
    let name: String
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var loaded: URL?

    init(_ name: String, radius: CGFloat = 12) {
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func url(_ name: String, dark: Bool) -> URL? {
        Bundle.main.url(forResource: "\(name)-\(dark ? "dark" : "light")", withExtension: "mp4", subdirectory: "Onboarding")
            ?? Bundle.main.url(forResource: "\(name)-light", withExtension: "mp4", subdirectory: "Onboarding")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { load() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        load()
    }

    override func updateLayer() {
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
    }
    override var wantsUpdateLayer: Bool { true }

    private func load() {
        guard window != nil else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let url = Self.url(name, dark: dark), url != loaded else { return }
        loaded = url
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        playerLayer.player = player
        self.player = player
        player.play()
    }

    private func stop() {
        player?.pause()
        playerLayer.player = nil
        player = nil
        looper = nil
        loaded = nil
    }
}

/// A big rounded pill: filled (the text color, so black on light and white on dark) or quiet.
final class PillButton: NSButton {
    enum Style { case primary, secondary, plain }
    private let style: Style
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ title: String, _ style: Style = .primary, target: AnyObject?, action: Selector?) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    // Cursor rects only work in the key window; the tour card never is one, so set it directly.
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: font_]).width
        return NSSize(width: ceil(w) + (style == .plain ? 30 : 40), height: style == .plain ? 32 : 40)
    }

    private var font_: NSFont { .systemFont(ofSize: style == .plain ? 13 : 15, weight: style == .primary ? .semibold : .medium) }

    override func mouseEntered(with event: NSEvent) { hovering = true; NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        let pressed = isHighlighted
        let fg: NSColor
        switch style {
        case .primary:
            Theme.hover.withAlphaComponent(pressed ? 0.7 : hovering ? 0.85 : 1).setFill()
            path.fill()
            fg = Theme.background
        case .secondary:
            Theme.hover.withAlphaComponent(pressed ? 0.14 : hovering ? 0.1 : 0.06).setFill()
            path.fill()
            fg = Theme.text
        case .plain:
            if hovering || pressed {
                Theme.hover.withAlphaComponent(pressed ? 0.1 : 0.06).setFill()
                path.fill()
            }
            fg = hovering ? Theme.text : Theme.secondary
        }
        let s = NSAttributedString(string: title, attributes: [.font: font_, .foregroundColor: isEnabled ? fg : fg.withAlphaComponent(0.4)])
        let size = s.size()
        s.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 + (isFlipped ? 0 : 0.5)))
    }
}

enum Onboarding {
    /// A big plain headline in the system sans.
    static func headline(_ text: String, size: CGFloat = 30) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = .systemFont(ofSize: size, weight: .bold)
        f.textColor = Theme.text
        f.alignment = .center
        return f
    }

    static func body(_ text: String, size: CGFloat = 15, color: NSColor = Theme.secondary, width: CGFloat = 520,
                     align: NSTextAlignment = .center) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: text)
        f.font = .systemFont(ofSize: size)
        f.textColor = color
        f.alignment = align
        f.preferredMaxLayoutWidth = width
        f.isSelectable = false
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return f
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Theme.text) -> NSImageView {
        let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? NSImage())
        v.contentTintColor = color
        return v
    }

    /// Finds the first view under `root` that passes `test`.
    static func find(in root: NSView?, _ test: (NSView) -> Bool) -> NSView? {
        guard let root else { return nil }
        if test(root) { return root }
        for s in root.subviews { if let f = find(in: s, test) { return f } }
        return nil
    }
}

extension NSApplication {
    /// Comes to the front, except in a test run started with UNSPOOL_QUIET=1 (so it doesn't take the keyboard).
    func activateUnlessQuiet() {
        if ProcessInfo.processInfo.environment["UNSPOOL_QUIET"] == "1" { return }
        activate()
    }
}

/// Behind the welcome: one dim line that comes in from the bottom edge, loops loosely four times in
/// a corner, then runs off as one gentle wave past the far corner. It draws itself in when the window
/// opens and its loose end keeps swaying. On each step the whole line swings a quarter turn around the
/// window to the next corner, the knot rolling as it goes, so it never stops or redraws.
final class ThreadsView: NSView {
    private let thread = CAShapeLayer()
    private var drawn = false
    /// The step shown; each step turns the line a quarter (knot bottom-left, bottom-right, top-right, top-left, …).
    private var turns: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        thread.fillColor = nil
        thread.lineWidth = 2
        thread.lineCap = .round
        thread.lineJoin = .round
        layer?.addSublayer(thread)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var builtSize: CGSize = .zero

    // Only when the size changes: page changes lay the window out too, and rebuilding then would cut
    // the swing short and jump the line to its next corner.
    override func layout() {
        super.layout()
        guard bounds.size != builtSize else { return }
        builtSize = bounds.size
        rebuild()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    private func recolor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            thread.strokeColor = Theme.text.withAlphaComponent(0.1).cgColor
        }
    }

    private var pulling = 0

    /// Pulls the thread on to step `step`: the end that left the window carries on round the outside and
    /// comes back in as the next page's line, while the old line's tail is drawn along and out after it,
    /// one continuous thread. Going back pulls it the other way.
    func move(to step: Int, animated: Bool) {
        let target = CGFloat(step)
        guard target != turns else { return }
        let from = Int(turns)
        turns = target
        pulling += 1
        guard animated, drawn, bounds.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            rebuild()
            return
        }
        // The old page's line and the new one's, joined out of sight, in step order.
        let lo = min(from, step), hi = max(from, step)
        var pts: [CGPoint] = []
        var spans: [Int: (CGFloat, CGFloat)] = [:]
        var length: CGFloat = 0
        func append(_ more: [CGPoint]) {
            for q in more {
                if let last = pts.last { length += hypot(q.x - last.x, q.y - last.y) }
                pts.append(q)
            }
        }
        for k in [lo, hi] {
            let seg = line(turns: CGFloat(k))
            if let last = pts.last, let first = seg.first { append(outside(from: last, to: first)) }
            let start = length
            append(seg)
            spans[k] = (start, length)
        }
        guard length > 0, let a = spans[from], let b = spans[step] else { rebuild(); return }
        let p = CGMutablePath()
        p.addLines(between: pts)
        let id = pulling
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Set before the animations are added: it then waits for them (set after, it runs at once).
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.pulling == id else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.thread.removeAllAnimations()
            self.thread.path = self.path(turns: self.turns)
            self.thread.strokeStart = 0
            self.thread.strokeEnd = 1
            CATransaction.commit()
            self.startSway()
        }
        thread.removeAllAnimations()
        thread.path = p
        // Both ends move on one clock: as a share of the old line leaves, the same share of the new one
        // arrives (the join between them is out of sight, so it never shows).
        let forward = step > from
        let starts = forward ? (a.0, a.1) : (b.1, b.0)
        let ends = forward ? (b.0, b.1) : (a.1, a.0)
        thread.strokeStart = starts.1 / length
        thread.strokeEnd = ends.1 / length
        let ease = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)
        for (key, x, y) in [("strokeStart", starts.0, starts.1), ("strokeEnd", ends.0, ends.1)] {
            let pull = CABasicAnimation(keyPath: key)
            pull.fromValue = x / length
            pull.toValue = y / length
            pull.duration = 2.4
            pull.timingFunction = ease
            thread.add(pull, forKey: key)
        }
        CATransaction.commit()
    }

    /// A way from `a` to `b` (both just outside the window) that keeps out of sight: out, round the
    /// window the short way on an oval clear of its corners, and back in.
    private func outside(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let w = bounds.width, h = bounds.height
        func angle(_ p: CGPoint) -> CGFloat { atan2((p.y - h / 2) / h, (p.x - w / 2) / w) }
        let t0 = angle(a)
        var dt = angle(b) - t0
        while dt > .pi { dt -= 2 * .pi }
        while dt < -.pi { dt += 2 * .pi }
        let n = 24
        return (0...n).map { k in
            let t = t0 + dt * CGFloat(k) / CGFloat(n)
            return CGPoint(x: w / 2 + 0.85 * w * cos(t), y: h / 2 + 0.85 * h * sin(t))
        } + [b]
    }

    // MARK: The line

    /// The line for the bottom-left corner, as points the road passes through (y up): in from the
    /// bottom edge, along the bottom to the corner (the loops go here, left of and below the text),
    /// up the left margin, behind the page's picture and out past the top right.
    private func road(turns q: CGFloat) -> [CGPoint] {
        let w = bounds.width, h = bounds.height
        let base: [CGPoint] = [
            // The knot's three points are the flat row turned 30° clockwise about its middle, so the
            // whole knot (its path and its tilted loops) stands more upright.
            CGPoint(x: 270, y: -60), CGPoint(x: 172, y: 36), CGPoint(x: 86, y: 130), CGPoint(x: 18, y: 250),
            CGPoint(x: 48, y: 380), CGPoint(x: 210, y: 520), CGPoint(x: 520, y: 600), CGPoint(x: w + 70, y: h - 60),
        ]
        // Quarter turns anticlockwise about the middle (so each page's line comes in near where the last
        // one left), in the window's own proportions, so each corner's
        // line is the same line turned to fit.
        let a = q * .pi / 2, c = cos(a), s = sin(a)
        return base.map { p in
            let x = p.x / 820 - 0.5, y = p.y / 640 - 0.5
            return CGPoint(x: (x * c - y * s + 0.5) * w, y: (x * s + y * c + 0.5) * h)
        }
    }

    /// Points along the line: enough that, where the loops swing fastest, the pieces between them stay a
    /// few points long and the curve reads smooth.
    private static let samples = 5000

    /// A smooth curve through `pts` (Catmull-Rom), then `samples` points evenly spaced along it.
    private static func evenly(_ pts: [CGPoint]) -> [CGPoint] {
        var dense: [CGPoint] = []
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            for k in 0..<120 {
                let t = CGFloat(k) / 120, t2 = t * t, t3 = t2 * t
                func f(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                dense.append(CGPoint(x: f(p0.x, p1.x, p2.x, p3.x), y: f(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        dense.append(pts[pts.count - 1])
        var lengths: [CGFloat] = [0]
        for i in 1..<dense.count { lengths.append(lengths[i - 1] + hypot(dense[i].x - dense[i - 1].x, dense[i].y - dense[i - 1].y)) }
        let total = lengths.last ?? 1
        var out: [CGPoint] = []
        out.reserveCapacity(samples)
        var j = 1
        for k in 0..<samples {
            let want = total * CGFloat(k) / CGFloat(samples - 1)
            while j < dense.count - 1 && lengths[j] < want { j += 1 }
            let span = max(lengths[j] - lengths[j - 1], 0.0001), f = (want - lengths[j - 1]) / span
            out.append(CGPoint(x: dense[j - 1].x + (dense[j].x - dense[j - 1].x) * f, y: dense[j - 1].y + (dense[j].y - dense[j - 1].y) * f))
        }
        return out
    }

    /// The road with the loops wound round it: between the road's 2nd and 4th points a point turning
    /// about four times, unevenly (each loop its own size and stretch, the middle drifting), starting
    /// and stopping its turn in the road's direction so the line never kinks; elsewhere a gentle wave
    /// across the road. `sway` moves the wave.
    private func path(turns q: CGFloat, sway: CGFloat = 0) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: line(turns: q, sway: sway))
        return p
    }

    private func line(turns q: CGFloat, sway: CGFloat = 0) -> [CGPoint] {
        let ctl = road(turns: q)
        let road = Self.evenly(ctl)
        let n = road.count
        func nearest(_ p: CGPoint) -> Int {
            var best = 0, d = CGFloat.greatestFiniteMagnitude
            for (i, r) in road.enumerated() { let e = hypot(r.x - p.x, r.y - p.y); if e < d { d = e; best = i } }
            return best
        }
        func dir(_ i: Int) -> CGVector {
            let a = road[max(i - 6, 0)], b = road[min(i + 6, n - 1)]
            let l = max(hypot(b.x - a.x, b.y - a.y), 0.0001)
            return CGVector(dx: (b.x - a.x) / l, dy: (b.y - a.y) / l)
        }
        func smooth(_ x: CGFloat) -> CGFloat { let v = min(1, max(0, x)); return v * v * v * (v * (v * 6 - 15) + 10) }
        // Turning speed: eases in and out at the knot's ends and slows down in its middle, so the loops
        // gather toward the two ends with only one or two overlapping in between.
        var turned: [CGFloat] = []
        let i0 = nearest(ctl[1]), i1 = nearest(ctl[3])
        do {
            var sum: CGFloat = 0
            let span = max(1, i1 - i0)
            turned.reserveCapacity(span + 1)
            for k in 0...span {
                let u = CGFloat(k) / CGFloat(span)
                let ramp = smooth(u / 0.12) * smooth((1 - u) / 0.12)
                let dip = 1 - 0.4 * exp(-pow((u - 0.5) / 0.2, 2))
                sum += ramp * dip
                turned.append(sum)
            }
            if sum > 0 { turned = turned.map { $0 / sum } }
        }
        /// How far the loops have turned (0…1) at sample i: read straight off the table, one entry per
        /// sample, so no two samples share an angle (that zigzagged the line).
        func even(_ i: Int) -> CGFloat {
            guard i > i0 else { return 0 }
            guard i < i1 else { return 1 }
            return turned[i - i0]
        }
        let d0 = dir(i0), d1 = dir(i1)
        // The loops are ellipses (wider by `base`) tilted 30° clockwise, turning with the line. Start and
        // stop each where the ellipse runs the road's way: (-base·sin a, cos a / base), tilted, ∥ road.
        let base: CGFloat = 1.15
        let tilt = -CGFloat.pi / 6 + q * .pi / 2, tc = cos(tilt), ts = sin(tilt)
        func along(_ d: CGVector) -> CGFloat {
            let x = d.dx * tc + d.dy * ts, y = -d.dx * ts + d.dy * tc
            return atan2(-x / base, y * base)
        }
        let a0 = along(d0)
        var a1 = along(d1)
        while a1 < a0 + 2 * .pi * 3.2 { a1 += 2 * .pi }
        var p: [CGPoint] = []
        p.reserveCapacity(n)
        for (i, r) in road.enumerated() {
            let u = CGFloat(i - i0) / CGFloat(max(1, i1 - i0)), uu = min(1, max(0, u))
            let a = a0 + (a1 - a0) * even(i)
            let loopy = smooth(u * 3) * (1 - smooth((u - 0.66) * 3))
            let radius = 56 * (1 + loopy * (0.32 * sin(uu * 9 + 1) + 0.14 * sin(uu * 23)))
            let stretch = base + loopy * 0.2 * sin(uu * 7.3)
            let ex = radius * stretch * cos(a), ey = radius / stretch * sin(a)
            let calm = 1 - smooth(u * 4) * (1 - smooth((u - 0.75) * 4))
            let wave = (13 + 4 * sway) * sin(CGFloat(i) / CGFloat(Self.samples) * 2 * .pi * 8.3 + sway * 1.3) * calm
            let d = dir(i)
            let x = r.x + ex * tc - ey * ts + 14 * sin(uu * 3.1) * loopy - d.dy * wave
            let y = r.y + ex * ts + ey * tc + 24 * sin(uu * 3.7 + 2) * loopy + d.dx * wave
            p.append(CGPoint(x: x, y: y))
        }
        return p
    }

    #if UNSPOOL_HARNESS
    func animationInfo() -> String {
        let pr = thread.presentation()
        return "keys \(thread.animationKeys() ?? []) start \(pr?.strokeStart ?? -1) end \(pr?.strokeEnd ?? -1)"
    }
    /// The line's points right now (for finding kinks).
    func points() -> [CGPoint] {
        var out: [CGPoint] = []
        (thread.presentation()?.path ?? path(turns: turns)).applyWithBlock { e in
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint: out.append(e.pointee.points[0])
            case .addQuadCurveToPoint: out.append(e.pointee.points[1])
            case .addCurveToPoint: out.append(e.pointee.points[2])
            default: break
            }
        }
        // Only the stretch that shows.
        let pr = thread.presentation() ?? thread
        var lens: [CGFloat] = [0]
        for i in 1..<max(out.count, 1) { lens.append(lens[i - 1] + hypot(out[i].x - out[i - 1].x, out[i].y - out[i - 1].y)) }
        let total = lens.last ?? 0
        return zip(out, lens).filter { $0.1 >= total * pr.strokeStart && $0.1 <= total * pr.strokeEnd }.map(\.0)
    }
    #endif

    private func startSway() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let sway = CABasicAnimation(keyPath: "path")
        sway.fromValue = path(turns: turns)
        sway.toValue = path(turns: turns, sway: 1)
        sway.duration = 5
        sway.autoreverses = true
        sway.repeatCount = .infinity
        sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        thread.add(sway, forKey: "sway")
    }

    private func rebuild() {
        guard bounds.width > 0 else { return }
        recolor()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        thread.frame = bounds
        thread.removeAllAnimations()
        thread.path = path(turns: turns)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { drawn = true; return }
        if !drawn {
            drawn = true
            let run = CABasicAnimation(keyPath: "strokeEnd")
            run.fromValue = 0
            run.toValue = 1
            run.duration = 2.6
            run.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            thread.add(run, forKey: "draw")
        }
        startSway()
    }
}
