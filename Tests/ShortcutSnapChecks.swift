import AppKit
import Carbon

func runShortcutSnapChecks() {
    let screen = ScreenshotAction.screen.native
    let clipboard = ScreenshotAction.screenClipboard.native
    precondition(screen.display == "⇧⌘3")
    precondition(clipboard.display == "⌃⇧⌘3")
    precondition(ScreenshotAction.selection.native.display == "⇧⌘4")
    precondition(ScreenshotAction.toolbar.native.display == "⇧⌘5")
    precondition(ScreenshotShortcuts.conflict(screen, action: .selection, aliases: [:]))
    precondition(!ScreenshotShortcuts.conflict(screen, action: .screen, aliases: [:]))
    let custom = ScreenshotKey(code: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey), label: "K")
    precondition(ScreenshotShortcuts.conflict(custom, action: .screen, aliases: [.toolbar: custom]))
    precondition(!ScreenshotShortcuts.conflict(custom, action: .toolbar, aliases: [.toolbar: custom]))

    let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let visible = CGRect(x: 0, y: 70, width: 1728, height: 1009)
    let shelf = CGRect(x: 1658, y: 0, width: 70, height: 1079)
    let area = ShelfWorkArea(display: display, visible: visible, shelf: shelf, mode: .beside)
    precondition(area.rightSnapFrame == CGRect(x: 829, y: 38, width: 829, height: 1009))
    precondition(area.isSnapEdge(CGPoint(x: 1650, y: 300)))
    precondition(!area.isSnapEdge(CGPoint(x: 1600, y: 300)))
    precondition(!area.isSnapEdge(CGPoint(x: 1727, y: 300)))
    precondition(!area.isSnapEdge(CGPoint(x: 1658, y: 10)))
    let cover = ShelfWorkArea(display: display, visible: visible, shelf: shelf)
    precondition(!cover.isSnapEdge(CGPoint(x: 1658, y: 300)))
    let original = ScreenWindow(owner: 123, number: 1, frame: CGRect(x: 1000, y: 200, width: 500, height: 400), level: 0)
    let start = CGPoint(x: 1100, y: 220)
    let near = CGPoint(x: 1650, y: 220)
    let moved = ScreenWindow(owner: 123, number: 1, frame: original.frame.offsetBy(dx: 550, dy: 0), level: 0)
    var drag = WindowSnapDrag(initial: original, start: start)
    precondition(!drag.update(window: original, pointer: near, area: area)) // content drag
    precondition(drag.update(window: moved, pointer: near, area: area))
    precondition(!drag.update(window: moved, pointer: CGPoint(x: 1500, y: 220), area: area))
    let resized = ScreenWindow(owner: 123, number: 1, frame: moved.frame.insetBy(dx: -20, dy: 0), level: 0)
    precondition(!drag.update(window: resized, pointer: near, area: area))
    precondition(!drag.update(window: moved, pointer: near, area: area))
    var missing = WindowSnapDrag(initial: original, start: start)
    precondition(!missing.update(window: nil, pointer: near, area: area))
    precondition(!missing.update(window: moved, pointer: near, area: area))
    print("PASS  Native shortcuts, conflicts, inner-edge right tile, move detection and resize cancellation")
}
