import AppKit
import Darwin

/// A queue-confined index. A change to one file doesn't decode the rest of the library.
private final class DirectoryIndex {
    struct Result {
        let shots: [Capture]
        let retry: Bool
    }

    private var valid = Set<Capture>()

    func read(_ folder: URL) throws -> Result {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [],
                                                             options: [.skipsHiddenFiles])
        let now = Date()
        var retry = false
        var next = Set<Capture>()
        for url in urls {
            guard let item = Capture(at: url) else { continue }
            if valid.contains(item) || item.ready {
                next.insert(item)
            } else if now.timeIntervalSince(item.id.created) < 8 {
                // File creation, final image data, and metadata can arrive separately.
                retry = true
            }
        }
        valid = next
        return Result(shots: next.sorted(by: Capture.newestFirst), retry: retry)
    }
}

/// Public methods and callbacks run on the main queue. File work is serial, off main.
final class CaptureLibrary {
    let folder: URL
    private(set) var shots = [Capture]()
    var onChange: (([Capture], Bool) -> Void)?
    var onCopied: ((Capture, Bool) -> Void)?
    var onError: ((String) -> Void)?

    private let board: NSPasteboard
    private let worker = DispatchQueue(label: "shelf.files", qos: .userInitiated)
    private let index = DirectoryIndex()
    private var watcher: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var reconnect: DispatchWorkItem?
    private var started = Date()
    private var running = false
    private var changeSerial = 0
    private var copySerial = 0
    private var lastBatch: (time: Date, items: [Capture], clipboardCount: Int)?
    private var lastCopy: (date: Date, count: Int)?
    private var seen = Set<Capture.ID>()

    init(folder: URL, pasteboard: NSPasteboard = .general) {
        self.folder = folder
        self.board = pasteboard
    }

    func start() throws {
        guard !running else { return }
        started = Date()
        try observe()
        running = true
        schedule(after: 0)
    }

    private func observe() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(folder.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                     eventMask: [.write, .rename, .delete, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.running, let event = self.watcher?.data else { return }
            if !event.isDisjoint(with: [.rename, .delete, .revoke]) {
                self.reconnectWatcher()
            } else {
                self.schedule(after: 0.075)
            }
        }
        source.setCancelHandler { close(descriptor) }
        watcher = source
        source.resume()
    }

    private func reconnectWatcher() {
        watcher?.cancel()
        watcher = nil
        reconnect?.cancel()
        do {
            try observe()
            schedule(after: 0.05)
        } catch {
            onError?("Couldn’t open the screenshot folder. Retrying…")
            let work = DispatchWorkItem { [weak self] in self?.reconnectWatcher() }
            reconnect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    func stop() {
        running = false
        changeSerial += 1
        copySerial += 1
        pending?.cancel()
        reconnect?.cancel()
        watcher?.cancel()
        watcher = nil
    }

    func refresh() { schedule(after: 0) }

    private func schedule(after delay: TimeInterval, retry: Int = 0, boardCount: Int? = nil) {
        guard running else { return }
        pending?.cancel()
        changeSerial += 1
        let token = changeSerial
        let count = boardCount ?? board.changeCount
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let result = Result { try self.index.read(self.folder) }
            DispatchQueue.main.async {
                guard self.running, self.changeSerial == token else { return }
                switch result {
                case .success(let listing):
                    self.publish(listing.shots, clipboardCount: count)
                    if listing.retry, retry < 5 {
                        let pause = [0.09, 0.2, 0.45, 1.0, 2.5][retry]
                        self.schedule(after: pause, retry: retry + 1, boardCount: count)
                    }
                case .failure:
                    self.reconnectWatcher()
                }
            }
        }
        pending = item
        worker.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func publish(_ next: [Capture], clipboardCount: Int) {
        guard next != shots else { return }
        let fresh = next.filter { $0.id.created >= started && !seen.contains($0.id) }
        seen.formUnion(next.map(\.id))
        shots = next
        onChange?(shots, !fresh.isEmpty)
        guard !fresh.isEmpty else { return }

        // Two monitors may finish in different filesystem events. Keep the
        // main display on the clipboard even if the portrait image finishes last.
        var candidates = fresh
        var expected = clipboardCount
        let now = Date()
        if let prior = lastBatch, now.timeIntervalSince(prior.time) < 0.7,
           let first = fresh.first, let priorFirst = prior.items.first,
           abs(first.id.created.timeIntervalSince(priorFirst.id.created)) < 0.7,
           first.globalRect != priorFirst.globalRect,
           let frame = first.globalRect, let priorFrame = priorFirst.globalRect,
           NSScreen.screens.contains(where: { $0.displayBounds == frame }),
           NSScreen.screens.contains(where: { $0.displayBounds == priorFrame }) {
            candidates += prior.items
            candidates.sort(by: Capture.newestFirst)
            if let lastCopy, lastCopy.date >= prior.time, board.changeCount == lastCopy.count {
                expected = lastCopy.count
            } else {
                expected = prior.clipboardCount
            }
        }
        lastBatch = (now, fresh, clipboardCount)
        guard let choice = Capture.clipboardChoice(in: candidates, mainDisplay: CGDisplayBounds(CGMainDisplayID()))
        else { return }
        copy(choice, automatic: true, expected: expected)
    }

    func copy(_ shot: Capture) {
        lastBatch = nil
        copy(shot, automatic: false, expected: board.changeCount)
    }

    private func copy(_ shot: Capture, automatic: Bool, expected: Int) {
        copySerial += 1
        let ticket = copySerial
        worker.async { [weak self] in
            let data = shot.clipboardPNG()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, self.copySerial == ticket, self.board.changeCount == expected else { return }
                guard let data, !data.isEmpty else {
                    self.onError?("Couldn’t read this screenshot.")
                    return
                }
                self.board.clearContents()
                guard self.board.setData(data, forType: .png) else {
                    self.onError?("Couldn’t copy this screenshot.")
                    return
                }
                self.lastCopy = (Date(), self.board.changeCount)
                self.onCopied?(shot, automatic)
            }
        }
    }

    /// The caller passes the exact visible list captured *before* confirmation.
    /// Never traverse or delete the containing folder, and never unlink a file.
    func trash(_ selection: [Capture], completion: @escaping (Int) -> Void) {
        let allowed = Set(shots)
        let root = folder.standardizedFileURL
        worker.async { [weak self] in
            var failures = 0
            for shot in selection {
                guard allowed.contains(shot), shot.url.deletingLastPathComponent().standardizedFileURL == root,
                      Capture(at: shot.url) == shot, shot.isScreenshot else {
                    failures += 1
                    continue
                }
                do { try FileManager.default.trashItem(at: shot.url, resultingItemURL: nil) }
                catch { failures += 1 }
            }
            let rejected = failures
            DispatchQueue.main.async { [weak self] in
                self?.refresh()
                completion(rejected)
            }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
    var displayBounds: CGRect { CGDisplayBounds(displayID) }
}
