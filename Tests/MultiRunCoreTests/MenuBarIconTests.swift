import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class MenuBarIconTests: XCTestCase {
    func testMenuBarOptionsApplyToCurrentAccountCountAndColor() {
        var settings = AppSettings()
        let p = Profile(client: .claude, origin: .managed, name: "工作", color: 3)
        var display = MenuBarIcon.display(settings: settings, frontmost: p, running: 2)
        XCTAssertEqual(display.text, " Claude · 工作")
        XCTAssertEqual(display.color, 3); XCTAssertEqual(display.iconColor, 3)
        settings.colorfulIcon = false
        display = MenuBarIcon.display(settings: settings, frontmost: p, running: 2)
        XCTAssertNil(display.iconColor); XCTAssertEqual(display.color, 3)
        settings.showCurrentAccount = false
        XCTAssertEqual(MenuBarIcon.display(settings: settings, frontmost: p, running: 2).text, " 2")
        settings.showRunningCount = false
        XCTAssertEqual(MenuBarIcon.display(settings: settings, frontmost: p, running: 2).text, "")
        XCTAssertEqual(MenuBarIcon.display(settings: AppSettings(), frontmost: nil, running: 0).text, "")
    }
}

extension MenuBarIconTests {
    func testGlyphIsTwoOffsetSquaresWithTheBackOneInterrupted() throws {
        func alpha(_ image: NSImage) throws -> (CGFloat, CGFloat) -> CGFloat {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 72, bitsPerSample: 8, samplesPerPixel: 4,
                                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            // 坐标和设计一致：左上角为原点。
            return { x, y in bitmap.colorAt(x: Int(x * 4), y: Int(y * 4))?.alphaComponent ?? 0 }
        }
        let image = MenuBarIcon.image(tint: nil)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18)); XCTAssertTrue(image.isTemplate)
        let drawn = try alpha(image)
        for (x, y) in [(6.75, 2.25), (2.25, 6.75), (11.25, 3.5), (3.5, 11.25), (11.25, 6.75), (15.75, 11.25), (11.25, 15.75), (6.75, 11.25)] as [(CGFloat, CGFloat)] {
            XCTAssertGreaterThan(drawn(x, y), 0.9, "\(x), \(y)")
        }
        // 后面方块的右边和下边只画到 4.5，两个方块内部是空的。
        for (x, y) in [(11.25, 5.75), (5.75, 11.25), (6.75, 6.0), (11.25, 11.25), (1.0, 1.0)] as [(CGFloat, CGFloat)] {
            XCTAssertLessThan(drawn(x, y), 0.1, "\(x), \(y)")
        }
        XCTAssertFalse(MenuBarIcon.image(tint: ProfileIcon.colors[1]).isTemplate)
    }

    func testAccountIconsAreDrawnOncePerVersionColorAndInitialAtTheNeededSize() throws {
        let f = try AppModelFixture(), p = try f.profile(), icons = f.model.icons
        let application = try XCTUnwrap(f.locator.find(.claude)).url
        let image = f.model.icon(p, points: 36)
        XCTAssertTrue(f.model.icon(p, points: 36) === image)
        f.model.refresh()
        XCTAssertTrue(f.model.icon(f.model.profiles.first { $0.id == p.id }!, points: 36) === image)
        XCTAssertEqual(image.size, NSSize(width: 36, height: 36))
        XCTAssertEqual(image.representations.map(\.pixelsWide).sorted(), [36, 72])
        let version = f.controller.officialVersion(.claude)
        XCTAssertFalse(version.isEmpty)
        XCTAssertFalse(icons.image(application: application, version: version + "新", color: p.color, initial: p.initial, points: 36) === image)
        XCTAssertFalse(icons.image(application: application, version: version, color: p.color + 1, initial: p.initial, points: 36) === image)
        XCTAssertFalse(icons.image(application: application, version: version, color: p.color, initial: "别", points: 36) === image)
        // 默认账号就是官方图标。
        XCTAssertTrue(f.model.icon(.system(.claude), points: 18) === f.model.clientIcon(.claude, points: 18))
    }
}
