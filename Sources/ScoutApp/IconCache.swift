import AppKit
import Foundation
import ScoutCore

@MainActor
final class IconCache {
    private static let defaultPointSize: CGFloat = 32
    private static let calculatorCacheKey: NSString = "__scout_builtin_calculator__"
    private static let systemSettingsAppPath = "/System/Applications/System Settings.app"
    private let cache = NSCache<NSString, NSImage>()

    init(countLimit: Int = 400) {
        cache.countLimit = countLimit
    }

    func icon(for item: IndexedItem) -> NSImage {
        switch item.kind {
        case .calculator:
            return calculatorIcon()
        case .systemSetting:
            if FileManager.default.fileExists(atPath: item.path) {
                return icon(forPath: item.path)
            }
            return icon(forPath: Self.systemSettingsAppPath)
        case .application, .folder, .file:
            return icon(forPath: item.path)
        }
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

    private func calculatorIcon() -> NSImage {
        if let cached = cache.object(forKey: Self.calculatorCacheKey) {
            return cached
        }
        let image = Self.renderCalculatorBadge(pointSize: Self.defaultPointSize)
        cache.setObject(image, forKey: Self.calculatorCacheKey)
        return image
    }

    private static func renderCalculatorBadge(pointSize: CGFloat) -> NSImage {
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
            let fallback = NSImage(systemSymbolName: "equal.square.fill", accessibilityDescription: "Calculator")
                ?? NSImage(size: targetSize)
            fallback.size = targetSize
            return fallback
        }
        rep.size = targetSize

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high

            let badgeRect = NSRect(x: 2, y: 2, width: pointSize - 4, height: pointSize - 4)
            let path = NSBezierPath(roundedRect: badgeRect, xRadius: 7, yRadius: 7)
            let gradient = NSGradient(
                starting: NSColor(srgbRed: 1.0, green: 0.635, blue: 0.14, alpha: 1.0),
                ending: NSColor(srgbRed: 0.96, green: 0.45, blue: 0.0, alpha: 1.0)
            )
            gradient?.draw(in: path, angle: -90)

            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: "equal", accessibilityDescription: "Calculator")?
                .withSymbolConfiguration(config)
            {
                let symbolSize = symbol.size
                let drawRect = NSRect(
                    x: badgeRect.midX - symbolSize.width / 2,
                    y: badgeRect.midY - symbolSize.height / 2,
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            context.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: targetSize)
        image.addRepresentation(rep)
        return image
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
