import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

@main
struct Checks {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        runWindowReservationChecks()
        runFullScreenChecks()
        runShortcutSnapChecks()
        precondition(ShelfStyle.width(points: 3440, millimeters: 801.61) == 64)
        precondition(ShelfStyle.width(points: 1512, millimeters: 0) == 64)
        print("PASS  Display sizing and window layout")

        let token = UUID().uuidString
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).appendingPathComponent(".build", isDirectory: true).appendingPathComponent("ShelfTests-\(token)", isDirectory: true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try testSettings(token: token, folder: folder)

        let data = image(type: .png)
        let old = folder.appendingPathComponent("Old.png")
        let unmarked = folder.appendingPathComponent("Not a screenshot.png")
        let link = folder.appendingPathComponent("Link.png")
        let recording = folder.appendingPathComponent("Recording.mov")
        try data.write(to: old)
        mark(old)
        try data.write(to: unmarked)
        try fm.createSymbolicLink(at: link, withDestinationURL: old)
        try data.write(to: recording)
        mark(recording)
        precondition(Capture(at: link) == nil)
        precondition(Capture(at: unmarked)?.isScreenshot == false)
        precondition(Capture(at: recording) == nil)
        let a = Capture(at: old)!
        precondition(a.ready)
        precondition(a.clipboardPNG() == data)
        let thumb = a.thumbnail(maxPixels: 80)!
        precondition(thumb.0.colorSpace?.model == .rgb && thumb.1 == CGSize(width: 100, height: 50))
        let pixel = NSBitmapImageRep(cgImage: thumb.0).colorAt(x: 20, y: 20)!.usingColorSpace(.sRGB)!
        precondition(pixel.redComponent > 0.7 && pixel.greenComponent < 0.35 && pixel.blueComponent < 0.5)
        print("PASS  Image recognition, color previews, full-resolution PNG, recording and symlink exclusion")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Before", forType: .string)
        let library = CaptureLibrary(folder: folder, pasteboard: board)
        var copied = [(String, Bool)]()
        library.onCopied = { copied.append(($0.url.lastPathComponent, $1)) }
        library.onError = { fatalError($0) }
        try library.start()
        defer { library.stop() }
        waitFor("initial load") { library.shots == [a] }
        precondition(board.string(forType: .string) == "Before" && copied.isEmpty)
        let shot = folder.appendingPathComponent("Shot.png")
        try data.prefix(50).write(to: shot)
        mark(shot)
        pump(0.13)
        precondition(board.string(forType: .string) == "Before" && library.shots == [a])
        // The second write is to an existing inode, not a second directory entry.
        let writer = try FileHandle(forWritingTo: shot)
        try writer.seekToEnd()
        try writer.write(contentsOf: data.dropFirst(50))
        try writer.close()
        waitFor("completed write") { copied.count == 1 }
        precondition(copied[0].0 == "Shot.png" && copied[0].1)
        precondition(board.data(forType: .png) == data && board.data(forType: .fileURL) == nil)
        precondition(board.canReadObject(forClasses: [NSImage.self], options: nil))
        precondition(library.shots.count == 2 && library.shots[0].url == shot)
        print("PASS  Cold launch preserves clipboard, partial write retried and copied once")

        let renamed = folder.appendingPathComponent("Renamed.png")
        try fm.moveItem(at: shot, to: renamed)
        waitFor("rename") { library.shots.first?.url == renamed }
        precondition(copied.count == 1)
        let later = folder.appendingPathComponent("Next.jpg")
        let jpeg = image(type: .jpeg)
        try jpeg.write(to: later)
        pump(0.12)
        mark(later)
        waitFor("late metadata") { copied.count == 2 }
        precondition(copied[1].0 == "Next.jpg")
        let converted = board.data(forType: .png)!
        precondition(NSBitmapImageRep(data: converted)?.pixelsWide == 100)
        precondition(CGImageSourceGetType(CGImageSourceCreateWithData(converted as CFData, nil)!) == "public.png" as CFString)
        library.copy(a)
        waitFor("manual copy") { copied.count == 3 }
        precondition(!copied[2].1 && board.data(forType: .png) == data)
        print("PASS  No duplicate on rename, late tags, JPEG conversion, click to copy")

        let changed = folder.appendingPathComponent("Changed.png")
        try data.prefix(100).write(to: changed)
        mark(changed)
        pump(0.12)
        board.clearContents()
        board.setString("More recent copy", forType: .string)
        let append = try FileHandle(forWritingTo: changed)
        try append.seekToEnd()
        try append.write(contentsOf: data.dropFirst(100))
        try append.close()
        waitFor("delayed file") { library.shots.count == 4 }
        pump(0.15)
        precondition(board.string(forType: .string) == "More recent copy")
        print("PASS  A slow capture cannot overwrite a later manual copy")

        let stale = Capture(at: renamed)!
        try fm.removeItem(at: renamed)
        try data.write(to: renamed)
        var failureCount: Int?
        library.trash([stale, Capture(at: unmarked)!]) { failureCount = $0 }
        waitFor("rejected deletes") { failureCount != nil }
        precondition(failureCount == 2 && fm.fileExists(atPath: renamed.path) && fm.fileExists(atPath: unmarked.path))
        waitFor("rescan") { library.shots.count == 3 }
        print("PASS  A replaced file and unrelated images survive stale deletion requests")

        let rotated = folder.deletingLastPathComponent().appendingPathComponent("ShelfMoved-\(token)", isDirectory: true)
        try fm.moveItem(at: folder, to: rotated)
        defer { try? fm.removeItem(at: rotated) }
        waitFor("folder recovery") { fm.fileExists(atPath: folder.path) && library.shots.isEmpty }
        let recovered = folder.appendingPathComponent("Recovered.png")
        try data.write(to: recovered)
        mark(recovered)
        waitFor("reattached watcher") { library.shots.first?.url == recovered && board.data(forType: .png) == data }
        library.stop()
        print("PASS  Recovers if the watched folder is moved")

        let panel = ShelfPanel()
        panel.setFrame(NSRect(x: 0, y: 0, width: 64, height: 1410), display: false)
        let v = ShelfView(frame: NSRect(origin: .zero, size: panel.frame.size))
        panel.contentView = v
        defer { panel.contentView = nil }
        v.layoutSubtreeIfNeeded()
        v.show(Array(repeating: Capture(at: recovered)!, count: 5000), toTop: true)
        v.layoutSubtreeIfNeeded()
        precondition((1...28).contains(v.gallery.subviews.count))
        guard let scroll = v.gallery.enclosingScrollView else { fatalError("Missing scroll view") }
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -5, wheel2: 0, wheel3: 0)!
        scroll.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        pump(0.1)
        precondition(scroll.contentView.bounds.minY > 0)

        let cell = v.gallery.subviews.compactMap { $0 as? ShotCell }.first!
        let dragItem = NSDraggingItem(pasteboardWriter: cell.capture.url as NSURL)
        let drop = NSPasteboard.withUniqueName()
        defer { drop.releaseGlobally() }
        drop.clearContents()
        precondition(drop.writeObjects([dragItem.item as! NSPasteboardWriting]))
        let dropped = drop.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL
        precondition(dropped == recovered && (try? Data(contentsOf: dropped!)) == data)
        print("PASS  Scroll wheel, native drag file URL and receiver decoding")

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 230000))
        pump(0.1)
        precondition(v.gallery.subviews.allSatisfy { $0.frame.minY > 229800 })
        v.show([Capture(at: recovered)!], toTop: true)
        precondition(v.gallery.subviews.count == 1 && scroll.contentView.bounds.minY == 0)
        v.show([], toTop: false)
        precondition(v.gallery.subviews.isEmpty && v.capture.isHidden == false && !v.deleteAll.isEnabled)
        print("PASS  5,000 rows, scroll virtualization, newest-first return and empty state")
    }

    static func testSettings(token: String, folder: URL) throws {
        let domain = "uk.snoaper.screenshot-shelf.tests.\(token)"
        let key = domain + ".state"
        let defaults = UserDefaults(suiteName: key)!
        let dest = UserDefaults(suiteName: domain)!
        defer {
            dest.removePersistentDomain(forName: domain)
            defaults.removePersistentDomain(forName: key)
        }
        let settings = CaptureSettings(folder: folder, domain: domain, defaults: defaults)
        try settings.apply()
        try settings.apply()
        precondition(settings.active && settings.restore())
        precondition((dest.persistentDomain(forName: domain) ?? [:]).isEmpty)
        dest.set("clipboard", forKey: "target")
        dest.set("/tmp/old", forKey: "location")
        dest.set("untouched", forKey: "other")
        dest.synchronize()
        try settings.apply()
        dest.set("/tmp/user-change", forKey: "location")
        dest.synchronize()
        let afterCrash = CaptureSettings(folder: folder, domain: domain, defaults: defaults)
        precondition(afterCrash.restore())
        precondition(dest.string(forKey: "location") == "/tmp/user-change")
        precondition(dest.string(forKey: "target") == "clipboard" && dest.object(forKey: "show-thumbnail") == nil)
        precondition(dest.string(forKey: "other") == "untouched")
        print("PASS  Settings restored after relaunch without overwriting user changes")
    }

    static func image(type: UTType) -> Data {
        let context = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.9, green: 0.12, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func mark(_ url: URL) {
        let data = try! PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let result = data.withUnsafeBytes { setxattr(url.path, Capture.marker, $0.baseAddress, data.count, 0, 0) }
        precondition(result == 0)
    }

    static func pump(_ duration: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    static func waitFor(_ reason: String, _ test: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !test() {
            if Date() > deadline { fatalError("Timed out: \(reason)") }
            pump(0.02)
        }
    }
}
