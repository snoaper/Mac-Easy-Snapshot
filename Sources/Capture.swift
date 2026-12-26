import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// APFS identity lets us distinguish a rename, a file edit and a new capture
/// with a previously used name. No database or image cache on disk is needed.
struct Capture: Hashable {
    struct ID: Hashable {
        let volume: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        var created: Date {
            Date(timeIntervalSince1970: Double(birthSeconds) + Double(birthNanoseconds) * 1e-9)
        }
    }

    let url: URL
    let id: ID
    let size: off_t
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int

    static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "bmp", "jp2", "webp"]
    static let marker = "com.apple.metadata:kMDItemIsScreenCapture"

    init?(at url: URL) {
        guard Self.extensions.contains(url.pathExtension.lowercased()), !url.lastPathComponent.hasPrefix(".") else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.url = url
        self.id = ID(volume: info.st_dev, inode: info.st_ino, birthSeconds: info.st_birthtimespec.tv_sec,
                     birthNanoseconds: info.st_birthtimespec.tv_nsec)
        self.size = info.st_size
        self.modifiedSeconds = info.st_mtimespec.tv_sec
        self.modifiedNanoseconds = info.st_mtimespec.tv_nsec
    }

    private func attribute(_ name: String) -> Any? {
        let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard length > 0, length <= 2048 else { return nil }
        var data = Data(count: length)
        let actual = data.withUnsafeMutableBytes {
            getxattr(url.path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
        }
        guard actual == length else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }

    var isScreenshot: Bool { attribute(Self.marker) as? Bool == true }

    var globalRect: CGRect? {
        guard let rect = attribute("com.apple.metadata:kMDItemScreenCaptureGlobalRect") as? [Double],
              rect.count == 4 else { return nil }
        return CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }

    var ready: Bool {
        guard size > 0, isScreenshot, let source = source(),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return false }
        if url.pathExtension.lowercased() == "png" {
            // Opening a partially written PNG can report a complete header.
            guard size >= 12, let file = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? file.close() }
            do {
                try file.seek(toOffset: UInt64(size - 12))
                return try file.read(upToCount: 12) == Data([0,0,0,0,73,69,78,68,174,66,96,130])
            } catch { return false }
        }
        return true
    }

    private func source() -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Downsample with ImageIO while preserving the original color profile.
    /// Only the surrounding controls use the grayscale palette.
    func thumbnail(maxPixels: Int) -> (CGImage, CGSize)? {
        guard let source = source(), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return (thumb, CGSize(width: width, height: height))
    }

    /// Common chat clients expect an image on paste, not a path or a file URL.
    /// Keep a native PNG byte-for-byte, and convert other formats at full size.
    func clipboardPNG() -> Data? {
        guard Capture(at: url) == self, let source = source() else { return nil }
        if CGImageSourceGetType(source) == UTType.png.identifier as CFString {
            return try? Data(contentsOf: url)
        }
        let output = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func newestFirst(_ a: Self, _ b: Self) -> Bool {
        if a.id.created == b.id.created { return a.url.lastPathComponent > b.url.lastPathComponent }
        return a.id.created > b.id.created
    }

    // Shift-Command-3 produces one file per display. Prefer the main display
    // when several full-screen captures arrive together.
    static func clipboardChoice(in batch: [Self], mainDisplay: CGRect) -> Self? {
        guard let newest = batch.first else { return nil }
        if batch.count > 1 {
            let recent = batch.prefix { newest.id.created.timeIntervalSince($0.id.created) < 0.7 }
            return recent.first(where: { $0.globalRect == mainDisplay }) ?? newest
        }
        return newest
    }
}
