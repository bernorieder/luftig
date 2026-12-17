import AppKit

// Editing a table in its grid (TableAligner.editInGrid).
//
// While the caret or an end of the selection is in a table, the table stays a grid, but each cell shows its Markdown exactly as it is in the line
// (TableRenderRow.raw: the markers dimmed, nothing left out), so a position in a cell IS a position in the text: typing, deleting, pasting, undo,
// saving, Copy and Export all work on the Markdown as before. What the text view cannot do for hidden glyphs, the editor does here:
//
//   * the caret and the selection are drawn in the cells (LuftigLayoutManager.drawTableRows), from each cell's own layout (CellLayout), which is also
//     what draws the cell's text; the caret blinks on a timer of its own (LuftigEditorTextView);
//   * a click (and a drag, a double click for a word, a triple click for the cell) lands on the character under the mouse (`gridMouseDown`);
//   * ← → move through a cell's text and on into the next cell (over the pipes and the padding), ↑ ↓ move between the lines of a wrapped cell and
//     then to the same column of the row above or below, ⌘← ⌘→ go to the start and the end of the cell, Tab and ⇧Tab to the next and the previous
//     cell (Tab in the last cell adds a row), Return adds a row below;
//   * Backspace in the first cell of an empty row deletes the row (TableStructure.swift, with the context menu's row and column items);
//   * otherwise Backspace at the start of a cell and Delete at its end do nothing (they would merge two cells); a typed or pasted `|` becomes `\|` and a line
//     break a space (they would split the row); deleting or typing over a selection that spans cells empties those cells and keeps the pipes; an
//     escaped `\|` is one character for the caret and Backspace, and backslashes written before a pipe never change whether it separates cells;
//   * a caret that lands outside a cell's text by other means (a word move, Find, an undo) is put back into the cell (`gridNormalizeSelection`);
//   * an input method's marked text is underlined in its cell, and its window opens at the caret (LuftigEditorTextView.firstRect);
//   * Esc shows the table's Markdown (aligned) until the caret leaves it or Esc is pressed again.

// MARK: - one cell's layout

/// A cell's text laid out at its column's width (TextKit 1, no padding): its height, its drawing, the caret's place and the character under a point.
/// The height is measured when the row is built (string drawing's own layout, as cheap as before); the layout itself is made when the cell is first
/// drawn or asked (a table of thousands of rows builds them only for the rows that are shown).
final class CellLayout {
    let text: NSAttributedString
    let width: CGFloat
    let lineHeight: CGFloat
    let alignment: NSTextAlignment
    let height: CGFloat

    /// `oneLine`: the text is known to fit the width on one line (its column kept its natural width): no measuring.
    init(_ text: NSAttributedString, width: CGFloat, lineHeight: CGFloat, alignment: NSTextAlignment, oneLine: Bool = false) {
        self.text = text
        self.width = width; self.lineHeight = lineHeight; self.alignment = alignment
        height = text.length == 0 || oneLine ? lineHeight
               : ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
    }

    private lazy var parts: (storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer) = {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return (storage, layoutManager, container)
    }()
    private var storage: NSTextStorage { parts.storage }
    private var layoutManager: NSLayoutManager { parts.layoutManager }
    private var container: NSTextContainer { parts.container }

    var length: Int { text.length }

    func draw(at origin: CGPoint) {
        guard text.length > 0 else { return }
        let glyphs = layoutManager.glyphRange(for: container)
        layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }

    /// The caret before character `offset` (0 ... length), relative to the layout's origin: 1 pt wide, its line's height.
    func caretRect(_ offset: Int) -> CGRect {
        guard text.length > 0 else {
            let x: CGFloat = alignment == .center ? (width / 2).rounded() : (alignment == .right ? width - 1 : 0)
            return CGRect(x: x, y: 0, width: 1, height: lineHeight)
        }
        let off = min(max(0, offset), storage.length)
        if off < storage.length {
            let g = layoutManager.glyphIndexForCharacter(at: off)
            let frag = layoutManager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = layoutManager.location(forGlyphAt: g)
            return CGRect(x: frag.minX + loc.x, y: frag.minY, width: 1, height: frag.height)
        }
        let g = layoutManager.glyphIndexForCharacter(at: off - 1)
        let frag = layoutManager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let r = layoutManager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container)
        return CGRect(x: min(r.maxX, width), y: frag.minY, width: 1, height: frag.height)
    }

    /// The character offset (0 ... length) closest to `p`, relative to the layout's origin.
    func offset(at p: CGPoint) -> Int {
        guard text.length > 0 else { return 0 }
        var fraction: CGFloat = 0
        let i = layoutManager.characterIndex(for: p, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        return min(storage.length, i + (fraction > 0.5 ? 1 : 0))
    }

    /// The rectangles of the characters `range` (relative to the layout's origin), for the selection.
    func selectionRects(_ range: NSRange) -> [CGRect] {
        let r = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard r.length > 0 else { return [] }
        let glyphs = layoutManager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var out: [CGRect] = []
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            out.append(rect)
        }
        return out
    }
}

// MARK: - where the caret is in a grid

/// A row drawn for editing and the place of a text position in it.
struct GridPlace {
    let line: NSRange             // the row's line, its line break included
    let row: TableRenderRow
    let cell: Int
    /// The position, from the line's start.
    let offset: Int
}

extension EditorViewController {

    /// The row drawn for editing that holds `location` and the cell whose room holds it (nil: not in such a row, or in its delimiter row).
    func gridPlace(at location: Int) -> GridPlace? {
        let text = storage.string as NSString
        let length = text.length
        guard length > 0, location <= length else { return nil }
        let line = text.lineRange(for: NSRange(location: min(location, length), length: 0))
        guard line.length > 0, line.location < length,
              let row = storage.attribute(.luftigTableRow, at: line.location, effectiveRange: nil) as? TableRenderRow, row.raw, row.kind != .delimiter,
              let k = row.cell(at: location - line.location) else { return nil }
        return GridPlace(line: line, row: row, cell: k, offset: location - line.location)
    }

    /// The line fragment of a row (view coordinates), found through its line break (a hidden glyph can report the fragment above), and where its
    /// table starts.
    func gridRowFrame(_ line: NSRange) -> (rect: CGRect, left: CGFloat)? {
        guard let lm = textView.layoutManager, line.length > 0 else { return nil }
        let br = NSMaxRange(line) - 1
        lm.ensureLayout(forCharacterRange: NSRange(location: br, length: 1))
        let g = lm.glyphIndexForCharacter(at: br)
        guard g < lm.numberOfGlyphs else { return nil }
        let o = textView.textContainerOrigin
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
        let indent = (storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
        return (frag, frag.minX + indent)
    }

    /// The caret's rectangle (view coordinates) when the caret is in a row drawn for editing.
    func gridCaretRect(_ location: Int) -> NSRect? {
        guard let p = gridPlace(at: location), let (rect, left) = gridRowFrame(p.line), p.cell < p.row.layouts.count else { return nil }
        let layout = p.row.layouts[p.cell]
        let origin = TableRenderer.textOrigin(p.row, p.cell, rect: rect, left: left)
        let inCell = p.offset - p.row.cellStarts[p.cell]
        var r = layout.caretRect(max(0, min(inCell, layout.length)))
        if inCell > layout.length {
            // after the cell's text, in its trailing spaces (typed, not yet followed by more text): a space's width each
            let space = (" " as NSString).size(withAttributes: [.font: theme.bodyFont]).width
            r.origin.x = min(layout.width, r.origin.x + CGFloat(inCell - layout.length) * space)
        }
        return r.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// The text position under `point` (view coordinates) in a table drawn as a grid (for editing or not), or nil. In a grid drawn with its text
    /// formatted: the position in the Markdown of the character under the point (TableRenderRow.sourceMaps).
    func gridHit(_ point: NSPoint) -> Int? {
        guard let lm = textView.layoutManager, let tc = textView.textContainer, storage.length > 0 else { return nil }
        let o = textView.textContainerOrigin
        let local = NSPoint(x: point.x - o.x, y: point.y - o.y)
        let glyphs = lm.glyphRange(forBoundingRect: NSRect(x: 0, y: local.y, width: tc.size.width, height: 1), in: tc)
        guard glyphs.length > 0 else { return nil }
        let text = storage.string as NSString
        var found: (NSRange, CGRect)?
        lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, stop in
            if local.y >= rect.minY && local.y < rect.maxY { found = (lm.characterRange(forGlyphRange: range, actualGlyphRange: nil), rect); stop.pointee = true }
        }
        guard let (chars, _) = found else { return nil }
        // the row is the line whose line break this fragment holds (hidden glyphs at the start of the next row can belong to it too)
        var char = max(chars.location, NSMaxRange(chars) - 1)
        for c in chars.location..<NSMaxRange(chars) where text.character(at: c) == 0x0A || text.character(at: c) == 0x0D { char = c; break }
        guard char < storage.length, let row = storage.attribute(.luftigTableRow, at: char, effectiveRange: nil) as? TableRenderRow, row.kind != .delimiter else { return nil }
        let line = text.lineRange(for: NSRange(location: char, length: 0))
        guard let (rect, left) = gridRowFrame(line), !row.layouts.isEmpty else { return nil }
        var k = row.edges.count - 2
        while k > 0 && point.x < left + row.edges[k] { k -= 1 }
        k = min(max(0, k), row.layouts.count - 1, row.cellStarts.count - 1)
        guard k >= 0 else { return nil }
        let origin = TableRenderer.textOrigin(row, k, rect: rect, left: left)
        let layout = row.layouts[k]
        let p = NSPoint(x: min(max(0, point.x - origin.x), layout.width), y: min(max(0, point.y - origin.y), max(0, layout.height - 1)))
        let i = layout.offset(at: p)
        if !row.raw {
            guard k < row.sourceMaps.count, !row.sourceMaps[k].isEmpty else { return line.location + row.cellEnds[k] }
            return line.location + row.sourceMaps[k][min(i, row.sourceMaps[k].count - 1)]
        }
        return line.location + row.cellStarts[k] + i
    }

    // MARK: clicks

    /// A click into a table drawn as a grid: the caret at the character under the mouse; a drag selects, a double click a word, a triple click the
    /// cell's text. True when it was taken.
    func gridMouseDown(_ event: NSEvent) -> Bool {
        guard provider.tables.editInGrid, provider.tables.renderTables, let window = textView.window else { return false }
        let point = textView.convert(event.locationInWindow, from: nil)
        guard let hit = gridHit(point) else { return false }
        window.makeFirstResponder(textView)
        let before = textView.selectedRange()
        if event.clickCount >= 2, let p = gridPlace(at: hit) {
            let cell = NSRange(location: p.line.location + p.row.cellStarts[p.cell], length: p.row.cellEnds[p.cell] - p.row.cellStarts[p.cell])
            var r = cell
            if event.clickCount == 2, cell.length > 0 {
                // the word, as the text view finds words, within the cell
                let word = textView.selectionRange(forProposedRange: NSRange(location: min(hit, NSMaxRange(cell) - 1), length: 0), granularity: .selectByWord)
                let w = NSIntersectionRange(word, cell)
                if w.length > 0 { r = w }
            }
            textView.setSelectedRange(r)
            return true
        }
        let anchor = event.modifierFlags.contains(.shift) ? (hit < before.location ? NSMaxRange(before) : before.location) : hit
        textView.setSelectedRange(NSRange(location: min(anchor, hit), length: abs(hit - anchor)))
        // a drag: the selection follows the mouse (over the grid, which may have been redrawn for editing by now, or out of it)
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            textView.autoscroll(with: e)
            let q = textView.convert(e.locationInWindow, from: nil)
            let h = gridHit(q) ?? textView.characterIndexForInsertion(at: q)
            textView.setSelectedRange(NSRange(location: min(anchor, h), length: abs(h - anchor)))
        }
        gridAnchor = anchor
        return true
    }

    // MARK: keys

    /// The editing commands in a table drawn for editing (doCommandBy). True when handled.
    func gridCommand(_ selector: Selector) -> Bool {
        guard provider.tables.editInGrid, textView.isEditable, !textView.hasMarkedText() else { return false }
        let sel = textView.selectedRange()
        let extend = NSStringFromSelector(selector).hasSuffix("AndModifySelection:")
        // the fixed end of the selection (where it was started: a selection made otherwise counts as made forward) and the end that moves
        let anchor = sel.length == 0 ? sel.location : (gridAnchor == NSMaxRange(sel) ? NSMaxRange(sel) : sel.location)
        let focus = sel.length == 0 ? sel.location : (anchor == sel.location ? NSMaxRange(sel) : sel.location)
        if !extend, sel.length == 0, let into = gridEnter(selector, from: sel.location) {
            textView.setSelectedRange(NSRange(location: into, length: 0))
            textView.scrollRangeToVisible(NSRange(location: into, length: 0))
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSStandardKeyBindingResponding.complete(_:)),
           let m = provider.tables.markdownAt, let t = tableExtent(at: sel.location), m >= t.location, m <= NSMaxRange(t) {
            // Esc again in the table it showed as Markdown: the grid again
            provider.tables.markdownAt = nil
            restyleKeepingViewport { $0.forgetStyled(t) }
            return true
        }
        guard let place = gridPlace(at: extend ? focus : sel.location) else { return false }
        func go(_ to: Int?) -> Bool {
            guard let to else { NSSound.beep(); return true }
            if extend {
                gridAnchor = anchor
                textView.setSelectedRange(NSRange(location: min(anchor, to), length: abs(to - anchor)))
            } else {
                gridAnchor = nil
                textView.setSelectedRange(NSRange(location: to, length: 0))
            }
            textView.scrollRangeToVisible(NSRange(location: to, length: 0))
            return true
        }
        switch selector {
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveRightAndModifySelection(_:)), #selector(NSResponder.moveForward(_:)),
             #selector(NSResponder.moveForwardAndModifySelection(_:)):
            if !extend && sel.length > 0 { return go(NSMaxRange(sel)) }
            return go(gridStep(from: extend ? focus : sel.location, forward: true))
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveLeftAndModifySelection(_:)), #selector(NSResponder.moveBackward(_:)),
             #selector(NSResponder.moveBackwardAndModifySelection(_:)):
            if !extend && sel.length > 0 { return go(sel.location) }
            return go(gridStep(from: extend ? focus : sel.location, forward: false))
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveUpAndModifySelection(_:)):
            return go(gridVertical(from: extend ? focus : sel.location, down: false))
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)):
            return go(gridVertical(from: extend ? focus : NSMaxRange(sel), down: true))
        // ⌘← ⌘→, and ⌥↑ ⌥↓ (a step back / forward first, so that pressing them again goes on through the cells): a cell is a line and a paragraph
        case #selector(NSResponder.moveToBeginningOfLine(_:)), #selector(NSResponder.moveToLeftEndOfLine(_:)),
             #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)), #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToBeginningOfParagraph(_:)), #selector(NSResponder.moveToBeginningOfParagraphAndModifySelection(_:)),
             #selector(NSResponder.moveParagraphBackwardAndModifySelection(_:)):
            return go(place.line.location + place.row.cellStarts[place.cell])
        case #selector(NSResponder.moveToEndOfLine(_:)), #selector(NSResponder.moveToRightEndOfLine(_:)),
             #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)), #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToEndOfParagraph(_:)), #selector(NSResponder.moveToEndOfParagraphAndModifySelection(_:)),
             #selector(NSResponder.moveParagraphForwardAndModifySelection(_:)):
            return go(place.line.location + place.row.cellEnds[place.cell])
        case #selector(NSResponder.insertTab(_:)):
            if let next = gridCellEnd(after: place) { return go(next) }
            return gridAddRow(after: place)
        case #selector(NSResponder.insertBacktab(_:)):
            return go(gridCellEnd(before: place))
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            return gridAddRow(after: place)
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteBackwardByDecomposingPreviousCharacter(_:)):
            // in the first cell of an empty row: the row; at the start of a cell: nothing (it would delete the pipe before it and merge two cells);
            // after an escaped `\|`: both
            guard sel.length == 0 else { return false }
            if place.cell == 0, place.row.kind == .body, zip(place.row.cellStarts, place.row.cellEnds).allSatisfy({ $0 == $1 }) {
                return gridDeleteRow(place, toPreviousEnd: true)
            }
            if place.offset <= place.row.cellStarts[place.cell] { return true }
            if selector != #selector(NSResponder.deleteWordBackward(_:)), Self.isEscapedPipe(storage.string as NSString, at: sel.location - 1) {
                return gridDelete(NSRange(location: sel.location - 2, length: 2))
            }
            return false
        case #selector(NSResponder.deleteForward(_:)), #selector(NSResponder.deleteWordForward(_:)):
            guard sel.length == 0 else { return false }
            if place.offset >= place.row.cellEnds[place.cell] { return true }
            if selector == #selector(NSResponder.deleteForward(_:)), Self.isEscapedPipe(storage.string as NSString, at: sel.location + 1),
               (storage.string as NSString).character(at: sel.location) == 0x5C {
                return gridDelete(NSRange(location: sel.location, length: 2))
            }
            return false
        case #selector(NSResponder.deleteToBeginningOfLine(_:)), #selector(NSResponder.deleteToEndOfLine(_:)):
            // to the start / the end of the cell's text, not of the row
            guard sel.length == 0 else { return false }
            let start = place.line.location + place.row.cellStarts[place.cell], end = place.line.location + place.row.cellEnds[place.cell]
            let back = selector == #selector(NSResponder.deleteToBeginningOfLine(_:))
            let r = back ? NSRange(location: start, length: max(0, sel.location - start)) : NSRange(location: sel.location, length: max(0, end - sel.location))
            if r.length > 0 { return gridDelete(r) }
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSStandardKeyBindingResponding.complete(_:)):
            // Esc: the table's Markdown, aligned, until the caret leaves it
            provider.tables.markdownAt = sel.location
            if let t = tableExtent(at: sel.location) { restyleKeepingViewport { $0.forgetStyled(t) } }
            return true
        default:
            return false
        }
    }

    /// Deletes `r` (in one cell) as the grid's own edit, the caret where it was.
    private func gridDelete(_ r: NSRange) -> Bool {
        applyingGridEdit = true
        defer { applyingGridEdit = false }
        apply(TextChange(range: r, replacement: "", selection: NSRange(location: r.location, length: 0)), actionName: "Delete")
        return true
    }

    /// ↓ from the line above a drawn table, ↑ from the line below it: into the cell under the caret (the table's glyphs are hidden, so the text view
    /// would pick a character of the row by chance). nil: not such a move.
    private func gridEnter(_ selector: Selector, from location: Int) -> Int? {
        let down = selector == #selector(NSResponder.moveDown(_:))
        guard down || selector == #selector(NSResponder.moveUp(_:)), provider.tables.renderTables, gridPlace(at: location) == nil,
              let lm = textView.layoutManager, storage.length > 0 else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        let target: NSRange
        if down {
            guard NSMaxRange(line) < text.length else { return nil }
            target = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
        } else {
            guard line.location > 0 else { return nil }
            target = text.lineRange(for: NSRange(location: line.location - 1, length: 0))
        }
        guard let row = storage.attribute(.luftigTableRow, at: target.location, effectiveRange: nil) as? TableRenderRow, row.kind != .delimiter,
              let (frame, _) = gridRowFrame(target) else { return nil }
        // the caret's x: where its glyph (or the line break after it) is
        let at = min(location, text.length - 1)
        lm.ensureLayout(forCharacterRange: NSRange(location: at, length: 1))
        let g = lm.glyphIndexForCharacter(at: at)
        guard g < lm.numberOfGlyphs else { return nil }
        var fragGlyphs = NSRange(location: 0, length: 0)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: &fragGlyphs)
        // only from the paragraph's last line (↓) / first line (↑): within a wrapped paragraph the text view moves between its lines
        let fragChars = lm.characterRange(forGlyphRange: fragGlyphs, actualGlyphRange: nil)
        if down ? NSMaxRange(fragChars) < NSMaxRange(line) : fragChars.location > line.location { return nil }
        var x = frag.minX + lm.location(forGlyphAt: g).x
        if location == text.length { x = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textView.textContainer!).maxX }
        return gridHit(NSPoint(x: x + textView.textContainerOrigin.x, y: down ? frame.minY + 1 : frame.maxY - 1))
    }

    /// One step right (forward) or left from `location`: through the cell's text, then over the pipe to the next cell, the next row, or out of the
    /// table (the start of the line after it / the end of the line before it). nil: nowhere to go.
    private func gridStep(from location: Int, forward: Bool) -> Int? {
        let text = storage.string as NSString
        guard let p = gridPlace(at: location) else { return nil }
        let start = p.row.cellStarts[p.cell], end = p.row.cellEnds[p.cell]
        if forward {
            if p.offset < end {
                let at = max(location, p.line.location + start)
                if text.character(at: at) == 0x5C, Self.isEscapedPipe(text, at: at + 1) { return at + 2 }     // (`\|` is one character of the cell)
                return NSMaxRange(text.rangeOfComposedCharacterSequence(at: at))
            }
            if p.cell + 1 < p.row.cellStarts.count { return p.line.location + p.row.cellStarts[p.cell + 1] }
            if let next = gridRowLine(after: p.line), let row = gridRow(next) { return next.location + (row.cellStarts.first ?? 0) }
            return min(text.length, NSMaxRange(p.line))
        } else {
            if p.offset > start {
                let at = max(p.line.location + start, min(location, p.line.location + end) - 1)
                if Self.isEscapedPipe(text, at: at), at - 1 >= p.line.location + start { return at - 1 }
                return text.rangeOfComposedCharacterSequence(at: at).location
            }
            if p.cell > 0 { return p.line.location + p.row.cellEnds[p.cell - 1] }
            if let prev = gridRowLine(before: p.line), let row = gridRow(prev) { return prev.location + (row.cellEnds.last ?? 0) }
            return max(0, p.line.location - 1)
        }
    }

    /// Up or down from `location`: to the line above / below in a wrapped cell, else to the same place in the same column of the row above / below,
    /// else out of the table.
    private func gridVertical(from location: Int, down: Bool) -> Int? {
        let text = storage.string as NSString
        guard let p = gridPlace(at: location), let caret = gridCaretRect(location), p.cell < p.row.layouts.count else { return nil }
        // within the cell: another line of its text
        if let (rect, left) = gridRowFrame(p.line) {
            let origin = TableRenderer.textOrigin(p.row, p.cell, rect: rect, left: left)
            let layout = p.row.layouts[p.cell]
            let y = down ? caret.maxY + 1 - origin.y : caret.minY - 1 - origin.y
            if y >= 0 && y < layout.height - 0.5 && layout.length > 0 {
                return p.line.location + p.row.cellStarts[p.cell] + layout.offset(at: CGPoint(x: caret.minX - origin.x, y: y))
            }
        }
        // the row above / below
        guard let other = down ? gridRowLine(after: p.line) : gridRowLine(before: p.line), let row = gridRow(other) else {
            return down ? min(text.length, NSMaxRange(p.line)) : max(0, p.line.location - 1)
        }
        let k = min(p.cell, row.cellStarts.count - 1, row.layouts.count - 1)
        guard k >= 0, let (rect, left) = gridRowFrame(other) else { return other.location }
        let origin = TableRenderer.textOrigin(row, k, rect: rect, left: left)
        let layout = row.layouts[k]
        let y = down ? 1 : max(0, layout.height - 1)
        return other.location + row.cellStarts[k] + layout.offset(at: CGPoint(x: caret.minX - origin.x, y: y))
    }

    /// The row drawn for editing on `line`, if it is one (not the delimiter row).
    func gridRow(_ line: NSRange) -> TableRenderRow? {
        guard line.length > 0, line.location < storage.length,
              let row = storage.attribute(.luftigTableRow, at: line.location, effectiveRange: nil) as? TableRenderRow, row.raw, row.kind != .delimiter else { return nil }
        return row
    }

    /// The table row after / before `line` (over the delimiter row), or nil at the table's end / start.
    func gridRowLine(after line: NSRange) -> NSRange? {
        let text = storage.string as NSString
        var next = NSMaxRange(line)
        while next < text.length {
            let l = text.lineRange(for: NSRange(location: next, length: 0))
            guard let row = storage.attribute(.luftigTableRow, at: l.location, effectiveRange: nil) as? TableRenderRow else { return nil }
            if row.kind != .delimiter { return l }
            next = NSMaxRange(l)
        }
        return nil
    }
    func gridRowLine(before line: NSRange) -> NSRange? {
        let text = storage.string as NSString
        var prev = line.location
        while prev > 0 {
            let l = text.lineRange(for: NSRange(location: prev - 1, length: 0))
            guard let row = storage.attribute(.luftigTableRow, at: l.location, effectiveRange: nil) as? TableRenderRow else { return nil }
            if row.kind != .delimiter { return l }
            prev = l.location
        }
        return nil
    }

    /// The end of the next / previous cell's text (Tab / ⇧Tab), across rows; nil past the last cell (Tab) or before the first (⇧Tab: stays).
    private func gridCellEnd(after p: GridPlace) -> Int? {
        if p.cell + 1 < p.row.cellEnds.count { return p.line.location + p.row.cellEnds[p.cell + 1] }
        if let next = gridRowLine(after: p.line), let row = gridRow(next), let first = row.cellEnds.first { return next.location + first }
        return nil
    }
    private func gridCellEnd(before p: GridPlace) -> Int? {
        if p.cell > 0 { return p.line.location + p.row.cellEnds[p.cell - 1] }
        if let prev = gridRowLine(before: p.line), let row = gridRow(prev), let last = row.cellEnds.last { return prev.location + last }
        return nil
    }

    /// Return (and Tab in the last cell): an empty row below `p`'s row (below the delimiter row for the header), the caret in its first cell.
    /// `above`: above it instead (a body row); `column`: the caret in that cell.
    /// (A drawn table's rows all end in a line break: TableAligner draws no table whose last row has none.)
    func gridAddRow(after p: GridPlace, above: Bool = false, column: Int = 0) -> Bool {
        let columns = max(1, p.row.edges.count - 1)
        let text = storage.string as NSString
        var line = p.line
        if p.row.kind == .header, !above, NSMaxRange(line) < text.length { line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0)) }
        guard !above || p.row.kind == .body else { NSSound.beep(); return true }
        let at = above ? line.location : NSMaxRange(line)
        guard line.length > 0, [0x0A, 0x0D].contains(text.character(at: NSMaxRange(line) - 1)) else { NSSound.beep(); return true }
        let lineEnd = NSMaxRange(line)
        let lineBreak = line.length >= 2 && text.character(at: lineEnd - 2) == 0x0D && text.character(at: lineEnd - 1) == 0x0A ? "\r\n"
                      : (text.character(at: lineEnd - 1) == 0x0D ? "\r" : "\n")
        let insert = "|" + String(repeating: "  |", count: columns) + lineBreak
        applyingGridEdit = true
        defer { applyingGridEdit = false }
        let caret = at + 2 + 3 * max(0, min(column, columns - 1))
        apply(TextChange(range: NSRange(location: at, length: 0), replacement: insert, selection: NSRange(location: caret, length: 0)), actionName: "Add Table Row")
        return true
    }

    // MARK: the caret in a cell

    /// A caret that the text view put somewhere in a row drawn for editing other than in a cell's text (a word move, Find, an undo, an arrow key from
    /// outside the table): back into the cell (the padding before its text, the pipes, the delimiter row). Right after an edit the caret is where the
    /// edit put it (spaces typed after a cell's text stay where they were typed).
    func gridNormalizeSelection() {
        guard provider.tables.editInGrid, !gridEditInFlight, !normalizingGrid, !textView.hasMarkedText() else { return }
        let sel = textView.selectedRange()
        guard sel.length == 0, let to = gridNormalized(sel.location), to != sel.location else { return }
        normalizingGrid = true
        defer { normalizingGrid = false }
        textView.setSelectedRange(NSRange(location: to, length: 0))
    }

    /// Where a caret at `location` belongs (nil: where it is, or not in a row drawn for editing).
    func gridNormalized(_ location: Int) -> Int? {
        let text = storage.string as NSString
        guard text.length > 0, location < text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        guard let row = storage.attribute(.luftigTableRow, at: line.location, effectiveRange: nil) as? TableRenderRow, row.raw, !row.cellEnds.isEmpty else { return nil }
        if row.kind == .delimiter {
            // into the header's first cell (the row above)
            guard line.location > 0 else { return nil }
            let header = text.lineRange(for: NSRange(location: line.location - 1, length: 0))
            guard let h = gridRow(header), let end = h.cellEnds.first else { return nil }
            return header.location + end
        }
        let offset = location - line.location
        guard let k = row.cell(at: offset) else {
            // a pipe or the line's ends: the nearest cell's text
            let k = row.spanStarts.lastIndex { $0 <= offset } ?? 0
            return line.location + row.cellEnds[min(k, row.cellEnds.count - 1)]
        }
        let start = row.cellStarts[k], end = row.cellEnds[k]
        guard end > start else { return nil }                                   // an empty cell: anywhere in it
        if offset < start { return line.location + start }
        if offset > end { return line.location + end }
        if Self.isEscapedPipe(text, at: location) { return location + 1 }       // (between the two characters of `\|`: after them)
        return nil
    }

    // MARK: typing over the grid

    /// What typing, pasting or deleting does to a table drawn for editing (shouldChangeTextIn): a `|` becomes `\|`, a line break a space, and an edit
    /// that spans cells empties them instead of taking out the pipes between them. False: the edit was made here (or refused).
    func gridShouldChange(_ originalRange: NSRange, _ replacement: String?) -> Bool {
        var range = originalRange
        gridEditInFlight = true
        DispatchQueue.main.async { [weak self] in self?.gridEditInFlight = false }
        guard provider.tables.editInGrid, !applyingGridEdit, let replacement, !(textView.undoManager?.isUndoing ?? false),
              !(textView.undoManager?.isRedoing ?? false), !textView.hasMarkedText() else { return true }
        let text = storage.string as NSString
        // an edit whose ends are in rows drawn for editing (in a cell or not: before a row's first pipe, on the delimiter row); a caret outside the
        // cells writes into the nearest one
        func inRow(_ pos: Int) -> Bool {
            guard pos < text.length else { return false }
            let line = text.lineRange(for: NSRange(location: pos, length: 0))
            return (storage.attribute(.luftigTableRow, at: line.location, effectiveRange: nil) as? TableRenderRow)?.raw ?? false
        }
        if range.length == 0, gridPlace(at: range.location) == nil, inRow(range.location), let to = gridNormalized(range.location) { range.location = to }
        guard inRow(range.location), inRow(NSMaxRange(range)) || gridPlace(at: NSMaxRange(range)) != nil else { return true }
        let first = gridPlace(at: range.location), last = gridPlace(at: NSMaxRange(range))
        let sameCell = first != nil && last != nil && first!.line.location == last!.line.location && first!.cell == last!.cell
        // typing between the backslash and the pipe of an escaped `\|`: after it (the two are one character of the cell)
        if range.length == 0, Self.isEscapedPipe(text, at: range.location) { range.location += 1 }
        let sanitized = Self.cellSafe(replacement, after: Self.backslashes(text, before: range.location))
        // what is written, and how many backslashes end the text before the point where it is written so far (a pipe after an odd number is escaped)
        var newText = ""
        var trailing = Self.backslashes(text, before: range.location)
        var caret = range.location
        func add(_ s: String) {
            for u in s.utf16 { trailing = u == 0x5C ? trailing + 1 : 0 }
            newText += s
        }
        func addTyped() { add(sanitized); caret = range.location + (newText as NSString).length }
        if sameCell {
            addTyped()
        } else {
            // the edit spans cells: keep the pipes, the padding and the line breaks; drop the cells' text; put the typed text into the first cell
            // (the typed text goes where the first cell's text was taken out, or first when the range starts between cells)
            func inText(_ pos: Int) -> GridPlace? {
                guard let p = gridPlace(at: pos), pos >= p.line.location + p.row.cellStarts[p.cell], pos < p.line.location + p.row.cellEnds[p.cell] else { return nil }
                return p
            }
            var pos = range.location
            var inserted = inText(pos) == nil
            if inserted { addTyped() }
            while pos < NSMaxRange(range) {
                if let p = inText(pos) {
                    if !inserted { addTyped(); inserted = true }
                    pos = min(NSMaxRange(range), p.line.location + p.row.cellEnds[p.cell])
                } else {
                    if text.character(at: pos) == 0x7C && trailing % 2 == 1 { add(" ") }   // (a cell's text ending in a backslash would escape its pipe)
                    add(text.substring(with: NSRange(location: pos, length: 1)))
                    pos += 1
                }
            }
        }
        // where what is written meets the text after it: the next pipe (after any backslashes) keeps being what it was, a separator or an escaped `\|`
        // in the cell. What is written changes the number of backslashes before it: if that flips whether it is escaped, a space between (a separator
        // after an even number of them) or one more backslash (otherwise) flips it back.
        let after = NSMaxRange(range)
        var j = after
        while j < text.length && text.character(at: j) == 0x5C { j += 1 }
        if j < text.length, text.character(at: j) == 0x7C {
            let wasEscaped = Self.backslashes(text, before: j) % 2 == 1
            let followRun = j - after
            if ((trailing + followRun) % 2 == 1) != wasEscaped {
                if !wasEscaped && followRun % 2 == 0 { add(" ") } else { add("\\") }
            }
        }
        if sameCell && newText == replacement && range == originalRange { return true }          // (the text view's own edit: nothing to rewrite)
        applyingGridEdit = true
        defer { applyingGridEdit = false }
        apply(TextChange(range: range, replacement: newText, selection: NSRange(location: caret, length: 0)), actionName: sameCell ? "Typing" : "Clear Cells")
        return false
    }

    /// How many backslashes are right before `location`.
    static func backslashes(_ text: NSString, before location: Int) -> Int {
        var n = 0, i = location - 1
        while i >= 0 && text.character(at: i) == 0x5C { n += 1; i -= 1 }
        return n
    }
    /// The character at `location` is a pipe escaped by the backslash before it (`\|`: text in a cell, not a separator).
    static func isEscapedPipe(_ text: NSString, at location: Int) -> Bool {
        location < text.length && text.character(at: location) == 0x7C && backslashes(text, before: location) % 2 == 1
    }

    /// Text that can go into a cell: `|` escaped (unless it already is: after an odd number of backslashes, counting the `after` backslashes that are
    /// before it in the text), line breaks as spaces.
    static func cellSafe(_ s: String, after backslashes: Int = 0) -> String {
        var out = ""
        var run = backslashes
        for ch in s {
            switch ch {
            case "\r\n", "\n", "\r", "\u{2028}", "\u{2029}", "\u{85}": out.append(" ")         // (every line end NSString knows: it would split the row)
            case "|": out += run % 2 == 1 ? "|" : "\\|"
            default: out.append(ch)
            }
            run = ch == "\\" ? run + 1 : 0
        }
        return out
    }
}
