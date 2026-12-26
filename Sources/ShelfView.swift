import AppKit

private final class HoverPreview: NSView {
    var data: PreviewData?
    override var isFlipped: Bool { true }
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    override func draw(_ dirtyRect: NSRect) {
        guard let data else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
        gray(0.113).setFill()
        path.fill()
        gray(0.34).setStroke()
        path.stroke()
        let box = NSRect(x: 8, y: 8, width: bounds.width - 16, height: bounds.height - 44)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).addClip()
        let frame = ShelfStyle.fit(data.image.size, in: box)
        data.image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1,
                        respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()

        let date = Self.formatter.string(from: data.capture.id.created)
        let size = "\(Int(data.pixelSize.width)) × \(Int(data.pixelSize.height))"
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let dimensions = NSAttributedString(string: size, attributes: [.font: font, .foregroundColor: ShelfStyle.muted])
        let leftEdge = bounds.width - dimensions.size().width - 13
        dimensions.draw(at: NSPoint(x: leftEdge, y: bounds.height - 25))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        date.draw(in: NSRect(x: 13, y: bounds.height - 25, width: leftEdge - 22, height: 18),
                  withAttributes: [.font: font, .foregroundColor: ShelfStyle.text, .paragraphStyle: style])
    }
}

/// Keep only visible rows alive. A 5,000-shot folder costs the same number
/// of AppKit views as a single screenful.
final class GalleryView: NSView {
    override var isFlipped: Bool { true }
    let cache = PreviewCache()
    private var shots: [Capture] = []
    private var cells: [Int: ShotCell] = [:]
    private var dragged: ShotCell?
    private var pending: ([Capture], Bool)?
    private var previewOwner: ShotCell?
    private lazy var previewView = HoverPreview()
    private lazy var previewPanel: ShelfPanel = {
        let panel = ShelfPanel(level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1),
                               title: "Screenshot preview")
        panel.contentView = previewView
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        return panel
    }()

    var onCopy: ((Capture) -> Void)?
    var onTrash: ((Capture) -> Void)?
    var onRefresh: (() -> Void)?
    var onInteractionEnded: (() -> Void)?
    var isDragging: Bool { dragged != nil }
    private(set) var isShowingMenu = false

    func showMenu(_ menu: NSMenu, with event: NSEvent, for cell: ShotCell) {
        isShowingMenu = true
        defer { isShowingMenu = false; onInteractionEnded?() }
        NSMenu.popUpContextMenu(menu, with: event, for: cell)
    }

    func clearHover() {
        cells.values.forEach { $0.clearHover() }
        dismissPreview()
    }

    func beginDrag(_ sender: ShotCell) { dragged = sender; dismissPreview() }
    func endDrag() {
        dragged = nil
        if let (items, top) = pending {
            pending = nil
            setItems(items, toTop: top)
        } else {
            updateVisibleCells()
        }
        onInteractionEnded?()
    }

    func setItems(_ items: [Capture], toTop: Bool) {
        if dragged != nil { pending = (items, toTop); return }
        dismissPreview()
        shots = items
        let scroll = enclosingScrollView
        let y = toTop ? 0 : (scroll?.contentView.bounds.minY ?? 0)
        resizeToViewport()
        scroll?.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, bounds.height - (scroll?.contentSize.height ?? 0)))))
        if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
        updateVisibleCells()
    }

    func resizeToViewport() {
        guard let scroll = enclosingScrollView else { return }
        let size = NSSize(width: scroll.contentSize.width,
                          height: max(scroll.contentSize.height, ShelfStyle.rowHeight * CGFloat(shots.count) + 10))
        if frame.size != size { setFrameSize(size) }
        updateVisibleCells()
    }

    func updateVisibleCells() {
        guard let clip = enclosingScrollView?.contentView, !clip.bounds.isEmpty, dragged == nil else { return }
        let row = ShelfStyle.rowHeight
        let start = min(shots.count, max(0, Int(clip.bounds.minY / row) - 1))
        let end = max(start, min(shots.count, Int(clip.bounds.maxY / row) + 2))
        for (index, cell) in cells where !(start..<end).contains(index) || cell.capture != shots[index] {
            cell.clearHover()
            cell.removeFromSuperview()
            cells.removeValue(forKey: index)
        }
        for index in start..<end {
            let frame = NSRect(x: 0, y: 5 + CGFloat(index) * row, width: bounds.width, height: row)
            if let cell = cells[index] {
                cell.frame = frame
            } else {
                let cell = ShotCell(capture: shots[index], gallery: self)
                cell.frame = frame
                cells[index] = cell
                addSubview(cell)
            }
        }
    }

    func flash(_ shot: Capture) {
        cells.values.first(where: { $0.capture == shot })?.showCheckmark()
    }

    func showPreview(_ data: PreviewData, from cell: ShotCell) {
        guard let window, window.isVisible, window.isOnActiveSpace,
              let screen = window.screen, cell.window === window else { return }
        let anchor = window.convertToScreen(cell.convert(cell.bounds, to: nil))
        let usable = screen.visibleFrame.insetBy(dx: 10, dy: 8)
        let imageSize = ShelfStyle.fit(data.image.size, in: CGRect(x: 0, y: 0, width: 312, height: 280)).size
        let size = CGSize(width: max(288, imageSize.width + 16), height: max(56, imageSize.height) + 44)
        let origin = CGPoint(x: window.frame.minX - size.width - 10,
                             y: max(usable.minY, min(usable.maxY - size.height, anchor.midY - size.height/2)))
        previewOwner = cell
        previewView.data = data
        previewPanel.level = .init(rawValue: window.level.rawValue + 1)
        previewPanel.setFrame(CGRect(origin: origin, size: size), display: false)
        previewView.needsDisplay = true
        previewPanel.orderFrontRegardless()
    }

    func dismissPreview(for cell: ShotCell? = nil) {
        guard previewOwner != nil, cell == nil || cell === previewOwner else { return }
        previewPanel.orderOut(nil)
        previewView.data = nil
        previewOwner = nil
    }
}

final class ShelfView: NSView {
    private let scroll = NSScrollView()
    private let indicator = NSView()
    let gallery = GalleryView()
    let deleteAll = ShelfButton("Delete all", glyph: "trash", tooltip: "Move all screenshots to the Trash…")
    let hide = ShelfButton("Hide", glyph: "eye", tooltip: "Hide the shelf. Click its camera in the menu bar to bring it back.")
    let capture = ShelfButton("Capture", glyph: "camera.viewfinder", tooltip: "Open the macOS screenshot toolbar (⇧⌘5)", quiet: true)
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .allowed
        scroll.automaticallyAdjustsContentInsets = false
        scroll.borderType = .noBorder
        scroll.documentView = gallery
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.setAccessibilityLabel("Screenshots, newest first")
        addSubview(scroll)
        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = gray(0.59).cgColor
        indicator.layer?.cornerRadius = 1
        indicator.isHidden = true
        addSubview(indicator)
        addSubview(deleteAll)
        addSubview(hide)
        addSubview(capture)
        deleteAll.isEnabled = false
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                          object: scroll.contentView, queue: .main) { [weak self] _ in
            self?.gallery.dismissPreview()
            self?.gallery.updateVisibleCells()
            self?.updateIndicator()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func show(_ items: [Capture], toTop: Bool) {
        deleteAll.isEnabled = !items.isEmpty
        capture.isHidden = !items.isEmpty
        gallery.setItems(items, toTop: toTop)
        updateIndicator()
    }

    override func layout() {
        super.layout()
        let h = ShelfStyle.controlHeight
        let w = bounds.width
        deleteAll.frame = NSRect(x: 0, y: bounds.height - h, width: w, height: h)
        hide.frame = NSRect(x: 0, y: 0, width: w, height: h)
        capture.frame = NSRect(x: 0, y: (bounds.midY - 34).rounded(), width: w, height: 68)
        scroll.frame = NSRect(x: 0, y: h + 1, width: w, height: max(0, bounds.height - 2 * h - 2))
        gallery.resizeToViewport()
        updateIndicator()
    }

    private func updateIndicator() {
        let viewport = scroll.contentView.bounds
        let length = gallery.bounds.height
        guard length > viewport.height + 1, viewport.height > 0 else { indicator.isHidden = true; return }
        let track = max(0, scroll.frame.height - 12)
        let handle = max(18, (track * viewport.height / length).rounded())
        let fraction = max(0, min(1, viewport.minY / (length - viewport.height)))
        let y = scroll.frame.maxY - 6 - handle - (track - handle) * fraction
        indicator.frame = NSRect(x: bounds.width - 3, y: y.rounded(), width: 2, height: handle)
        indicator.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        ShelfStyle.background.setFill()
        bounds.fill()
        ShelfStyle.edge.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        for y in [ShelfStyle.controlHeight, bounds.height - ShelfStyle.controlHeight - 1] {
            NSRect(x: 9, y: y, width: bounds.width - 18, height: 1).fill()
        }
    }
}
