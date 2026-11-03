#if LUFTIG_SELFTEST
// SelfTestOutlineResize.swift - outline-resize: the outline's right edge is dragged to resize it (OutlineResizeHandle). The handle sits on the boundary
// (a click there reaches it, not the outline or the text), a drag resizes this window's outline at once, letting go stores the width and the other
// window follows, the width stays in 120 ... 480 and leaves the text its minimum, the handle hides with the outline, the default comes back.

import AppKit

extension SelfTestScenarios {
    static let outlineResizeScenarios: [SelfTest.Scenario] = [
        .init(name: "outline-resize", summary: "the outline's right edge dragged: the handle on the boundary, the width live, stored on letting go, other windows follow, the limits, hidden with the outline", run: { t in try await outlineResize(t) }),
    ]

    @MainActor static func outlineResize(_ t: SelfTest.T) async throws {
        try await preservingSettings {
            let text = "# One\n\nText.\n\n## Two with a heading long enough to be cut off in a narrow outline\n\nMore text.\n"
            let (docA, a, _) = try await openEditor(t, text: text, name: "a.md", size: NSSize(width: 1100, height: 700))
            let (docB, b, _) = try await openEditor(t, text: text, name: "b.md", size: NSSize(width: 1100, height: 700))
            await t.spin(30)
            let root = a.view
            func inRoot(_ v: NSView) -> NSRect { v.convert(v.bounds, to: root) }
            t.equal(a.outline.width, EditorPreferences.defaultOutlineWidth, "the outline starts at its default width")
            let edge = inRoot(a.outline).maxX, handle = inRoot(a.outlineHandle)
            t.check(handle.minX < edge && handle.maxX > edge && handle.height > 100, "the handle lies on the outline's right edge (\(NSStringFromRect(handle)), edge \(edge))")
            t.check(handle.width >= 15 && edge - handle.minX <= OutlineResizeHandle.inside + 0.5, "... 16 pt wide, mostly in the gap before the text, hardly over the outline (\(handle.width) pt, \(edge - handle.minX) pt over it)")
            t.check(handle.maxX <= inRoot(a.scrollView).minX + a.textView.textContainerOrigin.x, "... and never over the text")
            t.check(root.hitTest(root.convert(NSPoint(x: edge + 1, y: handle.midY), from: root)) === a.outlineHandle, "a click on the boundary reaches the handle")
            let textBefore = inRoot(a.scrollView).width
            // a drag: live in this window, stored on letting go
            a.outlineHandle.beginDrag(at: 500)
            a.outlineHandle.drag(to: 580)
            root.layoutSubtreeIfNeeded()
            t.equal(a.outline.width, EditorPreferences.defaultOutlineWidth + 80, "dragging 80 pt to the right: the outline is 80 pt wider")
            t.check(abs(inRoot(a.scrollView).width - (textBefore - 80)) < 1, "... and the text 80 pt narrower")
            t.equal(b.outline.width, EditorPreferences.defaultOutlineWidth, "... the other window waits for the end of the drag")
            a.outlineHandle.endDrag()
            await t.spin(20)
            t.equal(EditorPreferences.outlineWidth, EditorPreferences.defaultOutlineWidth + 80, "letting go stores the width")
            t.equal(b.outline.width, EditorPreferences.defaultOutlineWidth + 80, "... and the other window follows")
            // the limits
            a.outlineHandle.beginDrag(at: 500); a.outlineHandle.drag(to: -1000); a.outlineHandle.endDrag()
            t.equal(a.outline.width, EditorPreferences.outlineWidthRange.lowerBound, "dragged far to the left: the narrowest outline")
            a.outlineHandle.beginDrag(at: 0); a.outlineHandle.drag(to: 3000); a.outlineHandle.endDrag()
            root.layoutSubtreeIfNeeded()
            t.equal(a.outline.width, EditorPreferences.outlineWidthRange.upperBound, "dragged far to the right: the widest outline")
            a.view.window?.setContentSize(NSSize(width: 700, height: 700)); root.layoutSubtreeIfNeeded()
            a.outlineHandle.beginDrag(at: 0); a.outlineHandle.drag(to: 3000); a.outlineHandle.endDrag()
            root.layoutSubtreeIfNeeded()
            t.check(inRoot(a.scrollView).width >= OutlineResizeHandle.minTextWidth - 1, "in a narrow window the text keeps its minimum (\(Int(inRoot(a.scrollView).width)) pt, outline \(Int(a.outline.width)))")
            // hidden with the outline; the default back
            EditorPreferences.showOutline = false
            await t.spin(20)
            t.check(a.outlineHandle.isHidden, "the outline hidden: no handle")
            EditorPreferences.showOutline = true
            await t.spin(20)
            t.check(!a.outlineHandle.isHidden, "shown again: the handle too")
            EditorPreferences.outlineWidth = EditorPreferences.defaultOutlineWidth
            await t.spin(20)
            t.check(a.outline.width == EditorPreferences.defaultOutlineWidth && b.outline.width == EditorPreferences.defaultOutlineWidth, "the default width back in every window")
            t.close(docA); t.close(docB)
        }
    }
}
#endif
