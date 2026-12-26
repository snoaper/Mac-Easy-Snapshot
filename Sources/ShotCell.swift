import AppKit

final class ShotCell: NSView, NSDraggingSource {
    let capture: Capture
    weak var gallery: GalleryView?
    private var preview: PreviewData?
    private var decoding: Operation?
    private var tracking: NSTrackingArea?
    private var hoverTimer: Timer?
    private var checkTimer: Timer?
    private var hovered = false
    private var checked = false
    private var start: NSPoint?
    private var dragging = false

    init(capture: Capture, gallery: GalleryView) {
        self.capture = capture
        self.gallery = gallery
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(capture.url.deletingPathExtension().lastPathComponent)
        setAccessibilityHelp("Click to copy. Drag to attach a file or save a copy. Right-click for more actions.")
        decoding = gallery.cache.load(capture) { [weak self] data in
            guard let self, self.capture == data.capture else { return }
            self.preview = data
            self.needsDisplay = true
            if self.hovered, self.hoverTimer == nil { self.showPreview() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { decoding?.cancel() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { copyShot(); return true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
            self?.hoverTimer = nil
            self?.showPreview()
        }
    }
    override func mouseExited(with event: NSEvent) { clearHover() }

    private func showPreview() {
        guard hovered, let preview, let window, start == nil, !dragging, NSEvent.pressedMouseButtons == 0,
              visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        gallery?.showPreview(preview, from: self)
    }

    func clearHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hovered = false
        gallery?.dismissPreview(for: self)
        needsDisplay = true
    }

    func showCheckmark() {
        checkTimer?.invalidate()
        checked = true
        needsDisplay = true
        checkTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            self?.checked = false
            self?.needsDisplay = true
        }
    }

    private var tile: CGRect { bounds.insetBy(dx: 6, dy: 4) }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: tile, xRadius: 6, yRadius: 6)
        gray(0.062).setFill()
        path.fill()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let preview {
            let frame = ShelfStyle.fit(preview.image.size, in: tile)
            preview.image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: dragging ? 0.42 : 1,
                               respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else {
            ShelfStyle.symbol("photo", at: CGPoint(x: tile.midX, y: tile.midY), size: 15, color: ShelfStyle.muted)
        }
        if checked {
            gray(0, 0.68).setFill()
            tile.fill()
            ShelfStyle.symbol("checkmark", at: CGPoint(x: tile.midX, y: tile.midY),
                              size: 17, color: .white, weight: .semibold)
        }
        NSGraphicsContext.restoreGraphicsState()
        let rim = NSBezierPath(roundedRect: tile.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        (hovered || checked ? gray(0.91) : gray(1, 0.19)).setStroke()
        rim.lineWidth = 1
        rim.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        start = convert(event.locationInWindow, from: nil)
        clearHover()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, !dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
        self.start = nil
        guard Capture(at: capture.url) == capture else { gallery?.onRefresh?(); return }

        let item = NSDraggingItem(pasteboardWriter: capture.url as NSURL)
        let icon = preview?.image ?? NSWorkspace.shared.icon(forFile: capture.url.path)
        let size = ShelfStyle.fit(icon.size, in: NSRect(x: 0, y: 0, width: 96, height: 82)).size
        let imageFrame = NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height)
        item.setDraggingFrame(imageFrame, contents: icon)
        dragging = true
        gallery?.beginDrag(self)
        needsDisplay = true
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        guard start != nil, !dragging, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        copyShot()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        start = nil
        gallery?.endDrag()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        clearHover()
        let menu = NSMenu()
        func option(_ title: String, _ symbol: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        option("Copy Image", "doc.on.doc", #selector(copyShot))
        option("Open", "arrow.up.forward.app", #selector(openShot))
        option("Show in Finder", "folder", #selector(reveal))
        menu.addItem(.separator())
        option("Move to Trash", "trash", #selector(trashShot))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func copyShot() { gallery?.onCopy?(capture) }
    @objc private func openShot() { NSWorkspace.shared.open(capture.url) }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([capture.url]) }
    @objc private func trashShot() { gallery?.onTrash?(capture) }
}
