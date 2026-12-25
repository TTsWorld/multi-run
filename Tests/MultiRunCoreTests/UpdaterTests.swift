import ServiceManagement
import CryptoKit
import Darwin
import XCTest
@testable import MultiRunCore

@MainActor private final class FailingUpdateRelauncher: UpdateRelaunching {
    let beforeFailure: () -> Void
    init(_ beforeFailure: @escaping () -> Void) { self.beforeFailure = beforeFailure }
    func schedule(_ update: PreparedUpdate, support: URL, parentPID: Int32, showWindow: Bool) throws {
        beforeFailure(); throw MultiRunError("合成的重启脚本启动失败")
    }
}

@discardableResult func runFileTool(_ executable: String, _ arguments: [String], environment: [String: String]? = nil, workingDirectory: URL? = nil) throws -> (Int32, String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments; process.environment = environment; process.currentDirectoryURL = workingDirectory
    process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = pipe
    try process.run(); let output = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}
final class UpdateTestPayload: @unchecked Sendable {
    var archive = Data(), signature = Data(), feed = Data()
    var failFeed = false, failSwap = false, failCode = false
    var expectedTeam: String?
}
@MainActor final class UpdateTestClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: Double) { date.addTimeInterval(seconds) }
}
@MainActor final class UpdateTestRig {
    let fixture: Fixture, current: URL, source: URL, recorder: SystemCallRecorder, payload = UpdateTestPayload(), key = Curve25519.Signing.PrivateKey()
    let clock = UpdateTestClock()
    var updater: Updater!
    var packages: UpdatePackageInstaller!
    var relauncher: RecordingUpdateRelauncher!
    var support: URL { fixture.root.appendingPathComponent("support") }
    var release = UpdateRelease(version: "2.0.0", archive: URL(string: "https://github.com/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip")!, signature: URL(string: "https://github.com/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip.sig")!, notes: "更新说明")
    init(version: String = "1.0.0", candidateVersion: String = "2.0.0", bundle: String = "dev.multirun.app", minimum: String = "14.0", writable: Bool = true, team: String? = nil) throws {
        fixture = try Fixture()
        current = try fixture.app("Installed/MultiRun", version: version, bundle: "dev.multirun.app")
        source = try fixture.app("Release/MultiRun", version: candidateVersion, bundle: bundle)
        var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: source.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        info["LSMinimumSystemVersion"] = minimum
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: source.appendingPathComponent("Contents/Info.plist"))
        try Data("旧版本的内容".utf8).write(to: current.appendingPathComponent("sentinel"))
        try Data("新版本的内容".utf8).write(to: source.appendingPathComponent("sentinel"))
        let zip = fixture.root.appendingPathComponent("release.zip")
        let zipped = try runFileTool("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--keepParent", source.path, zip.path])
        guard zipped.0 == 0 else { throw MultiRunError(zipped.1) }
        payload.archive = try Data(contentsOf: zip)
        payload.signature = Data(try key.signature(for: payload.archive).base64EncodedString().utf8)
        recorder = SystemCallRecorder(file: fixture.root.appendingPathComponent("system-calls.jsonl"))
        release = UpdateRelease(version: release.version, archive: release.archive, signature: release.signature, notes: release.notes, declaredSize: payload.archive.count)
        payload.feed = try Self.feed(release, size: payload.archive.count)
        let payload = payload
        let loader = RecordingUpdateLoader(recorder: recorder) { url, _ in
            if url == UpdateConfiguration.latestFeed { if payload.failFeed { throw MultiRunError("合成的下载失败") }; return payload.feed }
            return url.pathExtension == "sig" ? payload.signature : payload.archive
        }
        let installer = RecordingUpdateInstaller(recorder: recorder, unpack: { archive, directory in
            XCTAssertEqual(try Data(contentsOf: archive), payload.archive)
            let extracted = try runFileTool("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
            guard extracted.0 == 0 else { throw MultiRunError(extracted.1) }
        }, verify: { _, team in
            payload.expectedTeam = team
            if payload.failCode { throw MultiRunError("合成的代码签名错误") }
        }, swap: { app, staged in
            if payload.failSwap { throw MultiRunError("合成的替换失败，原 App 保留") }
            guard renameatx_np(AT_FDCWD, app.path, AT_FDCWD, staged.path, UInt32(RENAME_SWAP)) == 0 else { throw MultiRunError("测试文件交换失败") }
        })
        packages = UpdatePackageInstaller(configuration: UpdateConfiguration(publicKey: key.publicKey.rawRepresentation.base64EncodedString(), target: current), loader: loader, installer: installer, team: team, systemVersion: "14.5")
        relauncher = RecordingUpdateRelauncher(recorder: recorder)
        let clock = clock
        updater = Updater(version: version, target: current, support: support, packages: packages, relauncher: relauncher, now: { clock.date }, writable: { _ in writable })
    }
    static func feed(_ release: UpdateRelease, size: Int, archive: String? = nil, signature: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["tag_name": "v" + release.version, "body": release.notes,
            "assets": [["name": "MultiRun-\(release.version).zip", "size": size, "browser_download_url": archive ?? release.archive.absoluteString],
                       ["name": "MultiRun-\(release.version).zip.sig", "size": 88, "browser_download_url": signature ?? release.signature.absoluteString]]])
    }
    func version(at url: URL) throws -> String {
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        return info["CFBundleShortVersionString"] as! String
    }
}

@MainActor
final class UpdaterTests: XCTestCase {
    func testTeamIsAcceptedOnlyWhenCertificateRequirementSucceeds() async throws {
        let f = try Fixture(), app = try f.app(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))
        let runner = RecordingCommandRunner(recorder: recorder) { _, _ in CommandResult(output: "TeamIdentifier=TEAM") }
        let good = SystemUpdateInstaller(runner: runner) { url, requirement in
            recorder.record("test.requirement", [url.path, requirement])
        }
        try await good.verifyCode(at: app, team: "TEAM")
        XCTAssertEqual(try recordedEffects(f.root).last?.arguments, [app.path, "identifier \"dev.multirun.app\" and anchor apple generic and certificate leaf[subject.OU] = \"TEAM\""])
        let bad = SystemUpdateInstaller(runner: runner) { _, _ in throw MultiRunError("证书链不成立，自报 Team 无效") }
        do { try await bad.verifyCode(at: app, team: "TEAM"); XCTFail("不能仅凭自报 Team 通过") } catch {}
        XCTAssertThrowsError(try CodeSignature.validate(app, requirement: CodeSignature.requirement(team: "TEAM", identifier: "dev.multirun.app")))
    }
    func testFailedSwapClearsPendingLockAndDoesNotRetry() async throws {
        let r = try UpdateTestRig()
        _ = await r.updater.install(r.release); r.payload.failSwap = true
        XCTAssertThrowsError(try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false)))
        XCTAssertNil(r.updater.pendingVersion)
        let count = try recordedEffects(r.fixture.root).filter { $0.name == "update.replace" }.count
        r.clock.advance(60); await r.updater.tick(); await r.updater.tick()
        XCTAssertEqual(try recordedEffects(r.fixture.root).filter { $0.name == "update.replace" }.count, count)
        let lock = try FileLock(url: r.support.appendingPathComponent("update.lock")); withExtendedLifetime(lock) {}
        try r.fixture.fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: r.current.path)
        defer { try? r.fixture.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: r.current.path) }
        XCTAssertFalse(Updater.replaceable(r.current))
    }
    func testFailedRollbackStopsRetryingButKeepsBackup() async throws {
        let r = try UpdateTestRig()
        let payload = r.payload, clock = r.clock
        let relauncher = FailingUpdateRelauncher { payload.failSwap = true }
        r.updater = Updater(version: "1.0.0", target: r.current, support: r.support, packages: r.packages, relauncher: relauncher, now: { clock.date })
        _ = await r.updater.install(r.release)
        XCTAssertThrowsError(try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false)))
        XCTAssertNil(r.updater.pendingVersion)
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        XCTAssertEqual(try r.version(at: update.backup), "1.0.0")
        let count = try recordedEffects(r.fixture.root).filter { $0.name == "update.replace" }.count
        r.clock.advance(60); await r.updater.tick(); await r.updater.tick()
        XCTAssertEqual(try recordedEffects(r.fixture.root).filter { $0.name == "update.replace" }.count, count)
        let lock = try FileLock(url: r.support.appendingPathComponent("update.lock")); withExtendedLifetime(lock) {}
    }
    func testRedirectWhitelist() {
        let original = URL(string: "https://github.com/TTsWorld/multi-run/releases/download/v1/MultiRun.zip")!
        for host in ["github.com", "api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"] {
            XCTAssertTrue(UpdateRedirectPolicy.allowed(from: original, to: URL(string: "https://\(host)/asset?sig=value")!))
        }
        for url in ["http://github.com/asset", "https://evil.test/asset", "https://github.com.evil.test/asset", "https://u:p@github.com/asset", "https://github.com:8443/asset", "file:///tmp/asset"] {
            XCTAssertFalse(UpdateRedirectPolicy.allowed(from: original, to: URL(string: url)!))
        }
        let local = URL(string: "http://127.0.0.1:8123/feed")!
        XCTAssertTrue(UpdateRedirectPolicy.allowed(from: local, to: URL(string: "http://127.0.0.1:8123/asset")!))
        XCTAssertFalse(UpdateRedirectPolicy.allowed(from: local, to: URL(string: "http://127.0.0.1:8124/asset")!))
    }

    func testModesDefaultAskAndVersionOrdering() throws {
        XCTAssertEqual(try JSONDecoder().decode(UpdatePreferences.self, from: Data("{}".utf8)).mode, .ask)
        XCTAssertTrue(UpdateVersion.isNewer("2.0", than: "1.9.9")); XCTAssertTrue(UpdateVersion.isNewer("2.0", than: "2.0-rc1"))
        XCTAssertFalse(UpdateVersion.isNewer("2.0-rc1", than: "2.0")); XCTAssertFalse(UpdateVersion.isNewer("2.0.0", than: "2.0"))
        XCTAssertFalse(UpdateVersion.valid("../../1.0")); XCTAssertFalse(UpdateVersion.valid("1.0 \n")); XCTAssertFalse(UpdateVersion.valid("1.0\n"))
    }
    func testTrustRejectsForeignRepositoryCredentialsPortsTraversalAndWrongNames() throws {
        let r = try UpdateTestRig(), config = r.packages.configuration
        XCTAssertTrue(config.trustsAsset(r.release.archive, name: "MultiRun-2.0.0.zip", version: "2.0.0"))
        for url in ["https://github.com/other/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip", "https://github.com.evil.test/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip", "https://u@github.com/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip", "https://github.com:443/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip", "http://github.com/TTsWorld/multi-run/releases/download/v2.0.0/MultiRun-2.0.0.zip", "https://github.com/TTsWorld/multi-run/releases/download/v2.0.0/%2e%2e/MultiRun-2.0.0.zip", r.release.archive.absoluteString + "?ignored=1", r.release.archive.absoluteString + "#fragment"] {
            XCTAssertFalse(config.trustsAsset(URL(string: url)!, name: "MultiRun-2.0.0.zip", version: "2.0.0"), url)
        }
    }
    func testOverrideRequiresTargetPhysicallyInsideRoot() throws {
        let f = try Fixture(), key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let env = ["MULTIRUN_HOME": f.root.path, "MULTIRUN_UPDATE_FEED": "http://127.0.0.1:8123/latest", "MULTIRUN_UPDATE_KEY": key]
        let outside = UpdateConfiguration(publicKey: nil, target: URL(fileURLWithPath: "/Applications/MultiRun.app"), environment: env)
        XCTAssertEqual(outside.feed, UpdateConfiguration.latestFeed); XCTAssertFalse(outside.hasKey)
        let inside = UpdateConfiguration(publicKey: nil, target: f.root.appendingPathComponent("Apps/MultiRun.app"), environment: env)
        XCTAssertEqual(inside.feed.absoluteString, env["MULTIRUN_UPDATE_FEED"]); XCTAssertTrue(inside.hasKey)
        let link = f.root.appendingPathComponent("outside")
        try f.fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/Applications"))
        XCTAssertNil(UpdateConfiguration(publicKey: nil, target: link.appendingPathComponent("MultiRun.app"), environment: env).developmentRoot)
        XCTAssertTrue(inside.trustsAsset(URL(string: "http://127.0.0.1:8123/MultiRun-2.0.0.zip")!, name: "MultiRun-2.0.0.zip", version: "2.0.0"))
        XCTAssertFalse(inside.trustsAsset(URL(string: "http://127.0.0.1:8124/MultiRun-2.0.0.zip")!, name: "MultiRun-2.0.0.zip", version: "2.0.0"))
    }
    func testMissingKeyNeverDownloadsAndManualExplains() async throws {
        let r = try UpdateTestRig()
        let noKey = UpdatePackageInstaller(configuration: UpdateConfiguration(publicKey: nil, target: r.current), loader: r.packages.loader, installer: r.packages.installer)
        let updater = Updater(version: "1.0.0", target: r.current, support: r.support, packages: noKey, relauncher: r.relauncher)
        await updater.tick()
        let result = await updater.check(manual: true)
        if case .downloadPage(let message) = result { XCTAssertTrue(message.contains("公钥")) } else { XCTFail("需要解释原因") }
        XCTAssertEqual(try recordedEffects(r.fixture.root), [])
    }
    func testStartupAfterTenSecondsDailyThenFailureRetriesThreeHoursLater() async throws {
        let r = try UpdateTestRig()
        r.clock.advance(9); await r.updater.tick(); XCTAssertNil(r.updater.outcome)
        r.clock.advance(1); await r.updater.tick(); XCTAssertEqual(r.updater.outcome, .available(r.release))
        XCTAssertEqual(r.updater.preferences.nextCheck, r.clock.date.addingTimeInterval(86400))
        let initialCalls = try recordedEffects(r.fixture.root).count
        r.clock.advance(86399); await r.updater.tick(); XCTAssertEqual(try recordedEffects(r.fixture.root).count, initialCalls)
        r.payload.failFeed = true; r.clock.advance(1); await r.updater.tick()
        XCTAssertEqual(r.updater.preferences.nextCheck, r.clock.date.addingTimeInterval(10800))
    }
    func testSkipAndOffDoNotHideManualCheckAndManualAlwaysAnswers() async throws {
        let r = try UpdateTestRig()
        r.updater.skip(r.release); r.clock.advance(10); await r.updater.tick()
        XCTAssertNil(r.updater.outcome)
        let manual = await r.updater.check(manual: true); XCTAssertEqual(manual, .available(r.release))
        r.updater.setMode(.off); r.updater.later(); r.clock.advance(86400); await r.updater.tick(); XCTAssertNil(r.updater.outcome)
        let forced = await r.updater.check(manual: true)
        XCTAssertEqual(forced, .available(r.release))
    }
    func testAutomaticStagesButTestVersionIsNeverAutomaticallyReplaced() async throws {
        let r = try UpdateTestRig(); r.updater.setMode(.automatic); r.clock.advance(10); await r.updater.tick()
        XCTAssertEqual(r.updater.outcome, .ready("2.0.0")); XCTAssertEqual(try r.version(at: r.current), "1.0.0")
        let prerelease = try UpdateTestRig(version: "1.0.0-rc1"); prerelease.updater.setMode(.automatic)
        prerelease.clock.advance(10); await prerelease.updater.tick()
        XCTAssertEqual(prerelease.updater.outcome, .available(prerelease.release)); XCTAssertNil(prerelease.updater.pendingVersion)
    }
    func testValidStageWaitsForAllRestartConditionsAndSharesUpdateLock() async throws {
        let r = try UpdateTestRig(team: "SAME-TEAM")
        let oldTree = try tree(r.current)
        let staged = await r.updater.install(r.release)
        XCTAssertEqual(staged, .ready("2.0.0"))
        XCTAssertEqual(try tree(r.current), oldTree); XCTAssertEqual(r.payload.expectedTeam, "SAME-TEAM")
        let second = Updater(version: "1.0.0", target: r.current, support: r.support, packages: r.packages, relauncher: r.relauncher)
        let concurrent = await second.check(manual: true)
        XCTAssertEqual(concurrent, .busy)
        for context in [UpdateRelaunchContext(interfaceInUse: true, signingIn: false), .init(interfaceInUse: false, signingIn: true),
                        .init(interfaceInUse: false, signingIn: false, accountOperation: true), .init(interfaceInUse: false, signingIn: false, presentingDialog: true)] {
            XCTAssertFalse(try r.updater.relaunchIfReady(context, parentPID: 321)); XCTAssertEqual(try tree(r.current), oldTree)
        }
        var terminated = false
        r.updater.terminateForRelaunch = { terminated = true }
        XCTAssertTrue(try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false), parentPID: 321))
        XCTAssertTrue(terminated); XCTAssertEqual(try r.version(at: r.current), "2.0.0")
        let plan = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        XCTAssertEqual(try tree(plan.backup), oldTree)
        XCTAssertFalse(try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false)))
    }
    func testBadZipSignatureAndWrongKeyNeverExtractOrReplace() async throws {
        for badKey in [false, true] {
            let r = try UpdateTestRig(), oldTree = try tree(r.current)
            r.payload.signature = Data(try (badKey ? Curve25519.Signing.PrivateKey() : r.key).signature(for: badKey ? r.payload.archive : Data("changed".utf8)).base64EncodedString().utf8)
            let result = await r.updater.install(r.release)
            guard case .failed = result else { return XCTFail("签名必须拒绝") }
            XCTAssertEqual(try tree(r.current), oldTree)
            XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.extract" || $0.name == "update.replace" })
        }
    }
    func testWrongBundleVersionMinimumOSAndCodeSignaturePreserveOriginal() async throws {
        for kind in ["bundle", "version", "minimum", "code"] {
            let r = try UpdateTestRig(candidateVersion: kind == "version" ? "9.0" : "2.0.0", bundle: kind == "bundle" ? "not.multirun" : "dev.multirun.app", minimum: kind == "minimum" ? "15.0" : "14.0")
            r.payload.failCode = kind == "code"
            let original = try tree(r.current), result = await r.updater.install(r.release)
            guard case .failed = result else { return XCTFail("应拒绝 \(kind)") }
            XCTAssertEqual(try tree(r.current), original)
            XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.replace" })
        }
    }
    func testUntrustedAddressesAndDeclaredOversizeAreRejectedBeforeAssetDownload() async throws {
        let r = try UpdateTestRig()
        for feed in [try UpdateTestRig.feed(r.release, size: 1024, archive: "https://evil.test/file.zip"),
                     try UpdateTestRig.feed(r.release, size: 1024, signature: "https://github.com/other/repo/file.sig"),
                     try UpdateTestRig.feed(r.release, size: Updater.maxArchiveSize + 1)] {
            r.payload.feed = feed
            let result = await r.updater.check(manual: true, install: true)
            guard case .failed = result else { return XCTFail("无效发布必须拒绝") }
        }
        XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.extract" })
        XCTAssertEqual(try recordedEffects(r.fixture.root).filter { $0.name == "update.download" }.count, 3)
    }
    func testActualOversizeIsRejectedEvenWhenManifestClaimsSmall() async throws {
        let r = try UpdateTestRig(); r.payload.archive = Data(count: Updater.maxArchiveSize + 1)
        let result = await r.updater.install(r.release)
        guard case .failed = result else { return XCTFail("下载数据不能超过 128 MB") }
        XCTAssertEqual(try r.version(at: r.current), "1.0.0")
        XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.extract" })
    }
    func testReplacementAndRelaunchFailuresLeaveOriginalIntact() async throws {
        for swapFails in [true, false] {
            let r = try UpdateTestRig(), original = try tree(r.current)
            _ = await r.updater.install(r.release)
            r.payload.failSwap = swapFails
            if !swapFails { r.relauncher.failure = "重启脚本未能启动" }
            XCTAssertThrowsError(try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false)))
            XCTAssertEqual(try tree(r.current), original)
            XCTAssertNil(try PreparedUpdate.load(support: r.support))
        }
    }
    func testUnwritableTargetReturnsDownloadPageWithoutAssets() async throws {
        let r = try UpdateTestRig(writable: false)
        let result = await r.updater.check(manual: true, install: true)
        guard case .downloadPage = result else { return XCTFail("应打开下载页") }
        XCTAssertEqual(try recordedEffects(r.fixture.root).filter { $0.name == "update.download" }.count, 1)
    }
    func testUpdateCommandCheckAndOfflineUpdateNeverLaunchApp() async throws {
        let r = try UpdateTestRig()
        let reply = try await runUpdateCommand(["--check"], updater: r.updater)
        XCTAssertTrue(reply.contains("2.0.0"))
        let result = try await runUpdateCommand([], updater: r.updater)
        XCTAssertTrue(result.contains("已安装")); XCTAssertEqual(try r.version(at: r.current), "2.0.0")
        XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.relaunch" })
        let plan = try XCTUnwrap(PreparedUpdate.load(support: r.support)); XCTAssertFalse(plan.restart)
        try await PreparedUpdate.confirmLaunch(support: r.support, app: r.current, version: "2.0.0")
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: plan.folder.path))
    }

    func testRunningTargetVersionIsConfirmedInsteadOfRolledBack() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let restarted = Updater(version: "2.0.0", target: r.current, support: r.support, packages: r.packages, relauncher: r.relauncher)
        XCTAssertEqual(try r.version(at: r.current), "2.0.0"); XCTAssertNil(try PreparedUpdate.load(support: r.support))
        if case .failed = restarted.outcome { XCTFail("成功启动不能显示失败") }
    }
    func testTwoOfflineUpdatesRemovePreviousTransaction() async throws {
        let r = try UpdateTestRig(); _ = try await runUpdateCommand([], updater: r.updater)
        let first = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        _ = try await runUpdateCommand([], updater: r.updater)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: first.folder.path))
    }
    func testBusyLockDelaysNextCheckOneMinute() async throws {
        let r = try UpdateTestRig(), lock = try FileLock(url: r.support.appendingPathComponent("update.lock"))
        r.clock.advance(10); await r.updater.tick()
        XCTAssertEqual(r.updater.preferences.nextCheck, r.clock.date.addingTimeInterval(60))
        withExtendedLifetime(lock) {}
    }
    func testInstallingAndEachConditionChangeRechecksRelaunchImmediately() async throws {
        for blocker in ["panel", "login", "none"] {
            let r = try UpdateTestRig()
            var context = UpdateRelaunchContext(interfaceInUse: blocker == "panel", signingIn: blocker == "login")
            r.updater.relaunchContext = { context }
            _ = await r.updater.install(r.release)
            if blocker != "none" {
                XCTAssertNil(try PreparedUpdate.load(support: r.support))
                context = .init(interfaceInUse: false, signingIn: false)
                r.updater.relaunchConditionsChanged()
            }
            XCTAssertNotNil(try PreparedUpdate.load(support: r.support), blocker)
            XCTAssertEqual(try r.version(at: r.current), "2.0.0", blocker)
        }
    }
    func testFirstCheckIgnoresPersistedNextDate() async throws {
        let r = try UpdateTestRig(); var preferences = UpdatePreferences(); preferences.nextCheck = r.clock.date.addingTimeInterval(86400)
        let updater = Updater(version: "1.0.0", target: r.current, support: r.support, preferences: preferences, packages: r.packages, relauncher: r.relauncher, now: { r.clock.date })
        r.clock.advance(10); await updater.tick()
        guard case .available = updater.outcome else { return XCTFail("启动检查不能被旧日期推迟") }
    }
    func testConstructingUpdaterAndCLIWhileWatcherLivesDoesNotConfirmStartup() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support)), process = try XCTUnwrap(ProcessInspector.identity(pid: getpid()))
        try Data(PreparedUpdate.record(process).utf8).write(to: update.watcher)
        let next = Updater(version: "2.0.0", target: r.current, support: r.support, packages: r.packages, relauncher: r.relauncher)
        _ = try await runUpdateCommand(["--check"], updater: next)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        XCTAssertNotNil(try PreparedUpdate.load(support: r.support))
        let commands = try r.fixture.directory("commands")
        for name in ["open", "sleep", "kill"] { try writeExecutable(commands.appendingPathComponent(name), ":") }
        let script = update.folder.appendingPathComponent("startup-crash.sh")
        try Data(SystemUpdateRelauncher.script(update, support: r.support, parentPID: 0, commands: commands, confirmationSeconds: 0).utf8).write(to: script)
        XCTAssertEqual(try runTestScript(script).0, 0)
        XCTAssertEqual(try r.version(at: r.current), "1.0.0")
    }
}

private final class OfflineUpdateLaunch: @unchecked Sendable { var lock: FileLock? }

extension UpdaterTests {
    func testOfflineUpdateRechecksManagerAfterDownloadingAndDoesNotReplaceARunningApp() async throws {
        let r = try UpdateTestRig(), payload = r.payload, support = r.support, launch = OfflineUpdateLaunch()
        let before = try tree(r.current)
        let loader = RecordingUpdateLoader(recorder: r.recorder) { url, _ in
            if url == UpdateConfiguration.latestFeed { return payload.feed }
            if url.pathExtension == "sig" {
                launch.lock = try FileLock(url: support.appendingPathComponent("manager.lock"))
                return payload.signature
            }
            return payload.archive
        }
        let packages = UpdatePackageInstaller(configuration: r.packages.configuration, loader: loader, installer: r.packages.installer)
        let updater = Updater(version: "1.0.0", target: r.current, support: r.support, packages: packages, relauncher: r.relauncher)
        do { _ = try await runUpdateCommand([], updater: updater); XCTFail("下载后应用已经启动，不能替换") }
        catch { XCTAssertTrue(error.localizedDescription.contains("请到应用里更新")) }
        XCTAssertEqual(try tree(r.current), before)
        XCTAssertNil(try PreparedUpdate.load(support: r.support))
        XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.replace" })
        launch.lock = nil
    }
}
