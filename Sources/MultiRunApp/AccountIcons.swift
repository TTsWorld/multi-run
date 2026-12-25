import AppKit
import MultiRunCore

// 界面里的账号图标只画用得到的尺寸，不用给 App 副本准备的整套位图。
@MainActor
final class AccountIcons {
    private struct Key: Hashable {
        let application: String?
        let version: String
        let color: Int?
        let initial: String
        let points: Int
    }
    private var images: [Key: NSImage] = [:]

    func image(application: URL?, version: String, color: Int?, initial: String, points: Int) -> NSImage {
        let key = Key(application: application?.path, version: version, color: color, initial: color == nil ? "" : initial, points: points)
        if let image = images[key] { return image }
        let base = application.map { ProfileIcon.baseImage(for: $0) }
        let image = NSImage(size: NSSize(width: points, height: points))
        for scale in [1, 2] {
            guard let bitmap = ProfileIcon.bitmap(base: base, color: color, initial: initial, pixels: points * scale) else { continue }
            let representation = NSBitmapImageRep(cgImage: bitmap)
            representation.size = image.size
            image.addRepresentation(representation)
        }
        images[key] = image
        return image
    }
}

extension AppModel {
    // 默认账号用官方图标；其他账号和它的 App 副本长得一样，和程序坞里看到的能对上。
    func icon(_ profile: Profile, points: Int) -> NSImage {
        let application = locator.find(profile.client)
        return icons.image(application: application?.url, version: controller.officialVersion(profile.client),
                           color: profile.origin == .system && application != nil ? nil : profile.color,
                           initial: profile.initial, points: points)
    }
    func clientIcon(_ client: ClientKind, points: Int) -> NSImage? {
        locator.find(client).map {
            icons.image(application: $0.url, version: controller.officialVersion(client), color: nil, initial: "", points: points)
        }
    }
}
