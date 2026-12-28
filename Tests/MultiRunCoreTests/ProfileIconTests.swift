import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore

@MainActor
final class ProfileIconTests: XCTestCase {
    func testBadgeContainsWhiteFirstCharacter() throws {
        let base = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            NSColor.black.setFill(); rect.fill(); return true
        }
        let image = ProfileIcon.image(base: base, color: 0, initial: "AB")
        let onlyFirst = ProfileIcon.image(base: base, color: 0, initial: "A")
        let rep = try XCTUnwrap(image.representations.last as? NSBitmapImageRep)
        let expected = try XCTUnwrap(onlyFirst.representations.last as? NSBitmapImageRep)
        XCTAssertEqual(Data(bytes: try XCTUnwrap(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh),
                       Data(bytes: try XCTUnwrap(expected.bitmapData), count: expected.bytesPerRow * expected.pixelsHigh))
        var white = 0
        for y in (rep.pixelsHigh / 2)..<rep.pixelsHigh {
            for x in (rep.pixelsWide / 2)..<rep.pixelsWide {
                var pixel = [Int](repeating: 0, count: 4)
                rep.getPixel(&pixel, atX: x, y: y)
                if pixel[0] > 250 && pixel[1] > 250 && pixel[2] > 250 { white += 1 }
            }
        }
        XCTAssertGreaterThan(white, 100)
    }

    func testAllPointSizesAndScalesHaveCorrectPixelDimensionsAndBadgeColor() throws {
        let base = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { rect in
            NSColor.black.setFill(); rect.fill(); return true
        }
        for color in ProfileIcon.colors.indices {
            let icon = ProfileIcon.image(base: base, color: color, initial: "")
            let reps = icon.representations.compactMap { $0 as? NSBitmapImageRep }
            XCTAssertEqual(reps.count, 10)
            let sizes = [16, 32, 128, 256, 512].flatMap { points in [(points, 1), (points, 2)] }
            for (rep, pair) in zip(reps, sizes) {
                let (points, scale) = pair
                XCTAssertEqual(rep.size.width, CGFloat(points))
                XCTAssertEqual(rep.pixelsWide, points * scale)
                XCTAssertEqual(rep.pixelsHigh, points * scale)
                XCTAssertEqual(rep.bitsPerSample, 8)
                XCTAssertEqual(rep.samplesPerPixel, 4)
                XCTAssertEqual(rep.colorSpace, .sRGB)
                var components = [Int](repeating: 0, count: 4)
                rep.getPixel(&components, atX: Int(Double(rep.pixelsWide) * 0.85), y: Int(Double(rep.pixelsHigh) * 0.83))
                let expected = try XCTUnwrap(ProfileIcon.colors[color].usingColorSpace(.sRGB))
                XCTAssertEqual(Double(components[0]) / 255, expected.redComponent, accuracy: 0.01)
                XCTAssertEqual(Double(components[1]) / 255, expected.greenComponent, accuracy: 0.01)
                XCTAssertEqual(Double(components[2]) / 255, expected.blueComponent, accuracy: 0.01)
            }
        }
    }

    func testRuntimeBaseImageComesFromOfficialICNS() throws {
        let f = try Fixture(), profile = try f.store.create(client: .claude, name: "图标"), app = try f.app()
        let resources = app.appendingPathComponent("Contents/Resources")
        try f.fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(resources.appendingPathComponent("Official.icns") as CFURL, "com.apple.icns" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var info = try XCTUnwrap(ClientLocator.info(app))
        info["CFBundleIconFile"] = "Official"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        var captured: NSImage?
        let runtime = RuntimeStore(root: f.paths.runtimes, clone: { try f.fm.copyItem(at: $0, to: $1) }, setIcon: { captured = $0; try Data().write(to: $1.appendingPathComponent("Icon\r")) })
        _ = runtime.application(for: profile, official: app, isRunning: { _ in false })
        let rep = try XCTUnwrap(captured?.representations.last as? NSBitmapImageRep)
        var pixel = [Int](repeating: 0, count: 4)
        rep.getPixel(&pixel, atX: rep.pixelsWide / 4, y: rep.pixelsHigh / 4)
        XCTAssertLessThan(pixel[0], 5)
        XCTAssertGreaterThan(pixel[1], 245)
        XCTAssertLessThan(pixel[2], 5)
    }
}

extension ProfileIconTests {
    func testBaseImagePrefersTheAssetCatalogAndFollowsClientUpdates() throws {
        let f = try Fixture(), app = try f.app()
        func assets(_ name: String, red: CGFloat, green: CGFloat) throws -> URL {
            let set = try f.directory("\(name).xcassets/AppIcon.appiconset")
            let context = try XCTUnwrap(CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 4096,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: red, green: green, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
            try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
                .write(to: set.appendingPathComponent("icon.png"))
            try Data(#"{"images":[{"idiom":"mac","size":"512x512","scale":"2x","filename":"icon.png"}],"info":{"version":1,"author":"xcode"}}"#.utf8)
                .write(to: set.appendingPathComponent("Contents.json"))
            let output = try f.directory("\(name)-compiled")
            let result = try runFileTool("/usr/bin/xcrun", ["actool", set.deletingLastPathComponent().path, "--compile", output.path, "--app-icon", "AppIcon",
                                                            "--platform", "macosx", "--minimum-deployment-target", "14.0",
                                                            "--output-partial-info-plist", output.appendingPathComponent("Info.plist").path],
                                         environment: ["DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"])
            XCTAssertEqual(result.0, 0, result.1)
            return output.appendingPathComponent("Assets.car")
        }
        // 三张底图的主色不同，只比主色，不受色彩空间换算影响。
        func center() throws -> String {
            let image = try XCTUnwrap(ProfileIcon.bitmap(base: ProfileIcon.baseImage(for: app), color: nil, initial: "", pixels: 64))
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 32, y: 32)?.usingColorSpace(.sRGB))
            return [("red", color.redComponent), ("green", color.greenComponent), ("blue", color.blueComponent)].max { $0.1 < $1.1 }!.0
        }
        XCTAssertEqual(try center(), "blue")
        var info = try XCTUnwrap(ClientLocator.info(app))
        info["CFBundleIconName"] = "AppIcon"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        // 声明了名字但没有资源目录时仍用 .icns。
        XCTAssertEqual(try center(), "blue")
        let installed = app.appendingPathComponent("Contents/Resources/Assets.car")
        try f.fm.copyItem(at: try assets("old", red: 1, green: 0), to: installed)
        XCTAssertEqual(try center(), "red")
        // 客户端更新：同一路径、同一个 bundle id，资源目录换了。
        try f.fm.removeItem(at: installed)
        try f.fm.copyItem(at: try assets("new", red: 0, green: 1), to: installed)
        XCTAssertEqual(try center(), "green")
    }
}
