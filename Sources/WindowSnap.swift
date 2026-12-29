import AppKit

extension ShelfWorkArea {
    /// A right-half tile uses the desktop remaining after the pinned shelf.
    var rightSnapFrame: CGRect {
        let available = besideFrame
        let left = (available.width / 2).rounded(.down)
        return CGRect(x: available.minX + left, y: available.minY,
                      width: available.width - left, height: available.height)
    }

    func isSnapEdge(_ pointer: CGPoint) -> Bool {
        mode == .beside && pointer.y >= usable.minY && pointer.y < usable.maxY &&
        pointer.x >= shelf.minX - 20 && pointer.x < shelf.maxX - 5
    }

    func quartzPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: display.height - point.y)
    }

    func appKitFrame(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: display.height - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A mouse down alone is not a window drag. Confirm that the same visible
/// window actually translated without changing size, before showing a preview.
struct WindowSnapDrag {
    let initial: ScreenWindow
    let start: CGPoint
    private(set) var moved = false
    private(set) var cancelled = false

    mutating func update(window: ScreenWindow?, pointer: CGPoint, area: ShelfWorkArea) -> Bool {
        guard !cancelled, let window, window.number == initial.number, window.owner == initial.owner else {
            cancelled = true
            return false
        }
        guard abs(window.frame.width - initial.frame.width) <= 2,
              abs(window.frame.height - initial.frame.height) <= 2 else {
            cancelled = true // window resizing, not moving
            return false
        }
        let dx = window.frame.minX - initial.frame.minX
        let dy = window.frame.minY - initial.frame.minY
        if hypot(dx, dy) >= 6 && hypot(pointer.x - start.x, pointer.y - start.y) >= 6 {
            moved = true
        }
        return moved && area.isSnapEdge(pointer) && !area.rightSnapFrame.isEmpty
    }
}

/// A click-through overlay is never a drop target and cannot take focus.
final class WindowSnapPreview {
    private let panel = ShelfPanel(level: .floating, title: "Window Snap Preview")

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.19).cgColor
        view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 9
        panel.contentView = view
    }

    func show(_ rect: CGRect) {
        if panel.frame != rect { panel.setFrame(rect, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }
}
