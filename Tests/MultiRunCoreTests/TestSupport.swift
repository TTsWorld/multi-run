import AppKit
import ImageIO
import XCTest
@testable import MultiRunCore

final class FixtureCleanupObserver: NSObject, XCTestObservation {
    static let shared = FixtureCleanupObserver()
    private let lock = NSLock()
    private var roots: [URL] = []
    private var names: [String: String] = [:]
    private var currentTest = ""
    private var observing = false
    func record(_ root: URL) {
        // Fixture 可在后台创建，XCTest 的观察者只能在主线程登记。
        if Thread.isMainThread { observe() } else { DispatchQueue.main.sync { self.observe() } }
        lock.lock(); defer { lock.unlock() }
        roots.append(root); names[root.path] = currentTest
    }
    private func observe() {
        guard !observing else { return }
        observing = true
        XCTestObservationCenter.shared.addTestObserver(self)
    }
    func snapshot() -> (roots: [URL], names: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        return (roots, names)
    }
    func testCaseWillStart(_ testCase: XCTestCase) {
        lock.lock(); defer { lock.unlock() }
        currentTest = testCase.name
    }
    func testSuiteDidFinish(_ testSuite: XCTestSuite) {
        guard testSuite.name == "MultiRunCoreTests.xctest" else { return }
        let (roots, names) = snapshot()
        let remaining = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try? JSONEncoder().encode(roots.map(\.path)).write(to: project.appendingPathComponent(".build/test-fixtures.json"))
        try? JSONEncoder().encode(names).write(to: project.appendingPathComponent(".build/test-fixture-names.json"))
        if !remaining.isEmpty { FileHandle.standardError.write(Data(("遗留测试目录：" + remaining.map(\.path).joined(separator: "、") + "\n").utf8)) }
        XCTAssertTrue(remaining.isEmpty, "测试结束后仍有临时目录：\(remaining.map(\.path))")
    }
}

final class Fixture {
    let root: URL
    let paths: MultiRunPaths
    var store: ProfileStore { ProfileStore(paths: paths, directoryIsInUse: { _ in false }) }
    let fm = FileManager.default

    init() throws {
        root = URL(fileURLWithPath: "/private/tmp/mr\(UUID().uuidString.prefix(6))")
        paths = MultiRunPaths(override: root)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        FixtureCleanupObserver.shared.record(root)
    }
    deinit {
        func writable(_ url: URL) {
            guard let info = FileSafety.info(url) else { return }
            if info.st_mode & S_IFMT == S_IFDIR {
                _ = chmod(url.path, 0o700)
                for child in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] { writable(child) }
            } else if info.st_mode & S_IFMT == S_IFREG { _ = chmod(url.path, 0o600) }
        }
        writable(root)
        try? fm.removeItem(at: root)
        XCTAssertFalse(fm.fileExists(atPath: root.path), "测试临时目录未清理：\(root.path)")
    }
    func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func app(_ name: String = "Official", version: String = "1.0", bundle: String = ClientSpec(.claude).bundleIdentifier) throws -> URL {
        let app = try directory(name + ".app/Contents/MacOS").deletingLastPathComponent().deletingLastPathComponent()
        // 内置图标让测试直接读文件，避免 NSWorkspace 为临时 App 登记 LaunchServices。
        let resources = try directory(name + ".app/Contents/Resources")
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let icon = try XCTUnwrap(CGImageDestinationCreateWithURL(resources.appendingPathComponent("Fixture.icns") as CFURL, "com.apple.icns" as CFString, 1, nil))
        CGImageDestinationAddImage(icon, try XCTUnwrap(bitmap.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(icon))
        let info: [String: Any] = ["CFBundleIdentifier": bundle, "CFBundleExecutable": "fake", "CFBundleShortVersionString": version, "CFBundleVersion": "1", "CFBundleIconFile": "Fixture.icns"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let executable = app.appendingPathComponent("Contents/MacOS/fake")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return app
    }
    func trash(_ url: URL) throws -> URL {
        let destination = root.appendingPathComponent("discarded-\(UUID().uuidString)")
        try fm.moveItem(at: url, to: destination)
        return destination
    }
}

func tree(_ root: URL) throws -> [String: String] {
    let fm = FileManager.default
    var result: [String: String] = [:]
    func visit(_ url: URL, key: String) throws {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let type = attrs[.type] as? FileAttributeType
        if type == .typeSymbolicLink { result[key] = "link:" + (try fm.destinationOfSymbolicLink(atPath: url.path)) }
        else if type == .typeDirectory {
            result[key] = "directory"
            for item in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try visit(item, key: key + "/" + item.lastPathComponent)
            }
        } else { result[key] = try Data(contentsOf: url).base64EncodedString() }
    }
    try visit(root, key: "")
    return result
}

final class RuntimeActions {
    var clones = 0
    var icons = 0
    var failClone = false
    var failIcon = false
    var failInstall = false
    var failRename = false
    func store(root: URL) -> RuntimeStore {
        RuntimeStore(root: root, clone: { [self] source, destination in
            clones += 1
            if failClone { throw MultiRunError("测试克隆失败") }
            try FileManager.default.copyItem(at: source, to: destination)
        }, setIcon: { [self] _, app in
            icons += 1
            if failIcon { throw MultiRunError("测试设置图标失败") }
            try Data("icon".utf8).write(to: app.appendingPathComponent("Icon\r"))
        }, move: { [self] source, destination in
            if failInstall && source.lastPathComponent.hasPrefix(".new-") { throw MultiRunError("测试替换失败") }
            if failRename && !source.lastPathComponent.hasPrefix(".") && !destination.lastPathComponent.hasPrefix(".") {
                throw MultiRunError("测试改名失败")
            }
            try FileManager.default.moveItem(at: source, to: destination)
        })
    }
}

struct RecordedEffect: Decodable, Equatable {
    let name: String
    let arguments: [String]
}
func recordedEffects(_ root: URL) throws -> [RecordedEffect] {
    let file = root.appendingPathComponent("system-calls.jsonl")
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try Data(contentsOf: file).split(separator: 10).map { try JSONDecoder().decode(RecordedEffect.self, from: Data($0)) }
}
func writeExecutable(_ url: URL, _ body: String) throws {
    try Data(("#!/bin/sh\nset -eu\n" + body + "\n").utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}
@discardableResult func runTestScript(_ file: URL, arguments: [String] = []) throws -> (Int32, String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [file.path] + arguments
    process.standardOutput = pipe; process.standardError = pipe; process.standardInput = FileHandle.nullDevice
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}

final class RecordingCommandRunner: CommandRunning, @unchecked Sendable {
    struct Call: Equatable, Sendable {
        let executable: String
        let arguments: [String]
    }
    private let recorder: SystemCallRecorder
    private let lock = NSLock()
    private var recorded: [Call] = []
    private let response: @Sendable (String, [String]) throws -> CommandResult
    init(recorder: SystemCallRecorder, response: @escaping @Sendable (String, [String]) throws -> CommandResult = { _, _ in CommandResult() }) {
        self.recorder = recorder; self.response = response
    }
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return recorded }
    private func append(_ call: Call) { lock.lock(); defer { lock.unlock() }; recorded.append(call) }
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        append(Call(executable: executable, arguments: arguments))
        recorder.record(executable, arguments)
        return try response(executable, arguments)
    }
}
