import AppKit

/// Markdown tables: Format › Table inserts one; Tab and ⇧Tab move between cells (Tab in the last
/// cell adds a row); Add/Delete Row and Column work on the table the caret is in.
extension EditorViewController {
    private var ns: NSString { textView.string as NSString }

    /// The table around the caret: its lines (header, |---|, rows) and which line and cell the caret is in.
    private func tableAtCaret() -> (lines: [NSRange], line: Int, cell: Int)? {
        let caret = textView.selectedRange().location
        let block = MarkdownStyler.widenToTables(ns, ns.lineRange(for: NSRange(location: min(caret, max(0, ns.length - 1)), length: 0)))
        guard ns.length > 0, let lines = MarkdownStyler.tables(in: ns, range: block).first,
              let line = lines.firstIndex(where: { NSLocationInRange(caret, $0) || (caret == NSMaxRange($0) && caret == ns.length) }) else { return nil }
        let cells = MarkdownStyler.cells(in: ns, row: lines[line])
        let cell = cells.firstIndex { caret >= $0.location && caret <= NSMaxRange($0) } ?? max(0, cells.count - 1)
        return (lines, line, cell)
    }

    private func rowText(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }

    @objc func insertTable(_ sender: Any?) {
        let table = "| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n|  |  |  |"
        insertLine(table)
        // Select the first heading so typing names it.
        let r = ns.range(of: "Column 1", options: .backwards, range: NSRange(location: 0, length: textView.selectedRange().location))
        if r.location != NSNotFound { textView.setSelectedRange(r) }
    }

    /// Tab / ⇧Tab inside a table: the next or previous cell, its text selected. Returns false outside tables.
    func moveInTable(forward: Bool) -> Bool {
        guard let (lines, line, cell) = tableAtCaret() else { return false }
        var order: [NSRange] = []
        for (i, l) in lines.enumerated() where i != 1 { order.append(contentsOf: MarkdownStyler.cells(in: ns, row: l)) }
        let here = MarkdownStyler.cells(in: ns, row: lines[line])
        guard cell < here.count, let at = order.firstIndex(of: here[cell]) else { return false }
        let next = at + (forward ? 1 : -1)
        if next >= order.count {
            addRow(after: lines.count - 1, in: lines)
            return true
        }
        guard next >= 0 else { return true }
        select(cell: order[next])
        return true
    }

    /// Puts the caret on a cell's text (selected), or in the middle of an empty cell.
    private func select(cell: NSRange) {
        let text = ns.substring(with: cell)
        let lead = text.prefix { $0 == " " }.count
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let start = cell.location + min(lead, cell.length)
        textView.setSelectedRange(NSRange(location: trimmed.isEmpty ? cell.location + min(1, cell.length) : start, length: (trimmed as NSString).length))
    }

    private func addRow(after index: Int, in lines: [NSRange]) {
        let columns = MarkdownStyler.cells(in: ns, row: lines[0]).count
        let line = lines[max(index, 1)]
        let end = ns.character(at: NSMaxRange(line) - 1) == 10 ? NSMaxRange(line) - 1 : NSMaxRange(line)
        let row = "\n" + rowText(Array(repeating: "", count: columns))
        textView.replace(NSRange(location: end, length: 0), with: NSAttributedString(string: row, attributes: styler.baseAttributes), selectAfter: false)
        textView.setSelectedRange(NSRange(location: end + 3, length: 0))
    }

    @objc func addTableRow(_ sender: Any?) {
        guard let (lines, line, _) = tableAtCaret() else { return NSSound.beep() }
        addRow(after: line, in: lines)
    }

    @objc func deleteTableRow(_ sender: Any?) {
        guard let (lines, line, _) = tableAtCaret(), line >= 2 else { return NSSound.beep() }
        var r = lines[line]
        if ns.character(at: NSMaxRange(r) - 1) != 10, r.location > 0 { r = NSRange(location: r.location - 1, length: r.length + 1) }
        textView.replace(r, with: NSAttributedString(string: ""), selectAfter: false)
        textView.setSelectedRange(NSRange(location: min(r.location, ns.length), length: 0))
    }

    /// Rewrites every line of the table with `change` applied to its cells (the |---| line too).
    private func rewriteTable(_ lines: [NSRange], _ change: (_ cells: inout [String], _ isRule: Bool) -> Void) {
        var out: [String] = []
        for (i, l) in lines.enumerated() {
            var cells = MarkdownStyler.cells(in: ns, row: l).map { ns.substring(with: $0).trimmingCharacters(in: .whitespaces) }
            change(&cells, i == 1)
            out.append(rowText(cells))
        }
        let first = lines[0].location
        var last = NSMaxRange(lines[lines.count - 1])
        if last > first, ns.character(at: last - 1) == 10 { last -= 1 }
        textView.replace(NSRange(location: first, length: last - first),
                         with: NSAttributedString(string: out.joined(separator: "\n"), attributes: styler.baseAttributes), selectAfter: false)
    }

    @objc func addTableColumn(_ sender: Any?) {
        guard let (lines, line, cell) = tableAtCaret() else { return NSSound.beep() }
        rewriteTable(lines) { cells, rule in cells.insert(rule ? "---" : "", at: min(cell + 1, cells.count)) }
        // Into the new column, on the caret's row.
        if let again = tableAtCaret(), line < again.lines.count {
            let cells = MarkdownStyler.cells(in: ns, row: again.lines[line])
            if cell + 1 < cells.count { select(cell: cells[cell + 1]) }
        }
    }

    @objc func deleteTableColumn(_ sender: Any?) {
        guard let (lines, _, cell) = tableAtCaret(), MarkdownStyler.cells(in: ns, row: lines[0]).count > 1 else { return NSSound.beep() }
        let caret = lines[0].location
        rewriteTable(lines) { cells, _ in if cell < cells.count { cells.remove(at: cell) } }
        textView.setSelectedRange(NSRange(location: caret + 2, length: 0))
    }

    var isInTable: Bool { tableAtCaret() != nil }
}
