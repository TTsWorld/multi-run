import Foundation

// 分身设置要读 config.toml 里的几个键。按键的完整路径取字符串值，数组和其他类型只检查能不能跳过去。
// 表头、点式键、内联表得到同样的路径；写法看不懂就整个放弃，不给出可能错的内容。
struct TOMLTables {
    enum Value: Equatable { case string(String), table, other }
    private(set) var values: [[String]: Value] = [:]
    private let source: [Unicode.Scalar]
    private var index = 0

    init?(_ text: String) {
        source = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.drop { $0 == "\u{FEFF}" })
        guard document() else { return nil }
    }

    // 这个路径自己或者它下面有内容。
    func contains(_ path: [String]) -> Bool { values.keys.contains { $0.starts(with: path) } }

    private var current: Unicode.Scalar? { index < source.count ? source[index] : nil }
    private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
        guard current == scalar else { return false }
        index += 1
        return true
    }
    private mutating func spaces() { while current == " " || current == "\t" { index += 1 } }
    private mutating func comment() { if current == "#" { while current != nil && current != "\n" { index += 1 } } }
    private mutating func blank() {
        repeat { spaces(); comment() } while take("\n")
    }

    private mutating func document() -> Bool {
        var table: [String] = []
        // [[…]] 里的键不记，以免和同名的普通表混在一起。
        var recording = true
        while true {
            blank()
            if current == nil { return true }
            if take("[") {
                let array = take("[")
                guard let path = key(), take("]"), !array || take("]") else { return false }
                table = path; recording = !array
                if recording && values[path] == nil { values[path] = .table }
            } else {
                guard pair(under: table, recording: recording, depth: 0) else { return false }
            }
            spaces(); comment()
            guard current == nil || current == "\n" else { return false }
        }
    }

    // 点分开的键，每一段可以带引号。
    private mutating func key() -> [String]? {
        var path: [String] = []
        repeat {
            spaces()
            if let quote = current, quote == "\"" || quote == "'" {
                guard let (text, end) = TOMLStrings.string(in: source, from: index + 1, quote: quote, multiline: false) else { return nil }
                path.append(text); index = end
            } else {
                let start = index
                while let scalar = current, scalar.isASCII, scalar.properties.isAlphabetic || "0123456789_-".unicodeScalars.contains(scalar) { index += 1 }
                guard index > start else { return nil }
                path.append(String(String.UnicodeScalarView(source[start..<index])))
            }
            spaces()
        } while take(".")
        return path
    }

    private mutating func pair(under table: [String], recording: Bool, depth: Int) -> Bool {
        guard let path = key(), take("=") else { return false }
        spaces()
        return value(at: table + path, recording: recording, depth: depth)
    }

    private mutating func value(at path: [String], recording: Bool, depth: Int) -> Bool {
        guard depth < 32, let first = current else { return false }
        var result = Value.other
        if first == "\"" || first == "'" {
            let multiline = index + 2 < source.count && source[index + 1] == first && source[index + 2] == first
            guard let (text, end) = TOMLStrings.string(in: source, from: index + (multiline ? 3 : 1), quote: first, multiline: multiline) else { return false }
            result = .string(text); index = end
        } else if take("[") {
            while true {
                blank()
                if take("]") { break }
                guard value(at: path, recording: false, depth: depth + 1) else { return false }
                blank()
                if take("]") { break }
                guard take(",") else { return false }
            }
        } else if take("{") {
            result = .table
            while true {
                blank()
                if take("}") { break }
                guard pair(under: path, recording: recording, depth: depth + 1) else { return false }
                blank()
                if take("}") { break }
                guard take(",") else { return false }
            }
        } else {
            // 数字、布尔和时间。没加引号的文字不是合法的值。
            let start = index
            while let scalar = current, !",]}#\n".unicodeScalars.contains(scalar) { index += 1 }
            let text = String(String.UnicodeScalarView(source[start..<index])).trimmingCharacters(in: .whitespaces)
            // 中间的空格只有日期和时间之间那一个，多出来的文字说明这一行写错了。
            let pattern = "^(true|false|[+-]?(inf|nan)|[+-]?[0-9][0-9A-Za-z_.+:-]*( [0-9]{2}:[0-9A-Za-z_.+:-]*)?)$"
            guard text.range(of: pattern, options: .regularExpression) != nil else { return false }
        }
        if recording {
            // 同一个键写两次客户端也读不了。
            if values[path] != nil && result != .table { return false }
            values[path] = result
        }
        return true
    }
}
