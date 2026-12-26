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
    private var isHidden: Bool {
        get { defaults.bool(forKey: "ShelfHidden") }
        set { defaults.set(newValue, forKey: "ShelfHidden") }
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
        }

        shelf.deleteAll.onPress = { [weak self] in self?.confirmDeletion() }
        shelf.hide.onPress = { [weak self] in self?.toggleVisibility() }
        shelf.capture.onPress = { [weak self] in self?.capture() }
        shelf.gallery.onRefresh = { [weak self] in self?.library.refresh() }
        shelf.gallery.onCopy = { [weak self] in self?.library.copy($0) }
        shelf.gallery.onTrash = { [weak self] in self?.trash([$0]) }
        library.onChange = { [weak self] shots, fresh in
            guard let self else { return }
            if !self.isHidden { self.shelf.show(shots, toTop: fresh) }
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
                      NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self, selector: #selector(workspaceChanged), name: event, object: nil)
        }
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
        let text = isHidden ? "Click to show Mac Easy Snapshot" : "Mac Easy Snapshot • \(count) \(count == 1 ? "screenshot" : "screenshots")"
        statusItem.button?.toolTip = lastError ?? text
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        position()
        if notification.name == NSWorkspace.didWakeNotification { library.refresh() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { position() }

    private func position() {
        guard let screen = NSScreen.screens.first else { return }
        let frame = ShelfStyle.frame(on: screen)
        shelf.gallery.dismissPreview()
        panel.setFrame(frame, display: true)
        if isHidden {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
        reservation.update(shelfFrame: !isHidden && shouldFit ? frame : nil, on: screen)
        updateTooltip()
    }

    @objc private func toggleVisibility() {
        isHidden.toggle()
        if isHidden {
            shelf.show([], toTop: true)
            shelf.gallery.cache.clear()
        } else {
            shelf.show(library.shots, toTop: true)
        }
        position()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isHidden { toggleVisibility() }
        return true
    }

    @objc private func menuBarClicked() {
        guard let button = statusItem.button else { return }
        if isHidden && NSApp.currentEvent?.type != .rightMouseUp && NSApp.currentEvent?.modifierFlags.contains(.control) != true {
            toggleVisibility()
            return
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
        add(hasAccess ? "Keep Windows Clear" : "Allow Window Resizing…", "rectangle.righthalf.inset.filled",
            #selector(toggleFitting), checked: hasAccess && shouldFit)
        menu.addItem(.separator())
        add("Quit Mac Easy Snapshot", "power", #selector(quit))
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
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
            reservation.requestAccess()
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        position()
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
        permissionCheck?.invalidate()
        reservation.stop()
        library.stop()
        settings.restore()
    }
}
