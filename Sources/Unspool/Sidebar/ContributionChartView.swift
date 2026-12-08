import AppKit
import UnspoolCore

/// GitHub-style grid: one square per day for the last 26 weeks. Words (darker = more), mood
/// (red → gray → green) or a habit (done or not).
final class ContributionChartView: NSView {
    enum Style {
        case words
        /// "yyyy-MM-dd" → that day's average mood, -1…1.
        case mood([String: Double])
        /// Days the habit was done.
        case habit(Set<String>)
        /// A measured habit: "yyyy-MM-dd" → value, drawn as a line, with the goal dashed.
        case line([String: Double], goal: Double?)
    }

    private var isLine: Bool { if case .line = style { true } else { false } }
    var log = ActivityLog() { didSet { needsDisplay = true } }
    var style = Style.words { didSet { needsDisplay = true } }
    var selection: ClosedRange<Date>? { didSet { needsDisplay = true } }
    /// The day clicked, whether shift was down, and its square (for a menu).
    var onSelect: ((Date, _ extend: Bool, _ square: NSRect) -> Void)?
    var onHover: ((Date?) -> Void)?

    let weeks = 26
    private let gap: CGFloat = 2
    private let monthRow: CGFloat = 14
    private var area: NSTrackingArea?
    private let calendar = Calendar.current

    override var isFlipped: Bool { true }

    private var cell: CGFloat { floor((bounds.width - CGFloat(weeks - 1) * gap) / CGFloat(weeks)) }

    static func height(forWidth width: CGFloat) -> CGFloat {
        let cell = floor((width - 25 * 2) / 26)
        return 14 + 7 * cell + 6 * 2
    }

    /// First day shown: the start of the week 25 weeks before this one.
    private var firstDay: Date {
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        let thisWeek = calendar.date(byAdding: .day, value: -offset, to: today)!
        return calendar.date(byAdding: .day, value: -7 * (weeks - 1), to: thisWeek)!
    }

    private func date(col: Int, row: Int) -> Date {
        calendar.date(byAdding: .day, value: col * 7 + row, to: firstDay)!
    }

    private func rect(col: Int, row: Int) -> NSRect {
        let c = cell
        return NSRect(x: CGFloat(col) * (c + gap), y: monthRow + CGFloat(row) * (c + gap), width: c, height: c)
    }

    #if UNSPOOL_HARNESS
    func debugRect(daysAgo: Int) -> NSRect? {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
        for col in 0..<weeks { for row in 0..<7 where calendar.isDate(date(col: col, row: row), inSameDayAs: day) { return rect(col: col, row: row) } }
        return nil
    }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        let today = calendar.startOfDay(for: Date())
        let monthAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: Theme.secondary]
        var lastMonth = -1
        var lastLabelX: CGFloat = -100
        let symbols = calendar.shortMonthSymbols

        for col in 0..<weeks {
            let top = date(col: col, row: 0)
            let month = calendar.component(.month, from: top)
            let x = CGFloat(col) * (cell + gap)
            let label = symbols[month - 1] as NSString
            if month != lastMonth, x - lastLabelX > 24 {
                // A month starting in the last columns is pulled left so it isn't cut off.
                let lx = min(x, bounds.width - label.size(withAttributes: monthAttrs).width)
                label.draw(at: NSPoint(x: lx, y: 0), withAttributes: monthAttrs)
                lastLabelX = x
            }
            lastMonth = month
            if isLine { continue }
            for row in 0..<7 {
                let day = date(col: col, row: row)
                if day > today { continue }
                let r = rect(col: col, row: row)
                color(for: day).setFill()
                let path = NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
                path.fill()
                let selected = selection.map { $0.contains(day) } ?? false
                if selected || day == today {
                    (selected ? Theme.hover : Theme.secondary).setStroke()
                    let outline = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
                    outline.lineWidth = selected ? 1.2 : 0.8
                    outline.stroke()
                }
            }
        }
        if case .line(let values, let goal) = style { drawLine(values, goal: goal) }
    }

    private var dayCount: Int { weeks * 7 }

    private func x(forDayIndex i: Int) -> CGFloat {
        3 + CGFloat(i) / CGFloat(dayCount - 1) * (bounds.width - 6)
    }

    /// The values across the same 26 weeks as the grid, the goal as a faint dashed line.
    private func drawLine(_ values: [String: Double], goal: Double?) {
        let plot = NSRect(x: 0, y: monthRow + 6, width: bounds.width, height: bounds.height - monthRow - 12)
        // A faint floor so an empty chart still reads as a chart.
        Theme.chartLevels[0].setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: plot.maxY + 4, width: bounds.width, height: 1), xRadius: 0.5, yRadius: 0.5).fill()
        var points: [(Int, Double)] = []
        for i in 0..<dayCount {
            let d = calendar.date(byAdding: .day, value: i, to: firstDay)!
            if let v = values[ActivityLog.dayKey(d, calendar: calendar)] { points.append((i, v)) }
        }
        var all = points.map(\.1)
        if let goal { all.append(goal) }
        guard let lo0 = all.min(), let hi0 = all.max() else { return }
        let pad = max((hi0 - lo0) * 0.12, 0.5)
        let lo = lo0 - pad, hi = hi0 + pad
        func y(_ v: Double) -> CGFloat { plot.maxY - CGFloat((v - lo) / (hi - lo)) * plot.height }

        if let goal {
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: 0, y: y(goal)))
            dash.line(to: NSPoint(x: bounds.width, y: y(goal)))
            dash.setLineDash([3, 3], count: 2, phase: 0)
            dash.lineWidth = 1
            Theme.tertiary.setStroke()
            dash.stroke()
        }
        let color = Theme.chartLevels[4]
        if points.count > 1 {
            let path = NSBezierPath()
            for (n, p) in points.enumerated() {
                let pt = NSPoint(x: x(forDayIndex: p.0), y: y(p.1))
                n == 0 ? path.move(to: pt) : path.line(to: pt)
            }
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }
        color.setFill()
        for (n, p) in points.enumerated() {
            let r: CGFloat = n == points.count - 1 ? 3 : 1.8
            NSBezierPath(ovalIn: NSRect(x: x(forDayIndex: p.0) - r, y: y(p.1) - r, width: r * 2, height: r * 2)).fill()
        }
        if let hover = hoverIndex {
            Theme.tertiary.withAlphaComponent(0.6).setFill()
            NSRect(x: x(forDayIndex: hover) - 0.5, y: plot.minY - 4, width: 1, height: plot.height + 8).fill()
        }
    }

    private var hoverIndex: Int? { didSet { if oldValue != hoverIndex, isLine { needsDisplay = true } } }

    private func lineIndex(at point: NSPoint) -> Int? {
        guard point.y >= monthRow, bounds.width > 6 else { return nil }
        let i = Int(((point.x - 3) / (bounds.width - 6) * CGFloat(dayCount - 1)).rounded())
        guard (0..<dayCount).contains(i) else { return nil }
        let d = calendar.date(byAdding: .day, value: i, to: firstDay)!
        return d > Date() ? nil : i
    }

    private func color(for day: Date) -> NSColor {
        switch style {
        case .words:
            return Theme.chartLevels[ActivityLog.level(forWords: log.words(on: day, calendar: calendar))]
        case .habit(let days):
            return days.contains(ActivityLog.dayKey(day, calendar: calendar)) ? Theme.chartLevels[4] : Theme.chartLevels[0]
        case .mood(let days):
            guard let v = days[ActivityLog.dayKey(day, calendar: calendar)] else { return Theme.chartLevels[0] }
            return Theme.moodColor(v)
        case .line:
            return Theme.chartLevels[0]
        }
    }

    private func day(at point: NSPoint) -> Date? {
        if isLine { return lineIndex(at: point).map { calendar.date(byAdding: .day, value: $0, to: firstDay)! } }
        let c = cell + gap
        guard point.y >= monthRow else { return nil }
        let col = Int(point.x / c)
        let row = Int((point.y - monthRow) / c)
        guard (0..<weeks).contains(col), (0..<7).contains(row) else { return nil }
        let d = date(col: col, row: row)
        return d > Date() ? nil : d
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self)
        addTrackingArea(a)
        area = a
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoverIndex = isLine ? lineIndex(at: p) : nil
        onHover?(day(at: p))
    }
    override func mouseExited(with event: NSEvent) { hoverIndex = nil; onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let d = day(at: p) else { return }
        if isLine { onSelect?(d, false, NSRect(x: p.x, y: p.y, width: 1, height: 1)); return }
        let c = cell + gap
        onSelect?(d, event.modifierFlags.contains(.shift), rect(col: Int(p.x / c), row: Int((p.y - monthRow) / c)))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
