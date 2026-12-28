import XCTest
@testable import MultiRunCore

private final class MemoryUpdateURL: URLProtocol, @unchecked Sendable {
    static var code = 200, chunks: [Data] = [], length: Int?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var headers: [String: String] = [:]
        if let length = Self.length { headers["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.code, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class UpdateAdaptersTests: XCTestCase {
    func testLoaderBoundsResponseAndStreamingWithoutNetwork() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MemoryUpdateURL.self]
        let loader = SystemUpdateLoader(configuration: config), url = URL(string: "https://memory.invalid/update")!
        MemoryUpdateURL.code = 200; MemoryUpdateURL.length = 2; MemoryUpdateURL.chunks = [Data([1]), Data([2])]
        let data = try await loader.load(url, maximumBytes: 5); XCTAssertEqual(data, Data([1, 2]))
        for failure in ["status", "length", "stream"] {
            MemoryUpdateURL.code = failure == "status" ? 403 : 200
            MemoryUpdateURL.length = failure == "length" ? 6 : nil
            MemoryUpdateURL.chunks = failure == "stream" ? [Data([1, 2, 3]), Data([4, 5, 6])] : []
            do { _ = try await loader.load(url, maximumBytes: 5); XCTFail("应拒绝 \(failure)") } catch {}
        }
    }
    func testArchiveExtractionChecksNamesTypesAndFullCommandArguments() async throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))
        let archive = f.root.appendingPathComponent("verified.zip"), destination = try f.directory("extract")
        let runner = RecordingCommandRunner(recorder: recorder) { _, arguments in
            CommandResult(output: arguments.first == "-1" ? "MultiRun.app/\nMultiRun.app/Contents/Info.plist\n" : "-rw-r--r-- synthetic file\n")
        }
        try await SystemUpdateInstaller(runner: runner).extract(archive, to: destination)
        XCTAssertEqual(runner.calls.map(\.executable), ["/usr/bin/zipinfo", "/usr/bin/zipinfo", "/usr/bin/ditto"])
        XCTAssertEqual(runner.calls.map(\.arguments), [["-1", archive.path], ["-l", archive.path], ["-x", "-k", archive.path, destination.path]])
        for names in ["../escape\n", "/absolute\n", "MultiRun.app/../escape\n", "Other.app/Contents/Info.plist\n"] {
            let unsafe = RecordingCommandRunner(recorder: recorder) { _, _ in CommandResult(output: names) }
            do { try await SystemUpdateInstaller(runner: unsafe).extract(archive, to: destination); XCTFail("应拒绝路径") } catch {}
            XCTAssertFalse(unsafe.calls.contains { $0.executable == "/usr/bin/ditto" })
        }
        let link = RecordingCommandRunner(recorder: recorder) { _, arguments in CommandResult(output: arguments.first == "-1" ? "MultiRun.app/Contents/link\n" : "lrwxr-xr-x link\n") }
        do { try await SystemUpdateInstaller(runner: link).extract(archive, to: destination); XCTFail("应拒绝链接") } catch {}
        XCTAssertEqual(link.calls.count, 2)
    }
    func testCodeSignatureFailureAndDifferentTeamAreRejected() async throws {
        let f = try Fixture(), app = try f.app(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))
        let bad = RecordingCommandRunner(recorder: recorder) { _, _ in CommandResult(status: 1) }
        do { try await SystemUpdateInstaller(runner: bad).verifyCode(at: app, team: nil); XCTFail("签名失败不能通过") } catch {}
        XCTAssertEqual(bad.calls[0].arguments, ["--verify", "--deep", "--strict", app.path])
        let accepted = RecordingCommandRunner(recorder: recorder)
        do { try await SystemUpdateInstaller(runner: accepted).verifyCode(at: app, team: "FORMAL-TEAM"); XCTFail("不匹配的 Team 不能通过") } catch {}
    }
}
