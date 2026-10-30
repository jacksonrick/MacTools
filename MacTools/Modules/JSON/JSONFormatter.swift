import Foundation

/// JSON 文本处理：去转义、格式化、压缩、折叠区间计算。
///
/// 全部走字符扫描而不是「解析成 AST 再序列化」：
/// - 保留键的原始顺序（`JSONSerialization` 会按哈希重排，读起来会莫名其妙）
/// - 保留数字写法（`1.50` 不会被改成 `1.5`，`1e3` 不会被展开）
/// - 格式化结果对原文是幂等的（再格式化一次不会再变）
///
/// 合法性校验另用 `JSONSerialization` 兜底——只判定「是不是合法 JSON」，不参与输出。
enum JSONFormatter {

    enum FormatError: LocalizedError {
        case invalid(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .invalid(let detail): "JSON 格式有误：\(detail)"
            case .empty: "没有可格式化的内容"
            }
        }
    }

    // MARK: - 校验

    static func isValid(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
    }

    private static func validate(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FormatError.empty }
        guard let data = trimmed.data(using: .utf8) else { throw FormatError.invalid("不是有效的 UTF-8") }
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw FormatError.invalid(describe(error))
        }
    }

    /// 把 `JSONSerialization` 的英文报错压成一句够定位的中文。
    private static func describe(_ error: Error) -> String {
        let raw = (error as NSError).debugDescription
        if raw.contains("line") || raw.contains("character") {
            // 系统文案形如 "Unexpected character '}' around line 3, column 5."
            if let range = raw.range(of: "line") {
                return String(raw[range.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ".\" "))
            }
        }
        return "结构不完整或含有非法字符"
    }

    // MARK: - 去转义

    /// 把被转义过的 JSON 还原成可读文本。
    ///
    /// 典型输入是日志/接口文档里复制出来的 `{\"a\":1}` 或 `"{\"a\":1}"`。
    /// **只在还原后的结果确实能解析成 JSON 时才采用**——否则正常 JSON 里合法的
    /// `\n`、`\"` 会被误伤（比如 `"line1\nline2"` 本身是正确写法）。
    static func unescapeIfNeeded(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("\\"), !isValid(trimmed) || trimmed.hasPrefix("\"") else {
            // 原样就能解析且不是「整段被引号包住」的情形：不动。
            return text
        }

        // 整段被引号包住：先剥掉外层引号（`"{\"a\":1}"` 是一个 JSON 字符串字面量）。
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
            let unescaped = unescape(inner)
            if isValid(unescaped) { return unescaped }
        }

        let unescaped = unescape(trimmed)
        if isValid(unescaped) { return unescaped }
        return text
    }

    /// 逐字符还原转义序列。无法识别的序列原样保留，不猜测。
    static func unescape(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var out = String()
        out.reserveCapacity(scalars.count)

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "\\", index + 1 < scalars.count else {
                out.unicodeScalars.append(scalar)
                index += 1
                continue
            }

            let next = scalars[index + 1]
            switch next {
            case "\"": out.append("\""); index += 2
            case "\\": out.append("\\"); index += 2
            case "/": out.append("/"); index += 2
            case "n": out.append("\n"); index += 2
            case "r": out.append("\r"); index += 2
            case "t": out.append("\t"); index += 2
            case "b": out.append("\u{08}"); index += 2
            case "f": out.append("\u{0C}"); index += 2
            case "u":
                if let (character, consumed) = decodeUnicodeEscape(scalars, from: index) {
                    out.unicodeScalars.append(character)
                    index += consumed
                } else {
                    out.append("\\")
                    index += 1
                }
            default:
                out.append("\\")
                index += 1
            }
        }
        return out
    }

    /// `\uXXXX`，并在遇到 UTF-16 代理对时把紧随的 `\uYYYY` 一起吃掉。
    /// 返回 (还原出的字符, 消耗的 scalar 数)。
    private static func decodeUnicodeEscape(
        _ scalars: [Unicode.Scalar],
        from index: Int
    ) -> (Unicode.Scalar, Int)? {
        func hex(at start: Int) -> UInt32? {
            guard start + 3 < scalars.count else { return nil }
            var value: UInt32 = 0
            for offset in 0..<4 {
                guard let digit = hexDigit(scalars[start + offset]) else { return nil }
                value = value * 16 + digit
            }
            return value
        }

        guard let first = hex(at: index + 2) else { return nil }

        // 高位代理：后面必须跟一个低位代理，拼成一个完整码点。
        if (0xD800...0xDBFF).contains(first) {
            let pairStart = index + 6
            guard pairStart + 1 < scalars.count,
                  scalars[pairStart] == "\\", scalars[pairStart + 1] == "u",
                  let second = hex(at: pairStart + 2),
                  (0xDC00...0xDFFF).contains(second) else {
                return nil
            }
            let combined = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
            guard let scalar = Unicode.Scalar(combined) else { return nil }
            return (scalar, 12)
        }

        guard let scalar = Unicode.Scalar(first) else { return nil }
        return (scalar, 6)
    }

    /// `Unicode.Scalar` 没有 `hexDigitValue`（那是 `Character` 的），自己换算。
    private static func hexDigit(_ scalar: Unicode.Scalar) -> UInt32? {
        switch scalar {
        case "0"..."9": scalar.value - 0x30
        case "a"..."f": scalar.value - 0x61 + 10
        case "A"..."F": scalar.value - 0x41 + 10
        default: nil
        }
    }

    // MARK: - 格式化

    /// 2 空格缩进。空对象 / 空数组保持 `{}` / `[]` 不展开。
    static func pretty(_ text: String, indentWidth: Int = 2) throws -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(source)
        return scan(source, indentWidth: indentWidth, minify: false)
    }

    /// 去掉字符串外的所有空白。
    static func minify(_ text: String) throws -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(source)
        return scan(source, indentWidth: 0, minify: true)
    }

    /// 单次扫描完成格式化 / 压缩：只处理字符串之外的空白，字符串内部原样搬运。
    private static func scan(_ text: String, indentWidth: Int, minify: Bool) -> String {
        let chars = Array(text)
        let indentUnit = String(repeating: " ", count: max(indentWidth, 0))

        var out = String()
        out.reserveCapacity(chars.count + chars.count / 4)
        var depth = 0
        var inString = false
        var escaped = false

        func lineBreak() {
            guard !minify else { return }
            out.append("\n")
            out.append(String(repeating: indentUnit, count: max(depth, 0)))
        }

        /// 跳过空白看下一个有效字符（判断空块 `{}` / `[]`）。
        func nextMeaningful(after index: Int) -> Character? {
            var cursor = index + 1
            while cursor < chars.count, chars[cursor].isWhitespace { cursor += 1 }
            return cursor < chars.count ? chars[cursor] : nil
        }

        /// 往回跳过空白看上一个有效字符。
        func previousMeaningful(before index: Int) -> Character? {
            var cursor = index - 1
            while cursor >= 0, chars[cursor].isWhitespace { cursor -= 1 }
            return cursor >= 0 ? chars[cursor] : nil
        }

        var index = 0
        while index < chars.count {
            let character = chars[index]

            if inString {
                out.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index += 1
                continue
            }

            switch character {
            case "\"":
                inString = true
                out.append(character)

            case "{", "[":
                out.append(character)
                let closing: Character = character == "{" ? "}" : "]"
                depth += 1
                if nextMeaningful(after: index) == closing {
                    // 空块不换行
                } else {
                    lineBreak()
                }

            case "}", "]":
                depth -= 1
                let opening: Character = character == "}" ? "{" : "["
                if previousMeaningful(before: index) == opening {
                    out.append(character)
                } else {
                    lineBreak()
                    out.append(character)
                }

            case ",":
                out.append(character)
                lineBreak()

            case ":":
                out.append(character)
                if !minify { out.append(" ") }

            case " ", "\n", "\r", "\t":
                break

            default:
                out.append(character)
            }

            index += 1
        }
        return out
    }

    // MARK: - 折叠区间

    /// 一个可折叠块：起止行（0-based，闭区间）。
    struct FoldBlock: Hashable {
        let startLine: Int
        let endLine: Int

        /// 折叠后省掉的行数。
        var hiddenLineCount: Int { max(endLine - startLine - 1, 0) }
    }

    /// 找出格式化文本里所有「跨 3 行以上」的 `{}` / `[]` 块。
    /// 只跨一两行的块折叠后几乎省不下空间，反而增加跳转噪音，直接不列出。
    static func foldBlocks(_ text: String) -> [FoldBlock] {
        let chars = Array(text)
        var stack: [Int] = []      // 未闭合括号所在行
        var blocks: [FoldBlock] = []
        var line = 0
        var inString = false
        var escaped = false

        for character in chars {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                } else if character == "\n" {
                    line += 1
                }
                continue
            }

            switch character {
            case "\"":
                inString = true
            case "{", "[":
                stack.append(line)
            case "}", "]":
                if let start = stack.popLast(), line - start >= 2 {
                    blocks.append(FoldBlock(startLine: start, endLine: line))
                }
            case "\n":
                line += 1
            default:
                break
            }
        }
        return blocks
    }

    /// 按已折叠的块生成显示文本：块的中间行替换成一行 `…`，首尾行保留。
    /// 嵌套块若外层已折叠，内层不再处理（已经看不见了）。
    static func collapse(_ text: String, blocks: Set<FoldBlock>) -> String {
        guard !blocks.isEmpty else { return text }
        let lines = text.components(separatedBy: "\n")

        // 起点 → 终点，同一位置只取最外层（终点最大的那个）。
        var endByStart: [Int: Int] = [:]
        for block in blocks {
            endByStart[block.startLine] = max(endByStart[block.startLine] ?? 0, block.endLine)
        }

        var out: [String] = []
        out.reserveCapacity(lines.count)
        var index = 0
        while index < lines.count {
            guard let end = endByStart[index], end < lines.count else {
                out.append(lines[index])
                index += 1
                continue
            }
            out.append(lines[index])
            let indent = leadingSpaces(lines[index]) + "  "
            out.append(indent + "…")
            index = end
        }
        return out.joined(separator: "\n")
    }

    private static func leadingSpaces(_ line: String) -> String {
        String(line.prefix { $0 == " " })
    }
}
