// TableStructure.swift
//
// Rows and columns of a table drawn as a grid: the table items of the context menu (insert / delete a row or a column, a column's alignment) and
// Backspace in an empty row (TableEditing.swift).
//
// A column edit rebuilds each row from the text between its pipes (GridRowText), so what is in the cells, the indentation, the spaces after the last
// pipe, the line breaks and the rows' own spacing stay as they were; the whole table is one change and one undo step. A row needs its outer pipes
// where it would otherwise lose a cell or stop being a row: a blank first or last cell, a single cell.

import AppKit

/// A table row as the text between its pipes.
struct GridRowText {
    var prefix: String          // before the leading pipe (or the first cell): indentation
    var leading: Bool
    var spans: [String]         // the cells, their padding included
    var trailing: Bool
    var suffix: String          // after the trailing pipe (or the last cell): spaces, the line break
    let kind: TableRenderRow.Kind

    /// `line`: the row's line, its line break included.
    init?(_ text: NSString, line: NSRange, row: TableRenderRow) {
        guard !row.spanStarts.isEmpty, row.spanStarts.count == row.spanEnds.count else { return nil }
        let s0 = line.location + row.spanStarts[0], end = line.location + row.spanEnds[row.spanEnds.count - 1]
        leading = s0 > line.location && text.character(at: s0 - 1) == 0x7C
        trailing = end < NSMaxRange(line) && text.character(at: end) == 0x7C
        let first = leading ? s0 - 1 : s0, last = trailing ? end + 1 : end
        prefix = text.substring(with: NSRange(location: line.location, length: first - line.location))
        suffix = text.substring(with: NSRange(location: last, length: NSMaxRange(line) - last))
        spans = zip(row.spanStarts, row.spanEnds).map { text.substring(with: NSRange(location: line.location + $0, length: $1 - $0)) }
        kind = row.kind
    }

    var text: String { prefix + (leading ? "|" : "") + spans.joined(separator: "|") + (trailing ? "|" : "") + suffix }

    /// Where cell `k` starts in `text` (UTF-16).
    func start(of k: Int) -> Int {
        var n = (prefix as NSString).length + (leading ? 1 : 0)
        for i in 0..<min(k, spans.count) { n += (spans[i] as NSString).length + 1 }
        return n
    }

    /// The outer pipes a row needs after its cells changed.
    mutating func addNeededPipes() {
        let blank = { (s: String) in s.allSatisfy { $0 == " " || $0 == "\t" } }
        if spans.count == 1 && !leading && !trailing { leading = true; trailing = true }
        if !leading, let f = spans.first, blank(f) { leading = true }
        if !trailing, let l = spans.last, blank(l) { trailing = true }
    }
}

extension EditorViewController {

    /// The table around `place` as rows of text, its range, and the row of `place`.
    func gridTableRows(_ place: GridPlace) -> (range: NSRange, rows: [GridRowText], current: Int)? {
        let text = storage.string as NSString
        guard let extent = tableExtent(at: place.line.location) else { return nil }
        var rows: [GridRowText] = []
        var current = -1
        var pos = extent.location
        while pos < NSMaxRange(extent) {
            let line = text.lineRange(for: NSRange(location: pos, length: 0))
            guard let row = storage.attribute(.luftigTableRow, at: line.location, effectiveRange: nil) as? TableRenderRow,
                  let r = GridRowText(text, line: line, row: row) else { return nil }
            if line.location == place.line.location { current = rows.count }
            rows.append(r)
            pos = NSMaxRange(line)
        }
        guard current >= 0, rows.count >= 2, rows[1].kind == .delimiter else { return nil }
        return (extent, rows, current)
    }

    /// Writes `rows` over the table (one change), the caret in cell `column` of row `caretRow`: `offset` into the cell's text with its padding, or at
    /// the start of its text (nil).
    private func gridWriteTable(_ range: NSRange, _ rows: [GridRowText], caretRow: Int, column: Int, offset: Int?, actionName: String) {
        var caret = range.location
        for n in 0..<caretRow { caret += (rows[n].text as NSString).length }
        let row = rows[caretRow]
        let k = max(0, min(column, row.spans.count - 1))
        let span = row.spans[k]
        let padding = (String(span.prefix { $0 == " " || $0 == "\t" }) as NSString).length
        caret += row.start(of: k) + min((span as NSString).length, offset ?? padding)
        applyingGridEdit = true
        defer { applyingGridEdit = false }
        apply(TextChange(range: range, replacement: rows.map(\.text).joined(), selection: NSRange(location: caret, length: 0)), actionName: actionName)
    }

    /// An empty column left or right of `place`'s, the caret in its cell.
    func gridInsertColumn(_ place: GridPlace, right: Bool) {
        guard var t = gridTableRows(place) else { NSSound.beep(); return }
        let i = place.cell + (right ? 1 : 0)
        let spaced = t.rows[1].spans.contains { $0.hasPrefix(" ") }
        for n in t.rows.indices where i <= t.rows[n].spans.count {         // (a shorter row has no cell there or after it: nothing moves)
            t.rows[n].spans.insert(t.rows[n].kind == .delimiter ? (spaced ? " --- " : "---") : "  ", at: i)
            t.rows[n].addNeededPipes()
        }
        gridWriteTable(t.range, t.rows, caretRow: t.current, column: i, offset: 1, actionName: "Insert Column")
    }

    /// Takes out `place`'s column (not the last one), the caret in the column that takes its place.
    func gridDeleteColumn(_ place: GridPlace) {
        guard var t = gridTableRows(place), t.rows[0].spans.count > 1 else { NSSound.beep(); return }
        let k = place.cell
        for n in t.rows.indices where k < t.rows[n].spans.count {
            t.rows[n].spans.remove(at: k)
            if t.rows[n].spans.isEmpty { t.rows[n].spans = ["  "] }
            t.rows[n].addNeededPipes()
        }
        gridWriteTable(t.range, t.rows, caretRow: t.current, column: k, offset: nil, actionName: "Delete Column")
    }

    /// Sets the alignment of `place`'s column in the delimiter row (left: no colons), keeping its padding and dashes; the caret stays in its cell.
    func gridAlignColumn(_ place: GridPlace, _ alignment: NSTextAlignment) {
        guard var t = gridTableRows(place), place.cell < t.rows[1].spans.count else { NSSound.beep(); return }
        let span = t.rows[1].spans[place.cell]
        let isPad = { (c: Character) in c == " " || c == "\t" }
        let lead = String(span.prefix(while: isPad)), trail = String(span.reversed().prefix(while: isPad).reversed())
        let dashes = max(1, span.filter { $0 == "-" }.count)
        let core = (alignment == .center ? ":" : "") + String(repeating: "-", count: dashes) + (alignment == .right || alignment == .center ? ":" : "")
        let current = place.cell < place.row.layouts.count ? place.row.layouts[place.cell].alignment : .left
        guard current != alignment else { return }
        t.rows[1].spans[place.cell] = lead + core + trail
        let offset = textView.selectedRange().location - place.line.location - place.row.spanStarts[place.cell]
        gridWriteTable(t.range, t.rows, caretRow: t.current, column: place.cell, offset: offset, actionName: "Align Column")
    }

    /// Takes out `place`'s row (a body row). The caret: at the end of the row above (`toPreviousEnd`: Backspace), else in the same column of the row
    /// below, or of the row above at the table's end.
    func gridDeleteRow(_ place: GridPlace, toPreviousEnd: Bool) -> Bool {
        guard place.row.kind == .body, let above = gridRowLine(before: place.line), let up = gridRow(above) else { NSSound.beep(); return true }
        let caret: Int
        if !toPreviousEnd, let below = gridRowLine(after: place.line), let down = gridRow(below) {
            caret = place.line.location + down.cellEnds[min(place.cell, down.cellEnds.count - 1)]          // (the row below moves up into its place)
        } else {
            caret = above.location + (toPreviousEnd ? up.cellEnds.last ?? 0 : up.cellEnds[min(place.cell, up.cellEnds.count - 1)])
        }
        applyingGridEdit = true
        defer { applyingGridEdit = false }
        apply(TextChange(range: place.line, replacement: "", selection: NSRange(location: caret, length: 0)), actionName: "Delete Row")
        return true
    }

    // MARK: the context menu

    /// The table items for a right click over a table drawn as a grid (nil: not over one). The caret goes to the cell under the click (unless the click
    /// is in the selection); the items act on the caret's cell.
    func gridMenuItems(_ event: NSEvent) -> [NSMenuItem]? {
        guard provider.tables.editInGrid, textView.isEditable else { return nil }
        guard let hit = gridHit(textView.convert(event.locationInWindow, from: nil)) else { return nil }
        let sel = textView.selectedRange()
        if !(sel.length > 0 && hit >= sel.location && hit <= NSMaxRange(sel)) { textView.setSelectedRange(NSRange(location: hit, length: 0)) }
        guard gridPlace(at: textView.selectedRange().location) != nil else { return nil }
        func item(_ title: String, _ action: Selector?, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.tag = tag
            i.identifier = Self.gridMenuItem
            return i
        }
        let align = item("Align Column", nil)
        align.submenu = NSMenu(title: "Align Column")
        for (title, a) in [("Left", NSTextAlignment.left), ("Center", .center), ("Right", .right)] {
            align.submenu?.addItem(item(title, #selector(luftigAlignColumn(_:)), tag: a.rawValue))
        }
        let separator = NSMenuItem.separator()
        separator.identifier = Self.gridMenuItem
        return [item("Insert Row Above", #selector(luftigInsertRowAbove(_:))), item("Insert Row Below", #selector(luftigInsertRowBelow(_:))),
                item("Delete Row", #selector(luftigDeleteRow(_:))), separator,
                item("Insert Column Left", #selector(luftigInsertColumnLeft(_:))), item("Insert Column Right", #selector(luftigInsertColumnRight(_:))),
                item("Delete Column", #selector(luftigDeleteColumn(_:))), align]
    }
    static let gridMenuItem = NSUserInterfaceItemIdentifier("luftig.table")

    private var gridCaretPlace: GridPlace? { gridPlace(at: textView.selectedRange().location) }

    @objc func luftigInsertRowAbove(_ sender: Any?) { if let p = gridCaretPlace { _ = gridAddRow(after: p, above: true, column: p.cell) } }
    @objc func luftigInsertRowBelow(_ sender: Any?) { if let p = gridCaretPlace { _ = gridAddRow(after: p, column: p.cell) } }
    @objc func luftigDeleteRow(_ sender: Any?) { if let p = gridCaretPlace { _ = gridDeleteRow(p, toPreviousEnd: false) } }
    @objc func luftigInsertColumnLeft(_ sender: Any?) { if let p = gridCaretPlace { gridInsertColumn(p, right: false) } }
    @objc func luftigInsertColumnRight(_ sender: Any?) { if let p = gridCaretPlace { gridInsertColumn(p, right: true) } }
    @objc func luftigDeleteColumn(_ sender: Any?) { if let p = gridCaretPlace { gridDeleteColumn(p) } }
    @objc func luftigAlignColumn(_ sender: Any?) {
        guard let p = gridCaretPlace, let tag = (sender as? NSMenuItem)?.tag, let a = NSTextAlignment(rawValue: tag) else { return }
        gridAlignColumn(p, a)
    }

    /// validateMenuItem for the table items (nil: not one of them).
    func validateGridMenuItem(_ item: NSMenuItem) -> Bool? {
        let place = textView.isEditable ? gridCaretPlace : nil
        switch item.action {
        case #selector(luftigInsertRowAbove(_:)), #selector(luftigDeleteRow(_:)): return place?.row.kind == .body
        case #selector(luftigInsertRowBelow(_:)), #selector(luftigInsertColumnLeft(_:)), #selector(luftigInsertColumnRight(_:)): return place != nil
        case #selector(luftigDeleteColumn(_:)): return (place?.row.edges.count ?? 0) > 2
        case #selector(luftigAlignColumn(_:)):
            guard let p = place else { return false }
            let current = p.cell < p.row.layouts.count ? p.row.layouts[p.cell].alignment : .left
            item.state = current.rawValue == item.tag ? .on : .off
            return true
        default: return nil
        }
    }
}
