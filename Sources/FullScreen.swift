import AppKit

enum FullScreenMode: String, CaseIterable {
    case cover, beside

    var title: String {
        switch self {
        case .cover: return "Let Apps Cover the Shelf"
        case .beside: return "Fill Beside the Shelf"
        }
    }

    var detail: String {
        switch self {
        case .cover: return "Show the shelf for 10 seconds after a screenshot."
        case .beside: return "Use a maximized desktop window. Requires Accessibility."
        }
    }
}

/// A temporary reveal never changes the eye button's saved preference.
struct ShelfVisibility {
    static let duration: TimeInterval = 10
    private(set) var revealUntil: TimeInterval?
    private(set) var covered = false
    private(set) var hidden: Bool

    init(hidden: Bool) { self.hidden = hidden }

    mutating func setCovered(_ value: Bool) {
        covered = value
        if !value { revealUntil = nil }
    }

    mutating func setHidden(_ value: Bool) {
        hidden = value
        if value { revealUntil = nil }
    }

    mutating func reveal(at now: TimeInterval) {
        if covered && !hidden { revealUntil = now + Self.duration }
    }

    func visible(at now: TimeInterval, interacting: Bool = false) -> Bool {
        !hidden && (!covered || interacting || (revealUntil.map { now < $0 } ?? false))
    }

    func watchesEdge(enabled: Bool, mode: FullScreenMode) -> Bool {
        enabled && mode == .cover && covered && !hidden
    }
}

/// Dwell and dismissal are independent of the ten-second capture timer.
/// The pointer and the shelf both use AppKit screen coordinates.
struct ShelfEdgeReveal {
    private var enteredAt: TimeInterval?
    private var leftAt: TimeInterval?
    private(set) var isOpen = false

    mutating func update(pointer: CGPoint, shelf: CGRect, visible: Bool,
                         buttonsDown: Bool, now: TimeInterval) {
        if buttonsDown && !isOpen {
            enteredAt = nil
            return
        }
        if shelf.contains(pointer) {
            leftAt = nil
            // A user working in a timed reveal can stay past the deadline.
            if visible || isOpen {
                isOpen = true
                enteredAt = nil
            } else if pointer.x >= shelf.maxX - 3 && !buttonsDown {
                if enteredAt == nil { enteredAt = now }
                if let enteredAt, now >= enteredAt + 0.15 { isOpen = true }
            } else {
                enteredAt = nil
            }
        } else {
            enteredAt = nil
            guard isOpen else { return }
            if leftAt == nil { leftAt = now }
            if let leftAt, now >= leftAt + 0.4 { self = Self() }
        }
    }
}

/// Bounds and process IDs are available without recording screen contents.
/// All rectangles here use Quartz points measured from the top left.
struct ScreenWindow: Equatable {
    let owner: pid_t
    let number: CGWindowID
    let frame: CGRect
    let level: Int

    static func onScreen() -> [ScreenWindow]? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return nil }
        let applications = Set(NSWorkspace.shared.runningApplications.lazy
            .filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= 0, layer < 25,
                  (info[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 120, rect.height >= 120
            else { return nil }
            // Exclude the Dock, notification layer, wallpaper, screen dimmers
            // and other transparent windows that span an entire display.
            if !applications.contains(pid) {
                guard layer == 0, let owner = info[kCGWindowOwnerName as String] as? String,
                      !["Window Server", "WindowServer", "WindowManager", "Dock", "Notification Center",
                        "Control Center", "SystemUIServer", "screencaptureui", "Wallpaper"].contains(owner)
                else { return nil }
            }
            return ScreenWindow(owner: pid, number: number, frame: rect, level: layer)
        }
    }
}

struct ScreenCoverage: Equatable {
    enum Kind { case fullScreen, maximized, split }
    let kind: Kind
    let window: ScreenWindow
}

extension ShelfWorkArea {
    /// Native full screen can start below a MacBook camera housing, yet
    /// extend to the bottom of the display where the Dock normally lives.
    func spansHeight(_ frame: CGRect) -> Bool {
        frame.minY <= max(display.minY, usable.minY) + 2 && frame.maxY >= display.maxY - 2
    }

    func fillsDesktop(_ frame: CGRect) -> Bool {
        // Allow small margins from macOS window tiling and rounded corners.
        frame.insetBy(dx: -10, dy: -10).contains(usable) && frame.maxX > shelf.minX + 1
    }

    var besideFrame: CGRect {
        CGRect(x: usable.minX, y: usable.minY, width: max(0, shelf.minX - usable.minX), height: usable.height)
    }

    func coverage(of windows: [ScreenWindow]) -> ScreenCoverage? {
        // Quartz orders the list front-to-back. Ignore another monitor's
        // windows, small floating tools and cross-display windows.
        let local = windows.filter {
            display.insetBy(dx: -4, dy: -4).contains($0.frame)
                && $0.frame.width >= min(200, display.width / 4)
                && $0.frame.height >= min(150, display.height / 4)
        }
        let tall = local.filter { spansHeight($0.frame) }
        if let full = tall.first(where: { $0.frame.minX <= display.minX + 2 && $0.frame.maxX >= display.maxX - 2 }) {
            return ScreenCoverage(kind: .fullScreen, window: full)
        }
        // Split View must never be torn apart by the automatic fitting mode.
        if let right = tall.first(where: { $0.frame.maxX >= display.maxX - 2 }),
           tall.contains(where: {
               $0.number != right.number && $0.frame.minX <= display.minX + 2
                   && abs($0.frame.maxX - right.frame.minX) <= 24
           }) {
            return ScreenCoverage(kind: .split, window: right)
        }
        // A smaller foreground document can sit above a maximized window.
        // Only the frontmost normal document determines desktop coverage.
        if let front = local.first(where: { $0.level == 0 }), fillsDesktop(front.frame) {
            return ScreenCoverage(kind: .maximized, window: front)
        }
        return nil
    }
}
