import Foundation

// 读 Swift 源码里的字符串字面量，记下它在 L 的哪一侧。只认本项目用到的写法。
struct SourceStrings {
    enum Side { case chinese, english, neither }
    // 插值里的代码换成 \()。
    struct Literal { let line: Int; let text: String; let side: Side }
    // 两个参数的源码原文。
    struct Call { let line: Int; let chinese: String; let english: String }

    private(set) var literals: [Literal] = []
    private(set) var calls: [Call] = []
    private let source: [Character]
    private var index = 0, line = 1
    // 还没闭合的 L(…)：括号深度、读到第几个参数、各参数的起止。
    private var open: [(depth: Int, line: Int, starts: [Int], ends: [Int])] = []
    private var depth = 0

    init(_ text: String) {
        source = Array(text)
        code(inInterpolation: false)
    }

    private func starts(_ text: String, at offset: Int = 0) -> Bool {
        let start = index + offset
        return start >= 0 && start + text.count <= source.count && String(source[start..<start + text.count]) == text
    }
    private mutating func advance(_ count: Int = 1) {
        for _ in 0..<count where index < source.count {
            if source[index].isNewline { line += 1 }
            index += 1
        }
    }
    private mutating func code(inInterpolation: Bool) {
        let base = depth
        while index < source.count {
            let character = source[index]
            if starts("//") { while index < source.count && !source[index].isNewline { advance() } }
            else if starts("/*") { while index < source.count && !starts("*/") { advance() }; advance(2) }
            else if character == "\"" || character == "#" && (starts("\"", at: 1) || starts("#", at: 1)) { string() }
            else if starts("L(") && !(index > 0 && (source[index - 1].isLetter || source[index - 1].isNumber || source[index - 1] == "_" || source[index - 1] == "."))
                        && !starts("func ", at: -5) {
                depth += 1
                open.append((depth, line, [index + 2], []))
                advance(2)
            } else {
                if "([{".contains(character) { depth += 1 }
                else if ")]}".contains(character) {
                    if inInterpolation && depth == base { advance(); return }
                    if let call = open.last, call.depth == depth {
                        let ends = call.ends + [index]
                        open.removeLast()
                        if call.starts.count >= 2 {
                            func argument(_ n: Int) -> String { String(source[call.starts[n]..<ends[n]]).trimmingCharacters(in: .whitespacesAndNewlines) }
                            calls.append(Call(line: call.line, chinese: argument(0), english: argument(1)))
                        }
                    }
                    depth -= 1
                } else if character == ",", let call = open.last, call.depth == depth {
                    open[open.count - 1].ends.append(index)
                    open[open.count - 1].starts.append(index + 1)
                }
                advance()
            }
        }
    }
    private mutating func string() {
        var hashes = 0
        while index < source.count && source[index] == "#" { hashes += 1; advance() }
        let multiline = starts("\"\"\"")
        let closing = String(repeating: "\"", count: multiline ? 3 : 1) + String(repeating: "#", count: hashes)
        let escape = "\\" + String(repeating: "#", count: hashes)
        let start = line
        var side = Side.neither
        if let call = open.last, call.starts.count <= 2 { side = call.starts.count == 1 ? .chinese : .english }
        advance(multiline ? 3 : 1)
        var text = ""
        while index < source.count && !starts(closing) {
            if starts(escape) {
                advance(escape.count)
                if starts("(") { advance(); depth += 1; code(inInterpolation: true); depth -= 1; text += "\\()" }
                else { text += "\\" + String(source[index]); advance() }
            } else { text.append(source[index]); advance() }
        }
        advance(closing.count)
        literals.append(Literal(line: start, text: text, side: side))
    }
}
