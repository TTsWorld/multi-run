// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit

public enum ProfileIcon {
    // 按资源目录文件本身缓存，客户端更新换了文件就重读。
    private static let assetIcons = NSCache<NSString, NSImage>()

    // 程序坞显示的是资源目录里的图标，有的客户端 .icns 还是旧图。
    public static func baseImage(for application: URL) -> NSImage {
        let info = ClientLocator.info(application)
        if let name = info?["CFBundleIconName"] as? String, let image = assetIcon(application, name: name) { return image }
        if let name = info?["CFBundleIconFile"] as? String,
           !name.contains("/"), !name.isEmpty {
            let file = name.hasSuffix(".icns") ? name : name + ".icns"
            if let image = NSImage(contentsOf: application.appendingPathComponent("Contents/Resources").appendingPathComponent(file)) {
                return image
            }
        }
        return NSWorkspace.shared.icon(forFile: application.path)
    }

    private static func assetIcon(_ application: URL, name: String) -> NSImage? {
        let assets = application.appendingPathComponent("Contents/Resources/Assets.car")
        var status = stat()
        guard stat(assets.path, &status) == 0 else { return nil }
        let key = "\(assets.path)|\(name)|\(status.st_ino)|\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)" as NSString
        if let image = assetIcons.object(forKey: key) { return image }
        // 系统按 bundle id 缓存资源目录，直接用 Bundle 打开官方 App，更新后读到的仍是旧图。
        // 借一个标识不重复的临时包来读，读完即删。
        let files = FileManager.default
        let identifier = "dev.multirun.icon." + UUID().uuidString
        let bundle = files.temporaryDirectory.appendingPathComponent(identifier + ".bundle")
        defer { try? files.removeItem(at: bundle) }
        let contents = bundle.appendingPathComponent("Contents")
        do {
            try files.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: contents.appendingPathComponent("Resources/Assets.car"), withDestinationURL: assets)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        } catch { return nil }
        guard let image = Bundle(url: bundle)?.image(forResource: name) else { return nil }
        assetIcons.setObject(image, forKey: key)
        return image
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
        [L("橙色", "Orange", in: language), L("蓝色", "Blue", in: language), L("绿色", "Green", in: language), L("紫色", "Purple", in: language),
         L("粉色", "Pink", in: language), L("青色", "Teal", in: language), L("黄色", "Yellow", in: language), L("石墨", "Graphite", in: language)]
    }

    public static func image(base: NSImage, color: Int, initial: String) -> NSImage {
        let icon = NSImage(size: NSSize(width: 512, height: 512))
        // IconServices 需要明确的逐尺寸位图，单张大图在 macOS 27 会导致崩溃。
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let image = bitmap(base: base, color: color, initial: initial, pixels: points * scale) else { continue }
                let rep = NSBitmapImageRep(cgImage: image)
                rep.size = NSSize(width: points, height: points)
                icon.addRepresentation(rep)
            }
        }
        return icon
    }

    // color 为 nil 时只有底图；没有底图时整张画成带首字的色块。
    public static func bitmap(base: NSImage?, color: Int?, initial: String, pixels: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                     bytesPerRow: pixels * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let context = NSGraphicsContext(cgContext: bitmap, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let side = CGFloat(pixels)
        base?.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        if let color {
            let badge = base == nil ? NSRect(x: side * 0.06, y: side * 0.06, width: side * 0.88, height: side * 0.88)
                : NSRect(x: side * 0.52, y: side * 0.02, width: side * 0.46, height: side * 0.46)
            colors[max(0, min(color, colors.count - 1))].setFill()
            NSBezierPath(ovalIn: badge).fill()
            let text = String(initial.prefix(1)) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: side * (base == nil ? 0.5 : 0.28)), .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attributes)
        }
        return bitmap.makeImage()
    }
}
