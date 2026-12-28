import XCTest
@testable import MultiRunCore

// 代替 xcrun：查 SDK 版本、按输入文件的行数报告各架构的 SDK、按 actool 的参数写出产物。用环境变量模拟各种失败。
let xcrunStub = """
case "$1" in
--sdk) [ "$3" = --show-sdk-version ]; echo 27.3; exit ;;
vtool)
  while read -r line; do
    version=27.3
    case "${VTOOL_FAILURE:-}:$3" in sdk:*|helper:*/Helpers/multirun) version=14.0 ;; esac
    echo "      sdk $version"
  done < "$3"
  exit ;;
actool) ;;
*) exit 64 ;;
esac
while [ $# -gt 1 ]; do
  case "$1" in --compile) out="$2" ;; --output-partial-info-plist) plist="$2" ;; esac
  shift
done
case "${ACTOOL_FAILURE:-}" in exit) exit 42 ;; esac
[ "${ACTOOL_FAILURE:-}" = car ] || printf car > "$out/Assets.car"
[ "${ACTOOL_FAILURE:-}" = icns ] || printf icns > "$out/AppIcon.icns"
keys='<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleIconName</key><string>AppIcon</string>'
[ "${ACTOOL_FAILURE:-}" != keys ] || keys=
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>%s</dict></plist>' "$keys" > "$plist"
"""

final class BuildScriptTests: XCTestCase {
    func testBuildFailureRemovesPreviousProductBeforeCompilation() throws {
        let f = try Fixture()
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let scripts = try f.directory("scripts"), bin = try f.directory("bin")
        let script = scripts.appendingPathComponent("build-app.sh")
        try f.fm.copyItem(at: project.appendingPathComponent("scripts/build-app.sh"), to: script)
        let old = try f.directory("build/MultiRun.app")
        try Data("旧产物".utf8).write(to: old.appendingPathComponent("sentinel"))
        let swift = bin.appendingPathComponent("swift")
        try Data("#!/bin/sh\nexit 42\n".utf8).write(to: swift)
        try f.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: swift.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = bin.path + ":/usr/bin:/bin"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        XCTAssertNotEqual(process.terminationStatus, 0)
        XCTAssertFalse(f.fm.fileExists(atPath: old.path))
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: f.root.appendingPathComponent("build").path), [])
    }

    func testSigningAndVerificationFailuresNeverPublishAppOrLeaveStagingDirectory() throws {
        for failure in ["sign", "verify"] {
            let f = try Fixture()
            let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let scripts = try f.directory("scripts"), bin = try f.directory("bin"), products = try f.directory("products")
            _ = try f.directory("build/MultiRun.app")
            for name in ["LICENSE"] { try f.fm.copyItem(at: project.appendingPathComponent(name), to: f.root.appendingPathComponent(name)) }
            _ = try f.directory("Resources")
            for name in ["Info.plist", "MultiRun.entitlements", "en.lproj", "zh-Hans.lproj"] {
                try f.fm.copyItem(at: project.appendingPathComponent("Resources/" + name), to: f.root.appendingPathComponent("Resources/" + name))
            }
            for name in ["MultiRunApp", "multirun"] { try Data("测试占位文件\n".utf8).write(to: products.appendingPathComponent(name)) }
            try writeExecutable(bin.appendingPathComponent("xcrun"), xcrunStub)
            let swift = bin.appendingPathComponent("swift"), codesign = bin.appendingPathComponent("codesign")
            let swiftStub = """
            #!/bin/sh
            case "$*" in *--show-bin-path*) printf '%s\\n' '\(products.path)' ;; esac
            """
            let codesignStub = """
            #!/bin/sh
            if [ '\(failure)' = sign ]; then exit 42; fi
            case "$*" in *--verify*) exit 42 ;; esac
            """
            for (url, content) in [(swift, swiftStub), (codesign, codesignStub)] {
                try Data(content.utf8).write(to: url)
                try f.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
            let script = scripts.appendingPathComponent("build-app.sh")
            let content = try String(contentsOf: project.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
                .replacingOccurrences(of: "/usr/bin/codesign", with: codesign.path)
            try Data(content.utf8).write(to: script)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [script.path]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = bin.path + ":/usr/bin:/bin"
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            XCTAssertNotEqual(process.terminationStatus, 0)
            XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: f.root.appendingPathComponent("build").path), [], failure)
        }
    }

    func testIconAndSDKFailuresNeverPublishAppOrLeaveStagingDirectory() throws {
        // actool 失败、少产物、少图标键、任一程序记录的 SDK 版本不对，或语言文件缺失、缺键时都要停下；成功时作为对照。
        for failure in ["exit", "car", "icns", "keys", "sdk", "helper", "strings", "key", ""] {
            let f = try Fixture()
            let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let scripts = try f.directory("scripts"), bin = try f.directory("bin"), products = try f.directory("products")
            for name in ["LICENSE"] { try f.fm.copyItem(at: project.appendingPathComponent(name), to: f.root.appendingPathComponent(name)) }
            _ = try f.directory("Resources")
            for name in ["Info.plist", "MultiRun.entitlements", "en.lproj", "zh-Hans.lproj"] {
                try f.fm.copyItem(at: project.appendingPathComponent("Resources/" + name), to: f.root.appendingPathComponent("Resources/" + name))
            }
            let strings = f.root.appendingPathComponent("Resources/en.lproj/InfoPlist.strings")
            if failure == "strings" { try f.fm.removeItem(at: strings) }
            if failure == "key" { try Data("\"other\" = \"x\";".utf8).write(to: strings) }
            for name in ["MultiRunApp", "multirun"] { try Data("测试占位文件\n".utf8).write(to: products.appendingPathComponent(name)) }
            try writeExecutable(bin.appendingPathComponent("swift"), "case \"$*\" in *--show-bin-path*) printf '%s\\n' '\(products.path)' ;; esac")
            try writeExecutable(bin.appendingPathComponent("xcrun"), xcrunStub)
            let codesign = bin.appendingPathComponent("codesign")
            try writeExecutable(codesign, ":")
            let script = scripts.appendingPathComponent("build-app.sh")
            try Data(String(contentsOf: project.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
                .replacingOccurrences(of: "/usr/bin/codesign", with: codesign.path).utf8).write(to: script)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [script.path]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = bin.path + ":/usr/bin:/bin"
            environment["ACTOOL_FAILURE"] = failure
            environment["VTOOL_FAILURE"] = failure
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus == 0, failure.isEmpty, failure)
            XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: f.root.appendingPathComponent("build").path),
                           failure.isEmpty ? ["MultiRun.app"] : [], failure)
        }
    }
}
