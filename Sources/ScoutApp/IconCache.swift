import AppKit
import Foundation
import ScoutCore

@MainActor
final class IconCache {
    private static let defaultPointSize: CGFloat = 32
    private let cache = NSCache<NSString, NSImage>()

    init(countLimit: Int = 400) {
        cache.countLimit = countLimit
    }

    private static let systemSettingsAppPath = "/System/Applications/System Settings.app"

    func icon(for item: IndexedItem) -> NSImage {
        if item.kind == .systemSetting {
            if FileManager.default.fileExists(atPath: item.path) {
                return icon(forPath: item.path)
            }
            if FileManager.default.fileExists(atPath: Self.systemSettingsAppPath) {
                return icon(forPath: Self.systemSettingsAppPath)
            }
        }
        return icon(forPath: item.path)
    }

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let image = Self.scaledIcon(forPath: path, pointSize: Self.defaultPointSize)
        cache.setObject(image, forKey: key)
        return image
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func scaledIcon(forPath path: String, pointSize: CGFloat) -> NSImage {
        let rawIcon = NSWorkspace.shared.icon(forFile: path)
        let targetSize = NSSize(width: pointSize, height: pointSize)
        let pixelSize = Int(pointSize * 2)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = (rawIcon.copy() as? NSImage) ?? rawIcon
            fallback.size = targetSize
            return fallback
        }
        rep.size = targetSize

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            rawIcon.draw(
                in: NSRect(origin: .zero, size: targetSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            context.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: targetSize)
        image.addRepresentation(rep)
        return image
    }
}
