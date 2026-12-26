import AppKit

func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
}

enum ShelfStyle {
    static let background = gray(0.125)
    static let edge = gray(0.275)
    static let text = gray(0.91)
    static let muted = gray(0.64)
    static let rowHeight: CGFloat = 56
    static let controlHeight: CGFloat = 61

    static func width(points: CGFloat, millimeters: CGFloat) -> CGFloat {
        guard millimeters.isFinite, millimeters > 50, points > 0 else { return 64 }
        return max(58, min(94, (15 * points / millimeters).rounded()))
    }

    static func frame(on screen: NSScreen) -> NSRect {
        let w = width(points: screen.frame.width, millimeters: CGDisplayScreenSize(screen.displayID).width)
        // The Dock is centered along the bottom on this Mac. Use the empty
        // corner below visibleFrame, and respect side Docks and the menu bar.
        return NSRect(x: screen.visibleFrame.maxX - w, y: screen.frame.minY, width: w,
                      height: screen.visibleFrame.maxY - screen.frame.minY)
    }

    static func text(_ string: String, at center: NSPoint, font: NSFont, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let extent = string.size(withAttributes: attrs)
        string.draw(at: NSPoint(x: (center.x - extent.width / 2).rounded(),
                               y: (center.y - extent.height / 2).rounded()), withAttributes: attrs)
    }

    static func symbol(_ name: String, at point: CGPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return }
        let frame = CGRect(x: (point.x - symbol.size.width / 2).rounded(),
                           y: (point.y - symbol.size.height / 2).rounded(),
                           width: symbol.size.width, height: symbol.size.height)
        symbol.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        let scale = min(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
        let width = (size.width * scale).rounded(), height = (size.height * scale).rounded()
        return CGRect(x: (rect.midX - width / 2).rounded(), y: (rect.midY - height / 2).rounded(),
                      width: width, height: height)
    }
}

final class ShelfPanel: NSPanel {
    init(level: NSWindow.Level = .floating, title: String = "Mac Easy Snapshot") {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.title = title
        self.level = level
        self.isReleasedWhenClosed = false
        self.appearance = NSAppearance(named: .darkAqua)
        self.backgroundColor = ShelfStyle.background
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.becomesKeyOnlyIfNeeded = true
        self.isFloatingPanel = true
        self.isMovable = false
        self.isExcludedFromWindowsMenu = true
        self.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary,
                                   .ignoresCycle, .fullScreenAuxiliary]
        self.animationBehavior = .none
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class ShelfButton: NSButton {
    private let glyph: String
    private let quiet: Bool
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    var onPress: (() -> Void)?

    init(_ title: String, glyph: String, tooltip: String, quiet: Bool = false) {
        self.glyph = glyph
        self.quiet = quiet
        super.init(frame: .zero)
        self.title = title
        self.toolTip = tooltip
        self.isBordered = false
        self.focusRingType = .none
        self.target = self
        self.action = #selector(press)
        setAccessibilityLabel(title)
        setAccessibilityHelp(tooltip)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func press() { onPress?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || isHighlighted) {
            (isHighlighted ? gray(0.31) : gray(0.215)).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 5), xRadius: 9, yRadius: 9).fill()
        }
        let ink = !isEnabled ? gray(0.53) : ((quiet && !hovered) ? ShelfStyle.muted : ShelfStyle.text)
        ShelfStyle.symbol(glyph, at: NSPoint(x: bounds.midX, y: bounds.midY - 8),
                          size: quiet ? 21 : 16, color: ink, weight: .regular)
        ShelfStyle.text(title, at: NSPoint(x: bounds.midX, y: bounds.midY + 12),
                        font: .systemFont(ofSize: 10.5, weight: .medium), color: ink)
    }
}

final class PreviewData {
    let capture: Capture
    let image: NSImage
    let pixelSize: NSSize
    init(_ capture: Capture, _ cg: CGImage, _ pixelSize: NSSize) {
        self.capture = capture
        self.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        self.pixelSize = pixelSize
    }
}

final class PreviewCache {
    private let cache = NSCache<NSURL, PreviewData>()
    private let work = OperationQueue()
    init() {
        work.maxConcurrentOperationCount = 2
        work.qualityOfService = .userInitiated
        cache.totalCostLimit = 18 * 1024 * 1024
    }

    @discardableResult
    func load(_ capture: Capture, then display: @escaping (PreviewData) -> Void) -> Operation? {
        if let data = cache.object(forKey: capture.url as NSURL), data.capture == capture {
            display(data)
            return nil
        }
        let task = BlockOperation()
        task.addExecutionBlock { [weak task, weak self] in
            guard task?.isCancelled == false,
                  let (cg, size) = capture.thumbnail(maxPixels: 640) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let data = PreviewData(capture, cg, size)
                self.cache.setObject(data, forKey: capture.url as NSURL, cost: cg.bytesPerRow * cg.height)
                display(data)
            }
        }
        work.addOperation(task)
        return task
    }

    func clear() {
        work.cancelAllOperations()
        cache.removeAllObjects()
    }
}
