import Foundation

// 复制分身时要找出 config.toml 提到的文件，只需要里面的字符串值，不解析结构。
// 键和值不区分；看不懂的地方跳过，不报错。
enum TOMLStrings {
    static func scan(_ text: String) -> [String] {
        let source = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        var found: [String] = [], index = 0
        while index < source.count {
            let scalar = source[index]
            if scalar == "#" {
                while index < source.count && source[index] != "\n" { index += 1 }
            } else if scalar == "\"" || scalar == "'" {
                let multiline = index + 2 < source.count && source[index + 1] == scalar && source[index + 2] == scalar
                let width = multiline ? 3 : 1
                if let (value, end) = string(in: source, from: index + width, quote: scalar, multiline: multiline) {
                    found.append(value); index = end
                } else { index += width }
            } else { index += 1 }
        }
        return found
    }

    // 从开引号之后读到闭引号，返回内容和下一个位置；没有闭合时返回 nil。
    private static func string(in source: [Unicode.Scalar], from start: Int, quote: Unicode.Scalar, multiline: Bool) -> (String, Int)? {
        var value = String.UnicodeScalarView(), index = start
        // 多行字符串紧跟开引号的换行不算内容。
        if multiline && index < source.count && source[index] == "\n" { index += 1 }
        while index < source.count {
            let scalar = source[index]
            if scalar == quote {
                var run = 1
                while index + run < source.count && source[index + run] == quote { run += 1 }
                if !multiline { return (String(value), index + 1) }
                // 三个引号闭合，前面多出来的算内容。
                value.append(contentsOf: repeatElement(quote, count: run >= 3 ? run - 3 : run))
                index += run
                if run >= 3 { return (String(value), index) }
            } else if scalar == "\n" && !multiline {
                return nil
            } else if scalar == "\\" && quote == "\"" && index + 1 < source.count && (multiline || source[index + 1] != "\n") {
                let escaped = source[index + 1]
                index += 2
                switch escaped {
                case "b": value.append("\u{8}")
                case "t": value.append("\t")
                case "n": value.append("\n")
                case "f": value.append("\u{C}")
                case "r": value.append("\r")
                case "\"", "\\": value.append(escaped)
                case "u", "U":
                    let count = escaped == "u" ? 4 : 8
                    if index + count <= source.count, let code = UInt32(String(String.UnicodeScalarView(source[index..<index + count])), radix: 16),
                       let decoded = Unicode.Scalar(code) {
                        value.append(decoded); index += count
                    } else { value.append("\\"); value.append(escaped) }
                case " ", "\t", "\n":
                    // 行末的反斜杠连同后面的空白一起去掉。
                    while index < source.count && (source[index] == " " || source[index] == "\t" || source[index] == "\n") { index += 1 }
                default: value.append("\\"); value.append(escaped)
                }
            } else {
                value.append(scalar); index += 1
            }
        }
        return nil
    }
}
