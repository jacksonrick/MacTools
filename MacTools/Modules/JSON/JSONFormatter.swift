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

    /// 「去除转义」按钮：用户明确要求，所以不判断结果是否还合法，按字面还原。
    ///
    /// 与 `unescapeIfNeeded` 的分工：那个是格式化前的顺手清理，**只有还原后确实能解析**
    /// 才动手（否则正常 JSON 里的 `\n` 会被误伤）；这个按用户意图执行，
    /// 哪怕还原完不是合法 JSON 也照做——比如只是想读日志里被转义的一段文本。
    static func unescapeForced(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("\\") else { return text }
        // 整段是一个 JSON 字符串字面量（`"{\"a\":1}"`）：先剥掉外层引号，还原出来才是 JSON。
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
            let unescaped = unescape(inner)
            if isValid(unescaped) { return unescaped }
        }
        return unescape(trimmed)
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

    /// 折叠后的渲染版式：显示行、行号映射、每行的折叠状态。
    ///
    /// 折叠不是就地删除字符，而是「重建一份显示文本」——所以折叠态一律只读。
    /// 行号栏要靠 `rawLines` / `foldStates` 知道哪一行有三角、点了切哪一块。
    struct FoldLayout {
        /// 显示文本按行切开
        let lines: [String]
        /// 显示行索引（0-based）→ 是否已折叠。只有可折叠的行才有键。
        let foldStates: [Int: Bool]
        /// 显示行索引 → 原文行号（0-based）。占位行归所属块的起始行。
        let rawLines: [Int]
        /// 被省略的总行数（嵌套块不重复计入）。
        let hiddenLineCount: Int

        var text: String { lines.joined(separator: "\n") }

        static let empty = FoldLayout(lines: [], foldStates: [:], rawLines: [], hiddenLineCount: 0)
    }

    /// 找出格式化文本里所有「跨 3 行以上」的 `{}` / `[]` 块。
    /// 只跨一两行的块折叠后几乎省不下空间，反而增加跳转噪音，直接不列出。
    /// 这也天然保证「只有 `{` / `[` 所在的行才可能出现折叠三角」。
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

    /// 按「已折叠块的起始行号」生成渲染版式。
    static func layout(_ text: String, collapsedStarts: Set<Int>) -> FoldLayout {
        layout(text, blocks: foldBlocks(text), collapsedStarts: collapsedStarts)
    }

    /// 同上，块已算好时直接传入，省一次全量扫描。
    static func layout(
        _ text: String,
        blocks: [FoldBlock],
        collapsedStarts: Set<Int>
    ) -> FoldLayout {
        guard !text.isEmpty else { return .empty }
        let lines = text.components(separatedBy: "\n")

        // 起点行 → 块。同一行不可能有两个开括号（格式化后一行的第一个括号就是块首）。
        var blockByStart: [Int: FoldBlock] = [:]
        for block in blocks where block.startLine < lines.count && block.endLine < lines.count {
            blockByStart[block.startLine] = block
        }

        var outLines: [String] = []
        var rawLines: [Int] = []
        var foldStates: [Int: Bool] = [:]
        var hidden = 0

        outLines.reserveCapacity(lines.count)
        rawLines.reserveCapacity(lines.count)

        var index = 0
        while index < lines.count {
            outLines.append(lines[index])
            rawLines.append(index)

            if let block = blockByStart[index] {
                let displayIndex = outLines.count - 1
                if collapsedStarts.contains(index) {
                    foldStates[displayIndex] = true
                    // 占位行缩进比块首多一级，视觉上表明「这里藏着东西」
                    outLines.append(leadingSpaces(lines[index]) + "  …")
                    rawLines.append(index)
                    hidden += block.endLine - index - 1
                    index = block.endLine + 1
                    continue
                }
                foldStates[displayIndex] = false
            }
            index += 1
        }

        return FoldLayout(
            lines: outLines,
            foldStates: foldStates,
            rawLines: rawLines,
            hiddenLineCount: hidden
        )
    }

    private static func leadingSpaces(_ line: String) -> String {
        String(line.prefix { $0 == " " })
    }
}
