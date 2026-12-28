import CryptoKit
import XCTest
@testable import MultiRunCore

final class ReleaseWorkflowTests: XCTestCase {
    private var project: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private func environment(bin: URL) -> [String: String] {
        var result = ProcessInfo.processInfo.environment
        result["PATH"] = bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        for name in ["UPDATE_PRIVATE_KEY", "SIGN_IDENTITY", "NOTARY_PROFILE", "NOTARY_KEY", "NOTARY_KEY_ID", "NOTARY_ISSUER"] { result[name] = nil }
        return result
    }
    func testBuildScriptPackagesVersionPublicKeyAndUniversalFlags() throws {
        let f = try Fixture(), scripts = try f.directory("scripts"), resources = try f.directory("Resources"), bin = try f.directory("bin"), products = try f.directory("products")
        for name in ["LICENSE"] { try f.fm.copyItem(at: project.appendingPathComponent(name), to: f.root.appendingPathComponent(name)) }
        for name in ["Info.plist", "MultiRun.entitlements", "en.lproj", "zh-Hans.lproj"] { try f.fm.copyItem(at: project.appendingPathComponent("Resources/" + name), to: resources.appendingPathComponent(name)) }
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        try Data((key + "\n").utf8).write(to: resources.appendingPathComponent("update-public-key.txt"))
        let calls = f.root.appendingPathComponent("build-calls.log")
        try writeExecutable(bin.appendingPathComponent("swift"), """
        all="$*"
        printf '%s\\n' "$all" >> '\(calls.path)'
        case "$all" in
          *--show-bin-path*) printf '%s\\n' '\(products.path)' ;;
          *) for name in MultiRunApp multirun; do printf '%s\\n' "${all##*--triple }" > '\(products.path)'/$name; done ;;
        esac
        """)
        try writeExecutable(bin.appendingPathComponent("xcrun"), xcrunStub)
        let signed = f.root.appendingPathComponent("signed.log")
        try writeExecutable(bin.appendingPathComponent("codesign"), "printf '%s\\n' \"$*\" >> '\(signed.path)'")
        try writeExecutable(bin.appendingPathComponent("lipo"), "for last do :; done\n/bin/cat \"$2\" \"$3\" > \"$last\"")
        let script = scripts.appendingPathComponent("build-app.sh")
        let content = try String(contentsOf: project.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
            .replacingOccurrences(of: "/usr/bin/codesign", with: bin.appendingPathComponent("codesign").path)
            .replacingOccurrences(of: "/usr/bin/lipo", with: bin.appendingPathComponent("lipo").path)
        try Data(content.utf8).write(to: script)
        let result = try runFileTool("/bin/zsh", [script.path, "--version", "6.7.8", "--build", "42", "--universal"], environment: environment(bin: bin))
        XCTAssertEqual(result.0, 0, result.1)
        let app = f.root.appendingPathComponent("build/MultiRun.app")
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        // 两种架构共用一个产物目录，后编译的不能盖掉先编译的。
        for name in ["MacOS/MultiRun", "Helpers/multirun"] {
            XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Contents/" + name), encoding: .utf8), "arm64-apple-macosx14.0\nx86_64-apple-macosx14.0\n")
        }
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "6.7.8"); XCTAssertEqual(info["CFBundleVersion"] as? String, "42")
        XCTAssertEqual(info["MRUpdatePublicKey"] as? String, key)
        XCTAssertEqual(info["CFBundleIconFile"] as? String, "AppIcon"); XCTAssertEqual(info["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: app.appendingPathComponent("Contents/Resources").path).sorted(),
                       ["AppIcon.icns", "Assets.car", "LICENSE", "en.lproj", "zh-Hans.lproj"])
        XCTAssertEqual(info["CFBundleDevelopmentRegion"] as? String, "en")
        XCTAssertEqual(info["CFBundleLocalizations"] as? [String], ["en", "zh-Hans"])
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: app.appendingPathComponent("Contents/MacOS").path), ["MultiRun"])
        XCTAssertTrue(f.fm.fileExists(atPath: app.appendingPathComponent("Contents/Helpers/multirun").path))
        XCTAssertFalse(f.fm.fileExists(atPath: app.appendingPathComponent("Contents/Library").path))
        let builds = try String(contentsOf: calls, encoding: .utf8)
        XCTAssertTrue(builds.contains("-Xlinker 27.3 --triple arm64-apple-macosx14.0"))
        XCTAssertTrue(builds.contains("-j 3 -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker 27.3 --triple x86_64-apple-macosx14.0"))
        // 构建和查询产物目录用同一组参数。
        XCTAssertTrue(builds.split(separator: "\n").allSatisfy { $0.contains("-Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker 27.3") })
        let signatures = try String(contentsOf: signed, encoding: .utf8)
        XCTAssertTrue(signatures.contains("--identifier dev.multirun.cli")); XCTAssertTrue(signatures.contains("--verify --deep --strict"))
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: f.root.appendingPathComponent("build").path), ["MultiRun.app"])
        try Data().write(to: calls)
        let native = try runFileTool("/bin/zsh", [script.path, "--version", "6.7.8"], environment: environment(bin: bin))
        XCTAssertEqual(native.0, 0, native.1)
        let nativeBuild = try String(contentsOf: calls, encoding: .utf8)
        XCTAssertTrue(nativeBuild.contains("-Xlinker 27.3 --triple ")); XCTAssertTrue(nativeBuild.contains("-apple-macosx14.0"))
        let defaults = try runFileTool("/bin/zsh", [script.path], environment: environment(bin: bin))
        XCTAssertEqual(defaults.0, 0, defaults.1)
        let defaultInfo = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
        XCTAssertEqual(defaultInfo["CFBundleShortVersionString"] as? String, "1.0.0")
    }
    func testReleasePreflightFailsBeforeBuildAndListsMissingInputs() throws {
        let f = try Fixture(), scripts = try f.directory("scripts"), bin = try f.directory("bin")
        let script = scripts.appendingPathComponent("release.sh")
        try f.fm.copyItem(at: project.appendingPathComponent("scripts/release.sh"), to: script)
        let result = try runFileTool("/bin/zsh", [script.path, "1.2.3"], environment: environment(bin: bin))
        XCTAssertNotEqual(result.0, 0); XCTAssertTrue(result.1.contains("UPDATE_PRIVATE_KEY")); XCTAssertTrue(result.1.contains("SIGN_IDENTITY")); XCTAssertTrue(result.1.contains("NOTARY_PROFILE"))
        XCTAssertFalse(f.fm.fileExists(atPath: f.root.appendingPathComponent("build").path))
    }
    func testKeyScriptGeneratesPrivateKeyWith0600AndNeverOverwritesIt() throws {
        let f = try Fixture(), scripts = try f.directory("scripts"), bin = try f.directory("bin")
        for name in ["update-key.sh", "update-sign.swift"] { try f.fm.copyItem(at: project.appendingPathComponent("scripts/" + name), to: scripts.appendingPathComponent(name)) }
        let outside = try Fixture()
        let keyFile = outside.root.appendingPathComponent("private-key"), script = scripts.appendingPathComponent("update-key.sh")
        let result = try runFileTool("/bin/zsh", [script.path, keyFile.path], environment: environment(bin: bin))
        XCTAssertEqual(result.0, 0, result.1)
        let privateData = try Data(contentsOf: keyFile), publicFile = f.root.appendingPathComponent("Resources/update-public-key.txt")
        let publicData = try Data(contentsOf: publicFile)
        XCTAssertEqual((try f.fm.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let privateRaw = try XCTUnwrap(Data(base64Encoded: String(decoding: privateData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateRaw)
        XCTAssertEqual(String(decoding: publicData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), key.publicKey.rawRepresentation.base64EncodedString())
        let second = try runFileTool("/bin/zsh", [script.path, keyFile.path], environment: environment(bin: bin))
        XCTAssertNotEqual(second.0, 0); XCTAssertEqual(try Data(contentsOf: keyFile), privateData); XCTAssertEqual(try Data(contentsOf: publicFile), publicData)
    }
    func testLocalAndFormalReleaseWorkflowUsesFakeSigningNotaryAndDMGWithoutUpload() throws {
        for local in [true, false] {
            let f = try Fixture(), scripts = try f.directory("scripts"), resources = try f.directory("Resources"), bin = try f.directory("bin")
            let app = try f.app("template/MultiRun", version: "6.7.8", bundle: "dev.multirun.app")
            _ = try f.directory("template/MultiRun.app/Contents/Helpers")
            try Data("binary".utf8).write(to: app.appendingPathComponent("Contents/Helpers/multirun"))
            try f.fm.copyItem(at: project.appendingPathComponent("Resources/MultiRun.entitlements"), to: resources.appendingPathComponent("MultiRun.entitlements"))
            try f.fm.copyItem(at: project.appendingPathComponent("scripts/update-sign.swift"), to: scripts.appendingPathComponent("update-sign.swift"))
            let key = Curve25519.Signing.PrivateKey(), privateFile = f.root.appendingPathComponent("private-key")
            try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: privateFile)
            try Data(key.publicKey.rawRepresentation.base64EncodedString().utf8).write(to: resources.appendingPathComponent("update-public-key.txt"))
            let log = f.root.appendingPathComponent("release-calls.log")
            let append = "printf '%s\\n' \"$0 $*\" >> '\(log.path)'\n"
            let build = scripts.appendingPathComponent("build-app.sh")
            try writeExecutable(build, append + "mkdir -p build\n/usr/bin/ditto '\(app.path)' build/MultiRun.app")
            try writeExecutable(bin.appendingPathComponent("codesign"), append)
            try writeExecutable(bin.appendingPathComponent("hdiutil"), append + """
            while [ "$#" -gt 0 ]; do
              if [ "$1" = -srcfolder ]; then [ -L "$2/Applications" ]; [ "$(readlink "$2/Applications")" = /Applications ]; fi
              last=$1; shift
            done
            printf dmg > "$last"
            """)
            try writeExecutable(bin.appendingPathComponent("security"), append + "printf '%s\\n' 'Developer ID Application: Test'")
            try writeExecutable(bin.appendingPathComponent("xcrun"), append + "case \"$*\" in *'notarytool submit'*) printf '%s\\n' '{\"status\":\"Accepted\"}' ;; esac")
            let script = scripts.appendingPathComponent("release.sh")
            let content = try String(contentsOf: project.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
                .replacingOccurrences(of: "/usr/bin/codesign", with: bin.appendingPathComponent("codesign").path)
                .replacingOccurrences(of: "/usr/bin/hdiutil", with: bin.appendingPathComponent("hdiutil").path)
            try Data(content.utf8).write(to: script)
            var env = environment(bin: bin); env["UPDATE_PRIVATE_KEY"] = privateFile.path
            if !local { env["SIGN_IDENTITY"] = "Developer ID Application: Test"; env["NOTARY_PROFILE"] = "synthetic-profile" }
            let result = try runFileTool("/bin/zsh", [script.path, "6.7.8"] + (local ? ["--local"] : []), environment: env)
            XCTAssertEqual(result.0, 0, result.1)
            let archive = f.root.appendingPathComponent("build/MultiRun-6.7.8.zip")
            XCTAssertTrue(UpdateSignature.verify(try Data(contentsOf: archive), signature: try Data(contentsOf: archive.appendingPathExtension("sig")), publicKey: key.publicKey.rawRepresentation.base64EncodedString()))
            XCTAssertTrue(f.fm.fileExists(atPath: f.root.appendingPathComponent("build/MultiRun-6.7.8.dmg").path))
            let calls = try String(contentsOf: log, encoding: .utf8)
            XCTAssertTrue(calls.contains("--version 6.7.8 --universal"))
            XCTAssertEqual(calls.contains("--options runtime --timestamp"), !local)
            XCTAssertEqual(calls.contains("--identifier dev.multirun.cli"), !local)
            XCTAssertEqual(calls.contains("notarytool submit"), !local)
            XCTAssertEqual(calls.contains("stapler staple"), !local)
            let dmgPath = f.root.appendingPathComponent("build/MultiRun-6.7.8.dmg").path
            XCTAssertTrue(calls.split(separator: "\n").contains { $0.contains("codesign") && $0.contains(dmgPath) && $0.contains("--sign") })
            if !local {
                XCTAssertTrue(calls.contains("notarytool submit " + dmgPath))
                XCTAssertTrue(calls.contains("stapler staple " + dmgPath))
            }
            XCTAssertFalse(calls.contains("upload")); XCTAssertFalse(calls.contains("/usr/bin/open"))
        }
    }
    func testRelativeKeyPathIsResolvedBeforeChangingDirectoryAndRepositoryPathIsRejected() throws {
        let repo = try Fixture(), caller = try Fixture(), scripts = try repo.directory("scripts"), bin = try repo.directory("bin")
        for name in ["update-key.sh", "update-sign.swift"] { try repo.fm.copyItem(at: project.appendingPathComponent("scripts/" + name), to: scripts.appendingPathComponent(name)) }
        let script = scripts.appendingPathComponent("update-key.sh")
        let generated = try runFileTool("/bin/zsh", [script.path, "relative-key"], environment: environment(bin: bin), workingDirectory: caller.root)
        XCTAssertEqual(generated.0, 0, generated.1)
        XCTAssertTrue(caller.fm.fileExists(atPath: caller.root.appendingPathComponent("relative-key").path))
        XCTAssertFalse(repo.fm.fileExists(atPath: repo.root.appendingPathComponent("relative-key").path))
        let rejected = try runFileTool("/bin/zsh", [script.path, "private-key"], environment: environment(bin: bin), workingDirectory: repo.root)
        XCTAssertNotEqual(rejected.0, 0); XCTAssertTrue(rejected.1.contains("仓库外"))
        XCTAssertFalse(repo.fm.fileExists(atPath: repo.root.appendingPathComponent("private-key").path))
        let build = try String(contentsOf: project.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        XCTAssertTrue(build.contains("1.0.0"))
    }
}
