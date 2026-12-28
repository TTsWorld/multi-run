import AppKit

public enum ProfileIcon {
    private static let assetCache = NSCache<NSString, NSImage>()

    public static func baseImage(for application: URL) -> NSImage {
        let info = ClientLocator.info(application) ?? [:]
        let resources = application.appendingPathComponent("Contents/Resources")
        if let name = info["CFBundleIconName"] as? String, validResource(name),
           let image = assetImage(in: resources, name: name) { return image }
        if let file = info["CFBundleIconFile"] as? String, validResource(file) {
            let name = file.lowercased().hasSuffix(".icns") ? file : file + ".icns"
            if let image = NSImage(contentsOf: resources.appendingPathComponent(name)), image.isValid { return image }
        }
        return NSWorkspace.shared.icon(forFile: application.path)
    }

    private static func validResource(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }

    private static func assetImage(in resources: URL, name: String) -> NSImage? {
        let catalog = resources.appendingPathComponent("Assets.car")
        guard let info = FileSafety.info(catalog) else { return nil }
        let key = "\(catalog.path):\(name):\(info.st_dev):\(info.st_ino):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_size)" as NSString
        if let cached = assetCache.object(forKey: key) { return cached }

        // 独立 bundle ID 避免系统继续使用客户端更新前的资源缓存。
        let fm = FileManager.default
        let id = UUID().uuidString
        let bundleURL = fm.temporaryDirectory.appendingPathComponent(id + ".bundle")
        defer { try? fm.removeItem(at: bundleURL) }
        do {
            let contents = bundleURL.appendingPathComponent("Contents")
            let destination = contents.appendingPathComponent("Resources")
            try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.copyItem(at: catalog, to: destination.appendingPathComponent("Assets.car"))
            let plist = ["CFBundleIdentifier": "dev.multirun.icon." + id, "CFBundlePackageType": "BNDL", "CFBundleVersion": "1"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            guard let image = Bundle(url: bundleURL)?.image(forResource: name),
                  let bitmap = bitmap(base: image, color: nil, initial: "", pixels: 1024) else { return nil }
            let detached = NSImage(cgImage: bitmap, size: NSSize(width: 512, height: 512))
            assetCache.setObject(detached, forKey: key)
            return detached
        } catch { return nil }
    }

    public static let colors: [NSColor] = [
        NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1),
        NSColor(srgbRed: 0.29, green: 0.55, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.27, green: 0.69, blue: 0.44, alpha: 1),
        NSColor(srgbRed: 0.62, green: 0.45, blue: 0.91, alpha: 1),
        NSColor(srgbRed: 0.91, green: 0.41, blue: 0.62, alpha: 1),
        NSColor(srgbRed: 0.18, green: 0.66, blue: 0.71, alpha: 1),
        NSColor(srgbRed: 0.88, green: 0.67, blue: 0.18, alpha: 1),
        NSColor(srgbRed: 0.52, green: 0.52, blue: 0.55, alpha: 1)
    ]

    public static var colorNames: [String] { colorNames(in: .current) }
    public static func colorNames(in language: AppLanguage) -> [String] {
        [L("橙色", "Orange", in: language), L("蓝色", "Blue", in: language),
         L("绿色", "Green", in: language), L("紫色", "Purple", in: language),
         L("粉色", "Pink", in: language), L("青色", "Teal", in: language),
         L("黄色", "Yellow", in: language), L("石墨", "Graphite", in: language)]
    }

    public static func image(base: NSImage, color: Int, initial: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 512, height: 512))
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let cgImage = bitmap(base: base, color: color, initial: initial, pixels: points * scale) else { continue }
                let rep = NSBitmapImageRep(cgImage: cgImage)
                rep.size = NSSize(width: points, height: points)
                image.addRepresentation(rep)
            }
        }
        return image
    }

    public static func bitmap(base: NSImage?, color: Int?, initial: String, pixels: Int) -> CGImage? {
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let edge = CGFloat(pixels)
        let rect = CGRect(x: 0, y: 0, width: edge, height: edge)
        context.clear(rect)
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        base?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        if let color {
            let badge = base == nil
                ? CGRect(x: edge * 0.06, y: edge * 0.06, width: edge * 0.88, height: edge * 0.88)
                : CGRect(x: edge * 0.52, y: edge * 0.02, width: edge * 0.46, height: edge * 0.46)
            context.setFillColor(colors[min(max(color, 0), colors.count - 1)].cgColor)
            context.fillEllipse(in: badge)
            let text = NSAttributedString(string: String(initial.prefix(1)), attributes: [
                .font: NSFont.boldSystemFont(ofSize: edge * (base == nil ? 0.50 : 0.28)),
                .foregroundColor: NSColor.white
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2))
        }
        return context.makeImage()
    }
}
