#if LUFTIG_SELFTEST
// SelfTestGridEdit.swift - grid-edit: a table that holds the caret stays a grid, its cells showing their Markdown (TableEditing.swift).
//   the rows drawn for editing (hidden glyphs, the cells' text as it is in the line); the caret drawn in its cell; a point in a cell is the character
//   under it; ← → ↑ ↓ ⌘← ⌘→ Tab ⇧Tab Return between cells and rows (Tab in the last cell and Return add a row, below the delimiter row for the header);
//   Backspace at a cell's start does nothing; a typed `|` is escaped, a pasted line break a space; deleting across cells empties them and keeps the
//   pipes; ⌘⌫ deletes to the cell's start; a caret between the cells goes back into one; Esc shows the Markdown until the caret leaves; a click;
//   drawing with a caret and a selection; undo; every state == a fresh restyle with the same selection; the file is the Markdown.

import AppKit
import MarkdownKit

extension SelfTestScenarios {
    static let gridEditScenarios: [SelfTest.Scenario] = [
        .init(name: "grid-edit", summary: "a table that holds the caret stays a grid with its Markdown in the cells: caret, clicks, arrows, Tab, Return, pipes, deleting across cells, Esc, == a fresh restyle", run: { t in try await gridEdit(t) }),
    ]

    static let gridSample = """
    Intro line.

    | Name | Role | Year |
    |---|:---:|---:|
    | Hermann Hesse | Author of *Steppenwolf* | 1877 |
    | Ada | Mathematician | 1815 |

    After.

    """

    @MainActor static func gridEdit(_ t: SelfTest.T) async throws {
        let grids = EditorPreferences.renderTables
        EditorPreferences.renderTables = true
        defer { EditorPreferences.renderTables = grids }
        let (doc, host, url) = try await openEditor(t, text: gridSample, name: "gridedit.md", size: NSSize(width: 1000, height: 900))
        await t.spin(30)
        let tv = host.textView
        let text = { tv.string as NSString }
        let at = { (s: String) in text().range(of: s).location }
        let caret = { tv.selectedRange().location }
        host.styler.styleEverything()
        t.check(host.provider.tables.editInGrid, "editing in the grid is on")
        t.check(renderedRow(host, at: at("Hermann"))?.raw == false, "the caret elsewhere: the table is drawn with its text formatted")
        t.equal(renderedRow(host, at: at("Hermann"))?.cells[1].string, "Author of Steppenwolf", "... the markers left out")

        // ---- the caret enters: still a grid, the cells showing their Markdown
        tv.setSelectedRange(NSRange(location: at("Hermann") + 3, length: 0))
        await t.spin(20)
        let hermann = renderedRow(host, at: at("Hermann"))
        t.check(hermann?.raw == true && renderedRow(host, at: at("| Name"))?.raw == true && renderedRow(host, at: at("|---"))?.raw == true,
                "the caret in the table: every row drawn for editing")
        t.check(glyphIsHidden(host, at: at("Hermann")) && glyphIsHidden(host, at: at("| Ada")), "... its characters still without glyphs")
        t.equal(hermann?.cells.map { $0.string } ?? [], ["Hermann Hesse", "Author of *Steppenwolf*", "1877"], "... each cell's text as it is in the line")
        t.equal(caret(), at("Hermann") + 3, "... the caret where it was put")
        if let h = hermann {
            let line = text().lineRange(for: NSRange(location: at("Hermann"), length: 0))
            for k in h.cellStarts.indices {
                let cell = text().substring(with: NSRange(location: line.location + h.cellStarts[k], length: h.cellEnds[k] - h.cellStarts[k]))
                t.equal(cell, h.cells[k].string, "cell \(k): its range in the line is its text")
            }
        }
        if let r = host.editorTextView.currentGridCaret(), let h = hermann, let (frame, left) = host.gridRowFrame(text().lineRange(for: NSRange(location: at("Hermann"), length: 0))) {
            let origin = TableRenderer.textOrigin(h, 0, rect: frame, left: left)
            let expect = origin.x + h.layouts[0].caretRect(3).minX
            t.check(abs(r.minX - expect) < 0.5 && r.minY >= frame.minY - 0.5 && r.maxY <= frame.maxY + 0.5 && r.minX < left + h.edges[1],
                    "the caret is drawn in its cell, after the third character (x \(r.minX) vs \(expect), row \(frame.minY)...\(frame.maxY))")
        } else { t.check(false, "no grid caret") }
        assertMatchesFreshLex(t, host, "drawn for editing")

        // ---- a point in a cell: the character under it
        if let a = renderedRow(host, at: at("Mathematician")), let (frame, left) = host.gridRowFrame(text().lineRange(for: NSRange(location: at("Mathematician"), length: 0))) {
            let origin = TableRenderer.textOrigin(a, 1, rect: frame, left: left)
            let p = NSPoint(x: origin.x + a.layouts[1].caretRect(5).minX + 0.5, y: frame.midY)
            t.equal(host.gridHit(p), at("Mathematician") + 5, "a point in a cell: the character under it")
            let past = NSPoint(x: left + a.edges[2] - 2, y: frame.midY)
            t.equal(host.gridHit(past), at("Mathematician") + 13, "right of a cell's text: its end")
        } else { t.check(false, "no row for Mathematician") }

        // ---- arrows
        tv.setSelectedRange(NSRange(location: at("Hermann Hesse") + 13, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.right)
        t.equal(caret(), at("Author of"), "→ at a cell's end: the next cell's start")
        AuditEd.pressKey(host, AuditEd.Key.left)
        t.equal(caret(), at("Hermann Hesse") + 13, "← at a cell's start: the previous cell's end")
        AuditEd.pressKey(host, AuditEd.Key.left)
        t.equal(caret(), at("Hermann Hesse") + 12, "← in a cell: one character")
        tv.setSelectedRange(NSRange(location: at("Hermann") + 2, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.down)
        t.equal(caret(), at("| Ada") + 4, "↓: the same column of the row below, the place nearest the caret (\(caret()))")
        AuditEd.pressKey(host, AuditEd.Key.up)
        AuditEd.pressKey(host, AuditEd.Key.up)
        t.check(caret() >= at("| Name") && caret() <= at("| Name") + 6, "↑ twice: over the delimiter row into the header's first cell (\(caret()))")
        tv.setSelectedRange(NSRange(location: at("Mathematician") + 4, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.left, mods: .command)
        t.equal(caret(), at("Mathematician"), "⌘←: the cell's start")
        AuditEd.pressKey(host, AuditEd.Key.right, mods: .command)
        t.equal(caret(), at("Mathematician") + 13, "⌘→: the cell's end")
        AuditEd.pressKey(host, AuditEd.Key.right, mods: .shift)
        AuditEd.pressKey(host, AuditEd.Key.right, mods: .shift)
        t.equal(tv.selectedRange(), NSRange(location: at("Mathematician") + 13, length: at("1815") - at("Mathematician") - 13 + 1), "⇧→ twice: a selection into the next cell")
        assertMatchesFreshLex(t, host, "after the arrows")

        tv.setSelectedRange(NSRange(location: at("Hermann") + 3, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.down, mods: .option)
        t.equal(caret(), at("Hermann Hesse") + 13, "⌥↓: the cell's end")
        AuditEd.pressKey(host, AuditEd.Key.down, mods: .option)
        t.equal(caret(), at("Author of") + 23, "⌥↓ again: the next cell's end")
        AuditEd.pressKey(host, AuditEd.Key.up, mods: .option)
        t.equal(caret(), at("Author of"), "⌥↑: the cell's start")

        // ---- ↓ from the line above the table, ↑ from the line below: into the cell under the caret
        tv.setSelectedRange(NSRange(location: at("| Name") - 1, length: 0))
        await t.spin(20)
        AuditEd.pressKey(host, AuditEd.Key.down)
        await t.spin(20)
        t.equal(caret(), at("Name"), "↓ from the line above: into the header's first cell, under the caret")
        let below = NSMaxRange(text().lineRange(for: NSRange(location: at("| Ada"), length: 0)))
        tv.setSelectedRange(NSRange(location: below, length: 0))
        await t.spin(20)
        AuditEd.pressKey(host, AuditEd.Key.up)
        await t.spin(20)
        t.equal(caret(), at("| Ada") + 2, "↑ from the line below: into the last row's first cell")
        assertMatchesFreshLex(t, host, "entered from below")

        // ---- Tab, ⇧Tab, a new row
        tv.setSelectedRange(NSRange(location: at("| Ada") + 3, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.tab)
        t.equal(caret(), at("Mathematician") + 13, "Tab: the next cell's end")
        AuditEd.pressKey(host, AuditEd.Key.tab, mods: .shift)
        t.equal(caret(), at("| Ada") + 5, "⇧Tab: the previous cell's end")
        AuditEd.pressKey(host, AuditEd.Key.tab); AuditEd.pressKey(host, AuditEd.Key.tab)
        t.equal(caret(), at("1815") + 4, "Tab, Tab: the last cell")
        AuditEd.pressKey(host, AuditEd.Key.tab)
        await t.spin(20)
        t.check(text().contains("| Ada | Mathematician | 1815 |\n|  |  |  |\n"), "Tab in the last cell: a new row below")
        AuditEd.type(host, "Grace")
        await t.spin(20)
        t.check(text().contains("| 1815 |\n| Grace |  |  |\n"), "... typing goes into its first cell")
        t.check(renderedRow(host, at: at("| Grace"))?.raw == true, "... which is drawn for editing")
        AuditEd.pressKey(host, AuditEd.Key.tab, mods: .shift)
        t.equal(caret(), at("1815") + 4, "⇧Tab in a row's first cell: the row above's last cell")
        assertMatchesFreshLex(t, host, "after a new row")
        tv.setSelectedRange(NSRange(location: at("| Name") + 4, length: 0))
        await t.spin(5)
        let beforeReturn = tv.string
        AuditEd.pressKey(host, AuditEd.Key.returnKey)
        await t.spin(20)
        t.check(text().contains("|---|:---:|---:|\n|  |  |  |\n| Hermann"), "Return in the header: a new row below the delimiter row")
        AuditEd.undo(host)
        await t.spin(20)
        t.equal(tv.string, beforeReturn, "... undone")

        // ---- what would break the row: Backspace at a cell's start, a pipe, a line break, an edit across cells
        tv.setSelectedRange(NSRange(location: at("Mathematician"), length: 0))
        await t.spin(5)
        let before = tv.string
        AuditEd.pressKey(host, AuditEd.Key.delete)
        t.equal(tv.string, before, "Backspace at a cell's start: nothing")
        tv.setSelectedRange(NSRange(location: at("Mathematician") + 13, length: 0))
        await t.spin(5)
        AuditEd.type(host, " | x")
        await t.spin(20)
        t.check(text().contains("| Mathematician \\| x | 1815 |"), "a typed pipe is escaped")
        t.typeText("a\nb", into: doc, at: tv.selectedRange())
        await t.spin(20)
        t.check(text().contains("| Mathematician \\| xa b | 1815 |"), "a pasted line break is a space")
        t.check(EditorViewController.cellSafe("1\u{2028}2\u{2029}3\u{85}4\r\n5") == "1 2 3 4 5", "... so is every other line end (U+2028, U+2029, NEL, CRLF)")
        let pipes = { (s: String) in s.filter { $0 == "|" }.count }
        let lineStart = text().lineRange(for: NSRange(location: at("Hermann"), length: 0)).location
        let line = { text().substring(with: text().lineRange(for: NSRange(location: lineStart, length: 0))) }
        let wasLine = line()
        tv.setSelectedRange(NSRange(location: at("Hermann") + 3, length: at("Author of") + 6 - at("Hermann") - 3))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.delete)
        await t.spin(20)
        t.equal(line(), "| Her |  of *Steppenwolf* | 1877 |\n", "deleting across cells: their text goes, the pipes stay")
        t.equal(pipes(line()), pipes(wasLine), "... as many pipes as before")
        AuditEd.undo(host)
        await t.spin(20)
        t.equal(line(), wasLine, "... undone")
        tv.setSelectedRange(NSRange(location: at("Steppenwolf"), length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.delete, mods: .command)
        await t.spin(20)
        t.equal(line(), "| Hermann Hesse | Steppenwolf* | 1877 |\n", "⌘⌫: to the cell's start")
        AuditEd.undo(host)
        await t.spin(20)
        assertMatchesFreshLex(t, host, "after the edits")

        // ---- an escaped pipe is one character of its cell; a backslash never escapes a cell's pipe
        let escLine = { text().substring(with: text().lineRange(for: NSRange(location: at("| Ada"), length: 0))) }
        let escAt = at("\\| xa b")
        tv.setSelectedRange(NSRange(location: escAt, length: 0))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.right)
        t.equal(caret(), escAt + 2, "→ over an escaped pipe: both its characters")
        AuditEd.pressKey(host, AuditEd.Key.left)
        t.equal(caret(), escAt, "← over it: both")
        tv.setSelectedRange(NSRange(location: escAt + 1, length: 0))
        await t.spin(20)
        t.equal(caret(), escAt + 2, "a caret between its backslash and its pipe: after them")
        AuditEd.pressKey(host, AuditEd.Key.delete)
        await t.spin(20)
        t.equal(escLine(), "| Ada | Mathematician  xa b | 1815 |\n", "Backspace after an escaped pipe: both characters")
        AuditEd.undo(host)
        await t.spin(20)
        tv.setSelectedRange(NSRange(location: at("xa b") + 4, length: 0))
        await t.spin(5)
        AuditEd.type(host, "\\")
        await t.spin(20)
        t.equal(escLine(), "| Ada | Mathematician \\| xa b\\ | 1815 |\n", "a backslash typed at a cell's end, before its padding: as typed")
        tv.setSelectedRange(NSRange(location: at("xa b") + 5, length: 1))
        await t.spin(5)
        AuditEd.pressKey(host, AuditEd.Key.delete)
        await t.spin(20)
        t.equal(escLine(), "| Ada | Mathematician \\| xa b\\ | 1815 |\n", "deleting the space between it and the pipe: a space stays (the pipe would be escaped)")
        t.equal(caret(), at("xa b") + 5, "... the caret after the backslash")
        AuditEd.pressKey(host, AuditEd.Key.delete)
        await t.spin(20)
        t.equal(escLine(), "| Ada | Mathematician \\| xa b | 1815 |\n", "Backspace: the backslash goes")

        // ---- a caret between the cells goes back into one
        tv.setSelectedRange(NSRange(location: at("| Ada"), length: 0))
        await t.spin(20)
        t.equal(caret(), at("| Ada") + 5, "a caret before a row's first pipe: into the first cell's text")
        tv.setSelectedRange(NSRange(location: at("| Ada") + 1, length: 0))
        await t.spin(20)
        t.equal(caret(), at("| Ada") + 2, "a caret in the padding before a cell's text: at its start")

        // ---- drawing with a caret and a selection
        for sel in [NSRange(location: at("Ada") + 1, length: 0), NSRange(location: at("Hermann"), length: at("1877") - at("Hermann"))] {
            tv.setSelectedRange(sel)
            await t.spin(10)
            if let rep = tv.bitmapImageRepForCachingDisplay(in: tv.visibleRect) { tv.cacheDisplay(in: tv.visibleRect, to: rep) }
        }
        t.check(true, "drawn with a caret and with a selection across cells")

        // ---- Esc: the Markdown until the caret leaves
        tv.setSelectedRange(NSRange(location: at("Ada") + 1, length: 0))
        await t.spin(10)
        AuditEd.pressKey(host, AuditEd.Key.escape)
        await t.spin(20)
        t.check(renderedRow(host, at: at("| Ada")) == nil && !glyphIsHidden(host, at: at("| Ada")), "Esc: the table shows its Markdown")
        assertMatchesFreshLex(t, host, "Esc")
        AuditEd.pressKey(host, AuditEd.Key.escape)
        await t.spin(20)
        t.check(renderedRow(host, at: at("| Ada"))?.raw == true, "Esc again: the grid again")
        AuditEd.pressKey(host, AuditEd.Key.escape)
        await t.spin(20)
        AuditEd.pressKey(host, AuditEd.Key.down)
        await t.spin(20)
        t.check(renderedRow(host, at: at("| Ada")) == nil, "... moving in it keeps the Markdown")
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        await t.spin(20)
        t.check(renderedRow(host, at: at("| Ada"))?.raw == false, "... the caret leaves: the grid again")
        tv.setSelectedRange(NSRange(location: at("Ada") + 1, length: 0))
        await t.spin(20)
        t.check(renderedRow(host, at: at("| Ada"))?.raw == true, "... and back in: drawn for editing again")

        // ---- a click from outside: the character under the mouse
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        await t.spin(20)
        if let window = tv.window, let a = renderedRow(host, at: at("Mathematician")),
           let (frame, left) = host.gridRowFrame(text().lineRange(for: NSRange(location: at("Mathematician"), length: 0))) {
            let origin = TableRenderer.textOrigin(a, 1, rect: frame, left: left)
            let p = NSPoint(x: origin.x + a.layouts[1].caretRect(4).minX + 0.5, y: frame.midY)
            let inWindow = tv.convert(p, to: nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) {
                NSApp.postEvent(up, atStart: false)
                t.check(host.gridMouseDown(down), "a click into a grid is taken")
                await t.spin(20)
                t.equal(caret(), at("Mathematician") + 4, "... the caret at the character clicked, although the grid was drawn formatted")
                t.check(renderedRow(host, at: at("Mathematician"))?.raw == true, "... and the grid is drawn for editing")
            }
        } else { t.check(false, "no row to click") }
        t.check(!host.gridMouseDown(NSEvent.mouseEvent(with: .leftMouseDown, location: tv.convert(NSPoint(x: tv.textContainerOrigin.x + 20, y: tv.textContainerOrigin.y + fragment(host, at: 2).midY), to: nil),
                                                       modifierFlags: [], timestamp: 0, windowNumber: tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!),
                "a click outside a table is the text view's")

        // ---- random keys in the grid: every row keeps the header's separators, styling == a fresh restyle
        var rng = TestRNG(SelfTest.argument("grid-seed").flatMap { UInt64($0) } ?? 77)
        let randomSteps = SelfTest.argument("grid-steps").flatMap { Int($0) } ?? 300
        let tableStart = at("| Name")
        func tableLines() -> [String] {
            var out: [String] = [], loc = tableStart
            let s = text()
            while loc < s.length {
                let l = s.lineRange(for: NSRange(location: loc, length: 0))
                let line = s.substring(with: l)
                guard line.hasPrefix("|") else { break }
                out.append(line); loc = NSMaxRange(l)
            }
            return out
        }
        func separators(_ line: String) -> Int {
            var n = 0, run = 0
            for ch in line { if ch == "|" && run % 2 == 0 { n += 1 }; run = ch == "\\" ? run + 1 : 0 }
            return n
        }
        let columns = separators(tableLines()[0])
        let keys: [(UInt16, NSEvent.ModifierFlags)] = [(AuditEd.Key.left, []), (AuditEd.Key.right, []), (AuditEd.Key.up, []), (AuditEd.Key.down, []),
            (AuditEd.Key.tab, []), (AuditEd.Key.tab, .shift), (AuditEd.Key.delete, []), (AuditEd.Key.forwardDelete, []), (AuditEd.Key.left, .shift),
            (AuditEd.Key.right, .shift), (AuditEd.Key.down, .shift), (AuditEd.Key.right, .command), (AuditEd.Key.left, .command), (AuditEd.Key.down, .option),
            (AuditEd.Key.delete, .option), (AuditEd.Key.delete, .command)]
        var bad = 0
        for step in 0..<randomSteps where bad < 3 {
            // (a selection that reaches out of the table, ⇧→ from its last cell, is edited like any text: not what this checks)
            if host.gridPlace(at: tv.selectedRange().location) == nil || host.gridPlace(at: NSMaxRange(tv.selectedRange())) == nil {
                let lines = tableLines()
                guard !lines.isEmpty else { bad += 1; t.check(false, "random keys, step \(step): the table's first line no longer starts with a pipe"); break }
                let n = [0, 2, 3, 4].map { min($0, lines.count - 1) }[rng.int(4)]
                var loc = tableStart
                for l in lines.prefix(n) { loc += (l as NSString).length }
                tv.setSelectedRange(NSRange(location: loc + 2, length: 0))
                await t.spin(2)
            }
            var action = ""
            if SelfTest.flag("grid-trace") {
                let c = tv.selectedRange()
                let lineR = text().lineRange(for: NSRange(location: min(c.location, text().length - 1), length: 0))
                let row = renderedRow(host, at: lineR.location)
                out("  step \(step) sel \(c) line \(text().substring(with: lineR).debugDescription) at \(lineR.location) raw \(row?.raw.description ?? "-") spans \(row?.spanStarts ?? [])-\(row?.spanEnds ?? []) cells \(row?.cellStarts ?? [])-\(row?.cellEnds ?? [])")
            }
            switch rng.int(12) {
            case 0..<6: let k = keys[rng.int(keys.count)]; AuditEd.pressKey(host, k.0, mods: k.1); action = "key \(k.0) \(k.1.rawValue)"
            case 6..<8: let s = ["a", "|", "\\", "é", "x y", "\\|", "😀"][rng.int(7)]; AuditEd.type(host, s); action = "type \(s)"
            case 8: AuditEd.undo(host); action = "undo"
            case 9: t.typeText(["p\nq", "| r | s |", "\\"][rng.int(3)], into: doc, at: tv.selectedRange()); action = "paste"
            case 10: if tableLines().count < 14 { AuditEd.pressKey(host, AuditEd.Key.returnKey); action = "return" }
            default: AuditEd.redo(host); action = "redo"
            }
            if step % 3 == 0 { await t.spin(2) }
            let lines = tableLines()
            if let wrong = lines.first(where: { separators($0) != columns }) {
                bad += 1; t.check(false, "random keys, step \(step) (\(action)): a row lost or gained a separator: \(wrong.debugDescription)")
            }
            if step % 25 == 24 { host.styler.styleEverything(); assertMatchesFreshLex(t, host, "random keys, step \(step)") }
        }
        t.check(bad == 0, "\(randomSteps) random keys and edits in the grid: every row keeps \(columns) separators")
        tv.setSelectedRange(NSRange(location: 2, length: 0))
        await t.spin(20)

        // ---- leaving: drawn with its text formatted again
        tv.setSelectedRange(NSRange(location: at("After"), length: 0))
        await t.spin(20)
        host.styler.styleEverything()
        t.check(renderedRow(host, at: tableStart)?.raw == false, "the caret leaves: the text formatted again")
        assertMatchesFreshLex(t, host, "left")

        // ---- rows and columns: the context menu's table items, Backspace in an empty row
        let structure = "Intro.\n\n| A | B | C |\n|---|:-:|--:|\n| a1 | b1 | c1 |\n| a2 | b2 | c2 |\n\nBare:\n\nX | Y\n--|--\nx | y\n\nAfter.\n"
        let (sDoc, sHost, _) = try await openEditor(t, text: structure, name: "gridrows.md", size: NSSize(width: 1000, height: 900))
        await t.spin(30)
        sHost.styler.styleEverything()
        let stv = sHost.textView
        let stext = { stv.string as NSString }
        let sat = { (s: String) in stext().range(of: s).location }
        let scaret = { stv.selectedRange().location }
        let original = stext() as String
        let table = { () -> String in
            let start = sat("| A"), end = stext().range(of: "\n\nBare").location
            return start == NSNotFound || end == NSNotFound ? "" : stext().substring(with: NSRange(location: start, length: end + 1 - start))
        }
        func put(_ location: Int) async -> GridPlace? {
            stv.setSelectedRange(NSRange(location: location, length: 0))
            await t.spin(20)
            return sHost.gridPlace(at: scaret())
        }
        func valid(_ action: Selector) -> Bool? { sHost.validateGridMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) }
        func undo() async { stv.undoManager?.undo(); await t.spin(20) }
        for (name, cell) in [("| a1", 3), ("x | y", 0)] {
            if let p = await put(sat(name) + cell), let rows = sHost.gridTableRows(p) {
                t.equal(rows.rows.map(\.text).joined(), stext().substring(with: rows.range), "the rows of \(name) rebuilt from the text between their pipes: the same text")
            } else { t.check(false, "no rows for the table of \(name)") }
        }
        // a right click on the grid (drawn formatted: the caret elsewhere)
        _ = await put(2)
        if let window = stv.window, let r = renderedRow(sHost, at: sat("| a1")),
           let (frame, left) = sHost.gridRowFrame(stext().lineRange(for: NSRange(location: sat("| a1"), length: 0))) {
            let origin = TableRenderer.textOrigin(r, 1, rect: frame, left: left)
            let p = stv.convert(NSPoint(x: origin.x + r.layouts[1].caretRect(1).minX + 0.5, y: frame.midY), to: nil)
            let click = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let menu = stv.menu(for: click)
            t.equal(menu?.items.prefix(9).map(\.title) ?? [], ["Insert Row Above", "Insert Row Below", "Delete Row", "", "Insert Column Left", "Insert Column Right",
                                                                "Delete Column", "Align Column", ""], "a right click on a grid: the table items first")
            t.equal(scaret(), sat("b1") + 1, "... the caret in the cell clicked")
            t.check(renderedRow(sHost, at: sat("| a1"))?.raw == true, "... the grid drawn for editing")
            t.equal(stv.menu(for: click)?.items.filter { $0.identifier == EditorViewController.gridMenuItem }.count, 9, "... once, however often the menu is asked for")
            if let align = menu?.items.first(where: { $0.title == "Align Column" })?.submenu {
                align.update()
                t.equal(align.items.map { $0.state == .on }, [false, true, false], "... Align Column: the column's alignment ticked")
            } else { t.check(false, "no Align Column submenu") }
            let outside = NSEvent.mouseEvent(with: .rightMouseDown, location: stv.convert(NSPoint(x: stv.textContainerOrigin.x + 20, y: stv.textContainerOrigin.y + fragment(sHost, at: 2).midY), to: nil),
                                             modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            t.check(stv.menu(for: outside)?.items.contains { $0.identifier == EditorViewController.gridMenuItem } == false, "a right click outside a table: no table items")
        } else { t.check(false, "no row to right-click") }
        // columns
        _ = await put(sat("b1") + 1)
        sHost.luftigInsertColumnRight(nil)
        await t.spin(20)
        t.equal(table(), "| A | B |  | C |\n|---|:-:|---|--:|\n| a1 | b1 |  | c1 |\n| a2 | b2 |  | c2 |\n", "Insert Column Right: an empty column after the caret's")
        t.equal(scaret(), sat("| a1") + 12, "... the caret in its cell")
        await undo()
        t.equal(stext() as String, original, "... one undo step")
        _ = await put(sat("b1") + 1)
        sHost.luftigInsertColumnLeft(nil)
        await t.spin(20)
        t.equal(table(), "| A |  | B | C |\n|---|---|:-:|--:|\n| a1 |  | b1 | c1 |\n| a2 |  | b2 | c2 |\n", "Insert Column Left")
        t.equal(scaret(), sat("| a1") + 7, "... the caret in its cell")
        await undo()
        _ = await put(sat("b1") + 1)
        sHost.luftigDeleteColumn(nil)
        await t.spin(20)
        t.equal(table(), "| A | C |\n|---|--:|\n| a1 | c1 |\n| a2 | c2 |\n", "Delete Column")
        t.equal(scaret(), sat("c1"), "... the caret at the start of the next column's text")
        await undo()
        for (a, delimiter) in [(NSTextAlignment.center, "|:---:|:-:|--:|"), (.right, "|---:|:-:|--:|"), (.left, "|---|:-:|--:|")] {
            _ = await put(sat("a1") + 1)
            let item = NSMenuItem()
            item.tag = a.rawValue
            sHost.luftigAlignColumn(item)
            await t.spin(20)
            t.check(table().contains("| A | B | C |\n\(delimiter)\n| a1"), "Align Column \(a.rawValue): \(delimiter)")
            t.equal(scaret(), sat("a1") + 1, "... the caret where it was")
        }
        t.equal(stext() as String, original, "... back to the left: the delimiter row as it was")
        // rows
        _ = await put(sat("| A") + 2)
        t.check(valid(#selector(EditorViewController.luftigInsertRowAbove(_:))) == false && valid(#selector(EditorViewController.luftigDeleteRow(_:))) == false,
                "in the header: no row above it, no deleting it")
        t.check(valid(#selector(EditorViewController.luftigInsertRowBelow(_:))) == true && valid(#selector(EditorViewController.luftigDeleteColumn(_:))) == true,
                "... a row below it, deleting its column")
        sHost.luftigInsertRowBelow(nil)
        await t.spin(20)
        t.check(table().hasPrefix("| A | B | C |\n|---|:-:|--:|\n|  |  |  |\n| a1"), "Insert Row Below in the header: under the delimiter row")
        await undo()
        _ = await put(sat("b2") + 1)
        sHost.luftigInsertRowAbove(nil)
        await t.spin(20)
        let newRow = sat("| a1 | b1 | c1 |\n") + 17
        t.check(table().contains("| a1 | b1 | c1 |\n|  |  |  |\n| a2"), "Insert Row Above")
        t.equal(scaret(), newRow + 5, "... the caret in the same column")
        AuditEd.pressKey(sHost, AuditEd.Key.delete)
        await t.spin(20)
        t.check(table().contains("| a1 | b1 | c1 |\n|  |  |  |\n| a2"), "Backspace in an empty row's second cell: nothing")
        AuditEd.pressKey(sHost, AuditEd.Key.tab, mods: .shift)
        AuditEd.pressKey(sHost, AuditEd.Key.delete)
        await t.spin(20)
        t.equal(stext() as String, original, "... in its first cell: the row goes")
        t.equal(scaret(), sat("c1") + 2, "... the caret at the end of the row above")
        _ = await put(sat("a1") + 1)
        sHost.luftigDeleteRow(nil)
        await t.spin(20)
        t.equal(table(), "| A | B | C |\n|---|:-:|--:|\n| a2 | b2 | c2 |\n", "Delete Row")
        t.equal(scaret(), sat("a2") + 2, "... the caret in the row that took its place")
        await undo()
        _ = await put(sat("a2") + 1)
        sHost.luftigDeleteRow(nil)
        await t.spin(20)
        t.equal(scaret(), sat("a1") + 2, "Delete Row in the last row: the caret in the row above")
        await undo()
        t.equal(stext() as String, original, "... undone")
        // a table without outer pipes
        _ = await put(sat("x | y") + 4)
        sHost.luftigDeleteColumn(nil)
        await t.spin(20)
        t.check(stext().contains("Bare:\n\n|X |\n|--|\n|x |\n\nAfter."), "Delete Column, one column left: the rows get their outer pipes")
        if await put(sat("|x") + 1) != nil {
            t.check(valid(#selector(EditorViewController.luftigDeleteColumn(_:))) == false, "... and the last column cannot go")
        } else { t.check(false, "the one-column table is not a grid") }
        await undo()
        _ = await put(sat("x | y"))
        sHost.luftigInsertColumnLeft(nil)
        await t.spin(20)
        t.check(stext().contains("Bare:\n\n|  |X | Y\n---|--|--\n|  |x | y\n\nAfter."), "Insert Column Left before the first: a pipe before the empty cell")
        await undo()
        t.equal(stext() as String, original, "... undone")
        assertMatchesFreshLex(t, sHost, "rows and columns")
        sDoc.updateChangeCount(.changeCleared)
        t.close(sDoc)

        // ---- typing in the largest table that is drawn (just under the size bound): a keystroke in the grid against one in its Markdown
        var big = "# Big\n\n| id | name | value | note |\n|---:|:-----|:-----:|------|\n"
        var n = 0
        while (big as NSString).length < TableAligner.maxTableUnits - 200 { big += "| \(n) | name \(n % 17) | \(n * 37 % 1000) | a note **\(n % 3)** |\n"; n += 1 }
        big += "\nAfter.\n"
        let (bigDoc, bigHost, _) = try await openEditor(t, text: big, name: "gridbig.md", size: NSSize(width: 1000, height: 900))
        await t.spin(30)
        var medians: [Bool: Double] = [:]
        for grid in [true, false] {
            bigHost.provider.tables.editInGrid = grid
            let mid = (bigHost.textView.string as NSString).range(of: "| \(grid ? n / 2 : n / 3) | name").location + 2       // (a row of its own each)
            bigHost.textView.setSelectedRange(NSRange(location: mid, length: 0))
            await t.spin(30)
            var ms: [Double] = []
            for _ in 0..<15 {
                let t0 = SelfTest.nowMs()
                AuditEd.press(bigHost, "7", code: 0)
                bigHost.styler.styleVisible()
                bigHost.textView.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: mid, length: 1))
                ms.append(SelfTest.nowMs() - t0)
                await t.spin(2)
            }
            medians[grid] = ms.sorted()[ms.count / 2]
            bigHost.textView.setSelectedRange(NSRange(location: 2, length: 0))
            await t.spin(30)
        }
        t.note(String(format: "a keystroke in a %d-row table (%d characters): %.1f ms in the grid, %.1f ms in its Markdown (median of 15)", n, (big as NSString).length, medians[true] ?? -1, medians[false] ?? -1))
        // the whole table is laid out again either way (its columns follow every row); the grid's own share stays small
        let grid = medians[true] ?? 999, markdown = medians[false] ?? 0
        t.check(grid < max(40, 1.5 * markdown), String(format: "... in the grid within 1.5 times the Markdown's (%.1f ms vs %.1f ms)", grid, markdown))
        t.close(bigDoc)

        // ---- the file
        doc.updateChangeCount(.changeDone)
        let saved: Error? = await withCheckedContinuation { c in doc.save(to: url, ofType: doc.fileType ?? "net.daringfireball.markdown", for: .saveOperation) { c.resume(returning: $0) } }
        t.check(saved == nil && (try? String(contentsOf: url, encoding: .utf8)) == tv.string, "the saved file is the Markdown")
        t.close(doc)
    }
}
#endif
