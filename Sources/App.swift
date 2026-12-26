import AppKit
import Darwin

@main
enum MacEasySnapshot {
    static let identifier = "uk.snoaper.screenshot-shelf"
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("Screenshot Shelf", isDirectory: true)
    }

    static func main() {
        if CommandLine.arguments.contains("--restore-settings") {
            exit(CaptureSettings(folder: folder).restore() ? EXIT_SUCCESS : EXIT_FAILURE)
        }

        // Finder reopen and the login agent may race during a login.
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            app.activate()
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ShelfDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class ShelfDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private let library = CaptureLibrary(folder: MacEasySnapshot.folder)
    private let settings = CaptureSettings(folder: MacEasySnapshot.folder)
    private let reservation = WindowReservation()
    private let panel = ShelfPanel()
    private let shelf = ShelfView(frame: .zero)
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var termination: DispatchSourceSignal?
    private var permissionCheck: Timer?
    private var hasAccess = false
    private var lastError: String?
    private var clearing = false
    private lazy var visibility = ShelfVisibility(hidden: defaults.bool(forKey: "ShelfHidden"))
    private var coverage: ScreenCoverage?
    private var workArea: ShelfWorkArea?
    private var displayCheck: Timer?
    private var revealTimer: Timer?
    private var edgeTimer: Timer?
    private var edge = ShelfEdgeReveal()
    private var trackingMenu = false
    private var isHidden: Bool { visibility.hidden }
    private var mode: FullScreenMode {
        get { FullScreenMode(rawValue: defaults.string(forKey: "FullScreenMode") ?? "") ?? .cover }
        set { defaults.set(newValue.rawValue, forKey: "FullScreenMode") }
    }
    private var revealAtEdge: Bool {
        get { defaults.bool(forKey: "RevealAtRightEdge") }
        set { defaults.set(newValue, forKey: "RevealAtRightEdge") }
    }
    private var shouldFit: Bool {
        get { !defaults.bool(forKey: "WindowFittingDisabled") }
        set { defaults.set(!newValue, forKey: "WindowFittingDisabled") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termination = source
        panel.contentView = shelf
        statusItem.autosaveName = "Mac Easy Snapshot"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(menuBarClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            let icon = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Mac Easy Snapshot")?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
            icon?.isTemplate = true
            button.image = icon
            button.setAccessibilityLabel("Mac Easy Snapshot")
            installHold(on: button)
        }
        installHold(on: shelf)
        shelf.gallery.onInteractionEnded = { [weak self] in self?.presentShelf() }

        shelf.deleteAll.onPress = { [weak self] in self?.confirmDeletion() }
        shelf.hide.onPress = { [weak self] in self?.toggleVisibility() }
        shelf.capture.onPress = { [weak self] in self?.capture() }
        shelf.gallery.onRefresh = { [weak self] in self?.library.refresh() }
        shelf.gallery.onCopy = { [weak self] in self?.library.copy($0) }
        shelf.gallery.onTrash = { [weak self] in self?.trash([$0]) }
        library.onChange = { [weak self] shots, fresh in
            guard let self else { return }
            if !self.isHidden {
                self.shelf.show(shots, toTop: fresh)
                // onChange is independent of pasteboard write success. Edits,
                // removals, renames and cold launches must never open the shelf.
                if fresh { self.revealShelf() }
            }
            self.updateTooltip()
        }
        library.onCopied = { [weak self] shot, automatic in
            guard let self else { return }
            self.lastError = nil
            if !automatic { self.shelf.gallery.flash(shot) }
            self.updateTooltip()
        }
        library.onError = { [weak self] in self?.report($0) }
        hasAccess = reservation.isTrusted
        configureCapture()
        position()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification,
                      NSWorkspace.screensDidWakeNotification, NSWorkspace.didActivateApplicationNotification,
                      NSWorkspace.didHideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(workspaceChanged), name: event, object: nil)
        }
        // A borderless player or an ordinary Zoom/Fill action need not switch
        // apps or Spaces. Also catch the end of animated Space transitions.
        displayCheck = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            self?.inspectWindows()
        }
        displayCheck?.tolerance = 0.10
        // TCC can grant access while the app is running. No relaunch needed.
        permissionCheck = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.checkPermission()
        }
        permissionCheck?.tolerance = 1
    }

    private func checkPermission() {
        let trusted = reservation.isTrusted
        if trusted != hasAccess {
            hasAccess = trusted
            position()
        }
    }

    @objc private func configureCapture() {
        do {
            try library.start()
            try settings.apply()
            lastError = nil
        } catch { report(error.localizedDescription) }
        updateTooltip()
    }

    private func report(_ message: String) {
        lastError = message
        updateTooltip()
        NSLog("Mac Easy Snapshot: %@", message)
    }

    private func updateTooltip() {
        let count = library.shots.count
        let text = isHidden || !panel.isVisible
            ? "Click to show Mac Easy Snapshot"
            : "Mac Easy Snapshot • \(count) \(count == 1 ? "screenshot" : "screenshots")"
        statusItem.button?.toolTip = lastError ?? text + "\nPress and hold for full-screen settings."
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        position()
        if notification.name == NSWorkspace.didWakeNotification { library.refresh() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { position() }

    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        let frame = ShelfStyle.frame(on: screen)
        if panel.frame != frame {
            edge = ShelfEdgeReveal()
            shelf.gallery.clearHover()
            panel.setFrame(frame, display: true)
        }
        let area = ShelfWorkArea(display: screen.frame, visible: screen.visibleFrame, shelf: frame,
                                 mode: mode, fitOrdinary: shouldFit)
        workArea = area
        let manage = !isHidden && hasAccess && (shouldFit || mode == .beside)
        reservation.update(manage ? area : nil)
        inspectWindows(force: true)
    }

    private func inspectWindows(force: Bool = false) {
        guard let area = workArea else { return }
        if isHidden {
            if force {
                coverage = nil
                visibility.setCovered(false)
                updateEdgeWatch()
                presentShelf()
            }
            return
        }
        // Preserve the last known state if WindowServer is temporarily unavailable.
        let next: ScreenCoverage?
        if let windows = ScreenWindow.onScreen() { next = area.coverage(of: windows) }
        else { next = coverage }
        let changed = next != coverage
        coverage = next
        // Keep the reservation alive when the shelf steps behind another
        // window. Only an explicit Hide should restore managed windows.
        reservation.observe(next, changed: changed || force)
        if changed || force {
            visibility.setCovered(next != nil)
            if next == nil { revealTimer?.invalidate() }
            updateEdgeWatch()
            presentShelf()
        }
    }

    private func updateEdgeWatch() {
        guard visibility.watchesEdge(enabled: revealAtEdge, mode: mode) else {
            edgeTimer?.invalidate()
            edgeTimer = nil
            edge = ShelfEdgeReveal()
            return
        }
        guard edgeTimer == nil else { return }
        // A position check leaves the edge clickable by the foreground app.
        // No global event hook or transparent window is needed.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            let wasOpen = self.edge.isOpen
            self.edge.update(pointer: NSEvent.mouseLocation, shelf: self.panel.frame,
                             visible: self.panel.isVisible, buttonsDown: NSEvent.pressedMouseButtons != 0,
                             now: ProcessInfo.processInfo.systemUptime)
            if self.edge.isOpen != wasOpen { self.presentShelf() }
        }
        edgeTimer = timer
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
    }

    private func revealShelf() {
        guard !isHidden else { return }
        inspectWindows()
        let now = ProcessInfo.processInfo.systemUptime
        visibility.reveal(at: now)
        revealTimer?.invalidate()
        if let end = visibility.revealUntil {
            let timer = Timer(timeInterval: max(0, end - now), repeats: false) { [weak self] _ in
                self?.presentShelf()
            }
            revealTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        presentShelf(raise: true)
    }

    private func presentShelf(raise: Bool = false) {
        let menuOpen = trackingMenu || shelf.gallery.isShowingMenu
        let busy = edge.isOpen || shelf.gallery.isDragging || (panel.isVisible && menuOpen)
        let show = visibility.visible(at: ProcessInfo.processInfo.systemUptime, interacting: busy)
        if show {
            let level = max(NSWindow.Level.floating.rawValue, (coverage?.window.level ?? 0) + 1)
            if panel.level.rawValue != level { panel.level = NSWindow.Level(rawValue: level) }
            if !panel.isVisible || !panel.isOnActiveSpace || raise { panel.orderFrontRegardless() }
        } else {
            shelf.gallery.clearHover()
            if panel.isVisible { panel.orderOut(nil) }
        }
        updateTooltip()
    }

    @objc private func toggleVisibility() {
        visibility.setHidden(!isHidden)
        defaults.set(isHidden, forKey: "ShelfHidden")
        revealTimer?.invalidate()
        if isHidden {
            shelf.show([], toTop: true)
            shelf.gallery.cache.clear()
        } else {
            shelf.show(library.shots, toTop: true)
        }
        position()
        if !isHidden { revealShelf() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isHidden { toggleVisibility() } else { revealShelf() }
        return true
    }

    private func installHold(on view: NSView) {
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.5
        hold.allowableMovement = 3
        hold.buttonMask = 1
        view.addGestureRecognizer(hold)
    }

    @objc private func held(_ gesture: NSPressGestureRecognizer) {
        guard gesture.state == .began, let source = gesture.view else { return }
        shelf.gallery.clearHover()
        trackingMenu = true
        defer { trackingMenu = false; presentShelf() }
        let menu = fullScreenMenu()
        let point: NSPoint
        if source === shelf {
            point = NSPoint(x: -menu.size.width - 6, y: gesture.location(in: shelf).y + 22)
        } else {
            point = NSPoint(x: 0, y: source.isFlipped ? source.bounds.maxY + 4 : -4)
        }
        menu.popUp(positioning: nil, at: point, in: source)
    }

    private func fullScreenMenu() -> NSMenu {
        let menu = NSMenu(title: "Full Screen")
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Full Screen"))
        for option in FullScreenMode.allCases {
            let choice = menu.addItem(withTitle: option.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = option.rawValue
            choice.state = option == mode ? .on : .off
            choice.toolTip = option.detail
            if #available(macOS 14.4, *) { choice.subtitle = option.detail }
        }
        menu.addItem(.separator())
        let edgeItem = menu.addItem(withTitle: "Reveal at Right Edge", action: #selector(toggleEdgeReveal), keyEquivalent: "")
        edgeItem.target = self
        edgeItem.isEnabled = mode == .cover
        edgeItem.state = edgeItem.isEnabled && revealAtEdge ? .on : .off
        let detail = edgeItem.isEnabled ? "Pause at the right edge to show the shelf."
                                        : "Available with “Let Apps Cover the Shelf”."
        edgeItem.toolTip = detail
        if #available(macOS 14.4, *) { edgeItem.subtitle = detail }
        if !hasAccess {
            menu.addItem(.separator())
            let access = menu.addItem(withTitle: "Allow Window Resizing…", action: #selector(toggleFitting), keyEquivalent: "")
            access.target = self
        }
        return menu
    }

    @objc private func toggleEdgeReveal() {
        guard mode == .cover else { return }
        revealAtEdge.toggle()
        updateEdgeWatch()
        presentShelf()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let chosen = FullScreenMode(rawValue: raw) else { return }
        mode = chosen
        if chosen == .beside && !reservation.isTrusted { requestWindowAccess() }
        position()
    }

    @objc private func menuBarClicked() {
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type != .rightMouseUp && NSApp.currentEvent?.modifierFlags.contains(.control) != true {
            if isHidden { toggleVisibility(); return }
            if !panel.isVisible { revealShelf(); return }
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector?, enabled: Bool = true, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            item.isEnabled = enabled
            item.state = checked ? .on : .off
        }
        add(isHidden ? "Show Mac Easy Snapshot" : "Hide Mac Easy Snapshot", isHidden ? "eye" : "eye.slash", #selector(toggleVisibility))
        menu.addItem(.separator())
        if let lastError { add(lastError, "exclamationmark.triangle", nil, enabled: false) }
        if !settings.active || lastError != nil {
            add("Restore Screenshot Capture", "arrow.clockwise", #selector(configureCapture))
            menu.addItem(.separator())
        }
        add("Take Screenshot…", "camera.viewfinder", #selector(capture))
        add("Copy Latest Image", "doc.on.doc", #selector(copyLatest), enabled: !library.shots.isEmpty)
        add("Open Screenshots Folder", "folder", #selector(openFolder))
        add("Delete All…", "trash", #selector(confirmDeletion), enabled: !library.shots.isEmpty && !clearing)
        menu.addItem(.separator())
        add("Full Screen", "arrow.up.left.and.arrow.down.right", nil)
        menu.items.last?.submenu = fullScreenMenu()
        add(hasAccess ? "Keep Smaller Windows Clear" : "Allow Window Resizing…", "rectangle.righthalf.inset.filled",
            #selector(toggleFitting), checked: hasAccess && shouldFit)
        menu.addItem(.separator())
        add("Quit Mac Easy Snapshot", "power", #selector(quit))
        trackingMenu = true
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
        trackingMenu = false
        presentShelf()
    }

    @objc private func capture() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.screenshot.launcher") else {
            report("Press ⇧⌘5 to open the Screenshot toolbar.")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func copyLatest() {
        if let shot = library.shots.first { library.copy(shot) }
    }
    @objc private func openFolder() { NSWorkspace.shared.open(library.folder) }

    @objc private func toggleFitting() {
        if reservation.isTrusted {
            shouldFit.toggle()
        } else {
            shouldFit = true
            requestWindowAccess()
        }
        position()
    }

    private func requestWindowAccess() {
        reservation.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func confirmDeletion() {
        let items = library.shots
        guard !clearing, !items.isEmpty else { return }
        shelf.gallery.dismissPreview()
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? "Move this screenshot to the Trash?" : "Move all \(items.count) screenshots to the Trash?"
        alert.informativeText = "Copies you dragged out of the shelf will stay where you put them."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Move to Trash").keyEquivalent = ""
        alert.window.level = .modalPanel
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        let confirmed = alert.runModal() == .alertSecondButtonReturn
        if NSApp.isActive, let previous, previous.processIdentifier != getpid() { previous.activate() }
        if confirmed { trash(items) }
    }

    private func trash(_ shots: [Capture]) {
        guard !clearing else { return }
        clearing = true
        shelf.deleteAll.isEnabled = false
        library.trash(shots) { [weak self] count in
            guard let self else { return }
            self.clearing = false
            self.shelf.deleteAll.isEnabled = !self.library.shots.isEmpty
            if count > 0 {
                let alert = NSAlert()
                alert.messageText = "Some screenshots couldn’t be moved."
                alert.informativeText = "The files may have changed or moved. You can check the screenshots folder in Finder."
                alert.runModal()
            }
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        displayCheck?.invalidate()
        revealTimer?.invalidate()
        edgeTimer?.invalidate()
        permissionCheck?.invalidate()
        reservation.stop()
        library.stop()
        settings.restore()
    }
}
