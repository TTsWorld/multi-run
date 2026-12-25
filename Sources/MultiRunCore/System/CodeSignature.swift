import Foundation
import Security

public enum CodeSignature {
    public static func validate(_ url: URL, requirement text: String) throws {
        var code: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw MultiRunError(L("更新未通过 Apple 证书链和开发者 Team ID 校验，已停止安装。", "The update didn’t pass the Apple certificate chain and developer Team ID check, so it wasn’t installed."))
        }
    }
    public static func team(at url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any], let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return nil }
        return team
    }
    private static func escaped(_ text: String) -> String { text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    public static func requirement(team: String, identifier: String) -> String {
        "identifier \"\(escaped(identifier))\" and anchor apple generic and certificate leaf[subject.OU] = \"\(escaped(team))\""
    }
}
