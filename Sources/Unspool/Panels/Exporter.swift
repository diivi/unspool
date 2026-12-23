import AppKit
import UniformTypeIdentifiers
import UnspoolCore

/// Print and export: a note (or every note in a date range) laid out like the editor shows it, on
/// light paper, with its pictures, cards and tables; or a note as Markdown with its attachments.
@MainActor
enum Exporter {
    /// A page-wide copy of the editor showing `notes` one after another (each with its name and date
    /// when there's more than one), markup hidden.
    static func page(_ notes: [(name: String, date: Date, body: String)], vault: Vault, width: CGFloat) -> NSTextView {
        let styler = MarkdownStyler()
        let hider = MarkupHider()
        hider.enabled = Settings.hideMarkup && Settings.liveMarkdown
        let tv = EditorTextView(usingTextLayoutManager: false)
        tv.frame = NSRect(x: 0, y: 0, width: width, height: 100)
        tv.appearance = NSAppearance(named: .aqua)
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.layoutManager?.delegate = hider
        objc_setAssociatedObject(tv, &hiderKey, hider, .OBJC_ASSOCIATION_RETAIN)
        let storage = tv.textStorage!
        let all = NSMutableAttributedString()
        for (i, note) in notes.enumerated() {
            let part = NSMutableAttributedString(attributedString: DocumentCodec.attributed(fromMarkdown: note.body, vault: vault, attributes: styler.baseAttributes))
            let mark = NSTextStorage(attributedString: part)
            styler.styleAll(mark)
            if notes.count > 1 || i > 0 {
                let title = NSMutableAttributedString(string: note.name + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: styler.baseFont.pointSize * 1.4, weight: .bold), .foregroundColor: Theme.text,
                    .paragraphStyle: styler.paragraph,
                ])
                title.append(NSAttributedString(string: note.date.formatted(date: .complete, time: .shortened) + "\n\n", attributes: [
                    .font: NSFont.systemFont(ofSize: styler.baseFont.pointSize * 0.75), .foregroundColor: Theme.secondary,
                    .paragraphStyle: styler.paragraph,
                ]))
                if i > 0 { all.append(NSAttributedString(string: "\n\n", attributes: styler.baseAttributes)) }
                all.append(title)
            }
            all.append(mark)
        }
        storage.setAttributedString(all)
        tv.sizeToFit()
        return tv
    }

    nonisolated(unsafe) private static var hiderKey = 0

    private static func printInfo() -> NSPrintInfo {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 60
        info.rightMargin = 60
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    private static func width(_ info: NSPrintInfo) -> CGFloat { info.paperSize.width - info.leftMargin - info.rightMargin }

    static func printNotes(_ notes: [(name: String, date: Date, body: String)], vault: Vault, in window: NSWindow?) {
        let info = printInfo()
        let view = page(notes, vault: vault, width: width(info))
        let op = NSPrintOperation(view: view, printInfo: info)
        op.jobTitle = notes.count == 1 ? notes[0].name : "Journal"
        if let window { op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
    }

    static func pdf(_ notes: [(name: String, date: Date, body: String)], vault: Vault, to url: URL) -> Bool {
        let info = printInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let view = page(notes, vault: vault, width: width(info))
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        return op.run()
    }

    /// The note's .md with every file it embeds copied into an attachments folder beside it.
    static func markdown(name: String, text: String, embeds: Set<String>, vault: Vault, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        guard !embeds.isEmpty else { return }
        let dir = url.deletingLastPathComponent().appendingPathComponent("attachments")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for e in embeds {
            let from = vault.attachmentURL(named: e), to = dir.appendingPathComponent(e)
            if FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) {
                try? FileManager.default.copyItem(at: from, to: to)
            }
        }
    }
}

/// From / To date pickers under the save panel of Export Journal as PDF.
final class DateRangeAccessory: NSView {
    let from = NSDatePicker()
    let to = NSDatePicker()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 44))
        let cal = Calendar.current
        for p in [from, to] {
            p.datePickerElements = .yearMonthDay
            p.datePickerStyle = .textFieldAndStepper
        }
        from.dateValue = cal.dateInterval(of: .month, for: Date())?.start ?? Date()
        to.dateValue = Date()
        let stack = NSStackView(views: [NSTextField(labelWithString: "From"), from, NSTextField(labelWithString: "to"), to])
        stack.spacing = 8
        stack.frame = bounds
        stack.autoresizingMask = [.width, .height]
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        addSubview(stack)
    }

    required init?(coder: NSCoder) { fatalError() }
}
