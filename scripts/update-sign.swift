import Foundation
import CryptoKit
import Darwin

func privateKey(_ file: String) throws -> Curve25519.Signing.PrivateKey {
    let text = try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text) else { throw NSError(domain: "签名私钥格式无效", code: 1) }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
}
do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let action = args.first else { throw NSError(domain: "缺少签名操作", code: 1) }
    switch action {
    case "generate" where args.count == 3:
        let key = Curve25519.Signing.PrivateKey()
        let descriptor = Darwin.open(args[1], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: "私钥文件已存在或无法写入", code: 1) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8)); try handle.close()
        try (key.publicKey.rawRepresentation.base64EncodedString() + "\n").write(toFile: args[2], atomically: true, encoding: .utf8)
    case "check" where args.count == 3:
        let key = try privateKey(args[1])
        let expected = try String(contentsOfFile: args[2], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.publicKey.rawRepresentation.base64EncodedString() == expected else { throw NSError(domain: "私钥与内置公钥不匹配", code: 1) }
    case "sign" where args.count == 4:
        let signature = try privateKey(args[1]).signature(for: Data(contentsOf: URL(fileURLWithPath: args[2])))
        try (signature.base64EncodedString() + "\n").write(toFile: args[3], atomically: true, encoding: .utf8)
    default: throw NSError(domain: "签名操作的参数无效", code: 1)
    }
} catch {
    FileHandle.standardError.write(Data("更新签名操作失败：\(error.localizedDescription)\n".utf8))
    exit(1)
}
