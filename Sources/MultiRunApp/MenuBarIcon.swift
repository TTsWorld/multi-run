import AppKit
import MultiRunCore

@MainActor
enum MenuBarIcon {
    struct Display: Equatable {
        let text: String
        let color: Int?
        let iconColor: Int?
    }
    static func display(settings: AppSettings, frontmost: Profile?, running: Int) -> Display {
        if settings.showCurrentAccount, let profile = frontmost {
            let title = "\(ClientSpec(profile.client).title) · \(profile.name)"
            let text = title.count > 22 ? String(title.prefix(21)) + "…" : title
            return Display(text: " " + text, color: profile.color, iconColor: settings.colorfulIcon ? profile.color : nil)
        }
        return Display(text: settings.showRunningCount && running > 0 ? " \(running)" : "", color: nil, iconColor: nil)
    }

    // 两个错开的圆角方块，后面一个在交叠处断开。坐标以左上角为原点。
    static func image(tint: NSColor?) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let radius: CGFloat = 2
            let back = NSBezierPath()
            back.move(to: NSPoint(x: 11.25, y: 4.5))
            back.appendArc(from: NSPoint(x: 11.25, y: 2.25), to: NSPoint(x: 2.25, y: 2.25), radius: radius)
            back.appendArc(from: NSPoint(x: 2.25, y: 2.25), to: NSPoint(x: 2.25, y: 11.25), radius: radius)
            back.appendArc(from: NSPoint(x: 2.25, y: 11.25), to: NSPoint(x: 4.5, y: 11.25), radius: radius)
            back.line(to: NSPoint(x: 4.5, y: 11.25))
            let front = NSBezierPath(roundedRect: NSRect(x: 6.75, y: 6.75, width: 9, height: 9), xRadius: radius, yRadius: radius)
            (tint ?? .black).setStroke()
            for path in [back, front] {
                path.lineWidth = 1.5; path.lineCapStyle = .round; path.lineJoinStyle = .round
                path.stroke()
            }
            return true
        }
        image.isTemplate = tint == nil
        image.accessibilityDescription = "Multi-run"
        return image
    }
}
