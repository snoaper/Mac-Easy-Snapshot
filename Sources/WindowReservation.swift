import AppKit
import ApplicationServices

// Accessibility and Quartz use a top-left origin on the primary display.
struct ShelfWorkArea: Equatable {
    let display: CGRect
    let usable: CGRect
    let shelf: CGRect
    let mode: FullScreenMode
    let fitOrdinary: Bool

    init(display: CGRect, visible: CGRect, shelf: CGRect, mode: FullScreenMode = .cover,
         fitOrdinary: Bool = true) {
        func topLeft(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: display.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        self.display = topLeft(display)
        self.usable = topLeft(visible)
        self.shelf = topLeft(shelf)
        self.mode = mode
        self.fitOrdinary = fitOrdinary
    }

    func fittedFrame(for frame: CGRect) -> CGRect? {
        guard !frame.isEmpty, display.insetBy(dx: -1, dy: -1).contains(frame),
              frame.intersects(shelf), frame.maxX > shelf.minX + 0.5 else { return nil }
        if fillsDesktop(frame) {
            guard mode == .beside, !besideFrame.isEmpty else { return nil }
            return besideFrame
        }
        guard fitOrdinary, frame.height < display.height - 1 else { return nil }
        let available = shelf.minX - usable.minX
        guard available > 0 else { return nil }
        var result = frame
        // Keep floating windows at their original size. Leave the left edge of
        // maximized windows alone, including any Dock or Stage Manager inset.
        let tiled = frame.height >= usable.height - 2 && frame.width >= usable.width * 0.25
        if frame.width <= available && !tiled {
            result.origin.x = shelf.minX - frame.width
        } else {
            result.size.width = shelf.minX - frame.minX
        }
        return result.isEmpty ? nil : result
    }
}

private let windowChanged = Notification.Name("Shelf.WindowGeometryChanged")

/// All public operations are called on the main thread. Other applications can
/// stall during AX calls, so keep those calls off the shelf's UI thread.
final class WindowReservation: NSObject {
    private let queue = DispatchQueue(label: "Shelf.WindowReservation", qos: .userInitiated)
    private let client = WindowClient()
    private var area: ShelfWorkArea?
    private var scanning = false
    private var fittingFullScreen = false
    private var pendingExit = false
    private var inSplitView = false

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didActivateApplicationNotification,
                      NSWorkspace.didLaunchApplicationNotification,
                      NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didUnhideApplicationNotification,
                      NSWorkspace.activeSpaceDidChangeNotification,
                      NSWorkspace.didWakeNotification] {
            center.addObserver(self, selector: #selector(schedule(_:)), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(schedule(_:)),
                                               name: windowChanged, object: nil)
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    func update(_ next: ShelfWorkArea?) {
        guard next != area else { return }
        cancelScan()
        if let current = area {
            let reset = next?.display != current.display || next?.mode != .beside
            if reset { pendingExit = false }
            queue.async { [client] in client.restore(on: next?.display, resetExit: reset) }
        }
        area = next
        schedule()
    }

    /// Called by the display monitor. Only the opt-in mode can move another
    /// app out of its native full-screen Space. Keep AX operations off main.
    func observe(_ coverage: ScreenCoverage?, changed: Bool) {
        let wasSplit = inSplitView
        inSplitView = coverage?.kind == .split
        guard let area else { return }
        if wasSplit && !inSplitView { schedule() }
        guard area.mode == .beside else { return }
        if changed { schedule() }
        guard !fittingFullScreen, NSEvent.pressedMouseButtons == 0,
              pendingExit || changed || coverage?.kind == .fullScreen else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        fittingFullScreen = true
        queue.async { [self] in
            let waiting = client.fitFullScreen(coverage, front: front, in: area)
            DispatchQueue.main.async {
                self.fittingFullScreen = false
                self.pendingExit = waiting && self.area?.mode == .beside
            }
        }
    }

    func snap(_ candidate: ScreenWindow, in targetArea: ShelfWorkArea) {
        guard area == targetArea, !inSplitView, isTrusted else { return }
        cancelScan()
        queue.async { [self] in
            client.snap(candidate, in: targetArea)
            DispatchQueue.main.async { self.schedule() }
        }
    }

    func stop() {
        area = nil
        cancelScan()
        queue.sync { client.restore(on: nil) }
    }

    private func cancelScan() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(scan), object: nil)
    }

    @objc private func schedule(_ notification: Notification? = nil) {
        guard area != nil else { return }
        cancelScan()
        perform(#selector(scan), with: nil, afterDelay: 0.18)
    }

    @objc private func scan() {
        guard let area, !inSplitView else { return }
        guard !scanning, NSEvent.pressedMouseButtons == 0 else { schedule(); return }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid()
        }
        let pids = Set(apps.map(\.processIdentifier))
        scanning = true
        queue.async { [self] in
            client.fitWindows(in: area, pids: pids)
            DispatchQueue.main.async { self.scanning = false }
        }
    }
}

private final class WindowClient {
    private struct Adjustment {
        let original: CGRect
        let applied: CGRect
        let pid: pid_t
        let when = ProcessInfo.processInfo.systemUptime

        func skip(_ frame: CGRect) -> Bool {
            // Some window managers immediately reapply their own layout.
            frame == applied || ProcessInfo.processInfo.systemUptime - when < 0.8
        }
    }
    private var adjustments = [AXUIElement: Adjustment]()
    private var observers = [pid_t: AXObserver]()

    private struct Exiting {
        let pid: pid_t
        let window: AXUIElement
        let started = ProcessInfo.processInfo.systemUptime
    }
    private var exiting: Exiting?
    private var attempted: CGWindowID?

    /// macOS can report success when resizing a native full-screen window
    /// but ignore the size. Ask the focused window to return to its desktop,
    /// wait for the Space transition, then fit that exact window.
    func fitFullScreen(_ coverage: ScreenCoverage?, front: pid_t?, in area: ShelfWorkArea) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if let exit = exiting {
            let elapsed = ProcessInfo.processInfo.systemUptime - exit.started
            guard elapsed < 4, front == exit.pid else { exiting = nil; return false }
            guard elapsed > 0.55, isOrdinary(exit.window), let frame = frame(of: exit.window),
                  area.display.insetBy(dx: -2, dy: -2).contains(frame),
                  let focused = read(AXUIElementCreateApplication(exit.pid), kAXFocusedWindowAttribute),
                  CFEqual(focused, exit.window), !area.besideFrame.isEmpty else { return true }
            if frame != area.besideFrame, apply(area.besideFrame, to: exit.window, replacing: frame) {
                remember(exit.window, pid: exit.pid, original: frame, requested: area.besideFrame)
            }
            exiting = nil
            attempted = nil
            return false
        }

        guard let cover = coverage, cover.kind == .fullScreen else { attempted = nil; return false }
        let target = cover.window
        guard target.level == 0, target.owner == front, attempted != target.number else { return false }
        let app = AXUIElementCreateApplication(target.owner)
        guard let focus = read(app, kAXFocusedWindowAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return false }
        let window = focus as! AXUIElement
        guard read(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let frame = frame(of: window), frame.insetBy(dx: -3, dy: -3).contains(target.frame),
              target.frame.insetBy(dx: -3, dy: -3).contains(frame),
              read(window, "AXFullScreen") as? Bool == true,
              writable(window, "AXFullScreen"), writable(window, kAXSizeAttribute) else { return false }

        attempted = target.number
        guard AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse) == .success
        else { return false }
        exiting = Exiting(pid: target.owner, window: window)
        return true
    }

    func snap(_ candidate: ScreenWindow, in area: ShelfWorkArea) {
        guard AXIsProcessTrusted(), NSEvent.pressedMouseButtons == 0,
              let current = ScreenWindow.onScreen()?.first(where: {
                  $0.owner == candidate.owner && $0.number == candidate.number && $0.level == 0
              }), abs(current.frame.width - candidate.frame.width) <= 2,
              abs(current.frame.height - candidate.frame.height) <= 2,
              abs(current.frame.minX - candidate.frame.minX) <= 48,
              abs(current.frame.minY - candidate.frame.minY) <= 48 else { return }
        let app = AXUIElementCreateApplication(candidate.owner)
        guard let windows = read(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
        // Match the exact window's bounds, not whichever app happens to be focused.
        let matches = windows.filter { window in
            guard let bounds = frame(of: window), isOrdinary(window) else { return false }
            return bounds.insetBy(dx: -2, dy: -2).contains(current.frame) &&
                current.frame.insetBy(dx: -2, dy: -2).contains(bounds)
        }
        guard matches.count == 1, let window = matches.first, let frame = frame(of: window) else { return }
        if apply(area.rightSnapFrame, to: window, replacing: frame) {
            // This was an explicit user layout choice, not a reversible reservation.
            adjustments.removeValue(forKey: window)
        }
    }

    func fitWindows(in area: ShelfWorkArea, pids: Set<pid_t>) {
        guard AXIsProcessTrusted() else { return }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)
        for pid in observers.keys where !pids.contains(pid) { unwatch(pid) }
        adjustments = adjustments.filter { pids.contains($0.value.pid) }
        for pid in pids where observers[pid] == nil { watch(pid) }

        // WindowServer metadata narrows AX work to apps with a visible normal
        // window actually crossing the shelf. No screen pixels are captured.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]] else { return }
        var candidates = [pid_t: [CGRect]]()
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  area.fittedFrame(for: frame) != nil else { continue }
            candidates[pid, default: []].append(frame)
        }
        for (pid, visible) in candidates {
            let app = AXUIElementCreateApplication(pid)
            guard let windows = read(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            // Keep records for windows in other Spaces, but release closed ones.
            for (window, change) in adjustments where change.pid == pid && !windows.contains(window) {
                if frame(of: window) == nil { adjustments.removeValue(forKey: window) }
            }
            for window in windows {
                guard window != exiting?.window, let frame = frame(of: window), let adjusted = area.fittedFrame(for: frame),
                      visible.contains(where: { bounds in
                          // Quartz and AX can round Retina boundaries differently.
                          bounds.insetBy(dx: -1, dy: -1).contains(frame) &&
                          frame.insetBy(dx: -1, dy: -1).contains(bounds)
                      }),
                      adjustments[window]?.skip(frame) != true, isOrdinary(window) else { continue }
                if apply(adjusted, to: window, replacing: frame) {
                    remember(window, pid: pid, original: frame, requested: adjusted)
                }
            }
        }
    }

    private func remember(_ window: AXUIElement, pid: pid_t, original: CGRect, requested: CGRect) {
        // AppKit sometimes shortens a maximized window by one point, and
        // some apps enforce a larger minimum size. Save the actual bounds
        // so that Hide can restore exactly what we changed.
        let actual = frame(of: window) ?? requested
        let applied = actual == original ? requested : actual
        let before = adjustments[window].flatMap { $0.applied == original ? $0.original : nil } ?? original
        adjustments[window] = Adjustment(original: before, applied: applied, pid: pid)
    }

    func restore(on display: CGRect?, resetExit: Bool = true) {
        if resetExit { exiting = nil; attempted = nil }
        for pid in observers.keys { unwatch(pid) }
        defer { adjustments.removeAll() }
        guard AXIsProcessTrusted() else { return }
        for (window, change) in adjustments {
            guard change.applied != change.original, display?.contains(change.original) != false,
                  frame(of: window) == change.applied, isOrdinary(window) else { continue }
            _ = apply(change.original, to: window, replacing: change.applied)
        }
    }

    private func watch(_ pid: pid_t) {
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, _ in
            NotificationCenter.default.post(name: windowChanged, object: nil)
        }, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        var registered = false
        for event in [kAXWindowCreatedNotification, kAXWindowMovedNotification,
                      kAXWindowResizedNotification, kAXWindowDeminiaturizedNotification,
                      kAXMovedNotification, kAXResizedNotification,
                      kAXFocusedWindowChangedNotification] {
            let result = AXObserverAddNotification(observer, app, event as CFString, nil)
            if result == .cannotComplete { break }
            if result == .success { registered = true }
        }
        guard registered else { return }
        observers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func unwatch(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func isOrdinary(_ window: AXUIElement) -> Bool {
        read(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole &&
        read(window, kAXMinimizedAttribute) as? Bool != true &&
        read(window, "AXFullScreen") as? Bool != true
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        var result = CGRect.zero
        guard let position = read(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = read(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &result.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &result.size) else { return nil }
        return result
    }

    private func writable(_ window: AXUIElement, _ name: String) -> Bool {
        var flag: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(window, name as CFString, &flag) == .success && flag.boolValue
    }

    private func apply(_ target: CGRect, to window: AXUIElement, replacing frame: CGRect) -> Bool {
        let move = target.origin != frame.origin
        let resize = target.size != frame.size
        guard !move || writable(window, kAXPositionAttribute),
              !resize || writable(window, kAXSizeAttribute) else { return false }
        func place(_ point: CGPoint) -> Bool {
            var point = point
            guard let position = AXValueCreate(.cgPoint, &point) else { return false }
            return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
        }
        if move && !place(target.origin) { return false }
        if resize {
            var size = target.size
            guard let value = AXValueCreate(.cgSize, &size),
                  AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success else {
                if move { _ = place(frame.origin) }
                return false
            }
            // AppKit sometimes clamps a move until the window has been resized.
            if move && self.frame(of: window)?.origin != target.origin { _ = place(target.origin) }
        }
        return true
    }
}
