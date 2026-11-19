import Foundation

/// 编解码的纯函数层：不碰 UI、不碰剪贴板，便于单独验证。
///
/// 四组能力：URL、Base64、Unicode 转义、JWT 解码。
/// 四个方向的共同约定：**出错就抛，不返回半成品** —— 半成品粘回去比报错更难查。
enum CodecEngine {

    // MARK: - URL

    /// RFC 3986 的 unreserved。组件编码时只有这些字符原样保留。
    private static let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    /// 整串编码时保留的保留字符：URL 的结构符号必须留着，否则 `://` 会被编码掉。
    private static let reserved = ":/?#[]@!$&'()*+,;="

    /// URL 编码。
    ///
    /// - `component == true`：按组件编码，`/`、`:`、`?`、`&` 一律转义 —— 编码一个查询参数值用这个。
    /// - `component == false`：保留 `:/?#[]@!$&'()*+,;=`，只转义空格与非法字符 —— 编码整条 URL 用这个。
    /// - `plusForSpace`：`空格 → +`（`application/x-www-form-urlencoded` 的老规矩）。
    static func urlEncode(_ text: String, component: Bool, plusForSpace: Bool) -> String {
        let allowed = CharacterSet(charactersIn: component ? unreserved : unreserved + reserved)
        let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        guard plusForSpace else { return encoded }
        return encoded.replacingOccurrences(of: "%20", with: "+")
    }

    static func urlDecode(_ text: String, plusAsSpace: Bool) throws -> String {
        let prepared = plusAsSpace ? text.replacingOccurrences(of: "+", with: " ") : text

        // 先自己扫一遍找非法转义：`removingPercentEncoding` 失败时只说 nil，
        // 报不出"第几个字符坏了"，而这类输入几乎都是手动拼出来的，位置很重要。
        let scalars = Array(prepared.unicodeScalars)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "%" {
                guard index + 2 < scalars.count,
                      isHexDigit(scalars[index + 1]),
                      isHexDigit(scalars[index + 2]) else {
                    throw CodecError.invalidPercentEscape(index)
                }
                index += 3
            } else {
                index += 1
            }
        }

        guard let decoded = prepared.removingPercentEncoding else {
            throw CodecError.invalidPercentEscape(0)
        }
        return decoded
    }

    private static func isHexDigit(_ scalar: Unicode.Scalar) -> Bool {
        (48...57).contains(scalar.value)
            || (65...70).contains(scalar.value)
            || (97...102).contains(scalar.value)
    }

    // MARK: - Base64

    static func base64Encode(_ text: String, urlSafe: Bool, wrapAt76: Bool) -> String {
        var encoded = Data(text.utf8).base64EncodedString()
        if urlSafe {
            encoded = encoded
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        guard wrapAt76, encoded.count > 76 else { return encoded }

        var lines: [String] = []
        var cursor = encoded.startIndex
        while cursor < encoded.endIndex {
            let end = encoded.index(cursor, offsetBy: 76, limitedBy: encoded.endIndex) ?? encoded.endIndex
            lines.append(String(encoded[cursor..<end]))
            cursor = end
        }
        return lines.joined(separator: "\n")
    }

    /// 容错解码：剥 `data:` 前缀、丢空白、`-`,`_` 还原、补 `=`。
    ///
    /// 这四项不是"宽容一点更好"：从浏览器 devtools、日志、SQL 客户端里抠出来的
    /// Base64 几乎都带换行；URL-safe 变体在 JWT / 分享链接里也随处可见。
    static func base64Decode(_ text: String) throws -> String {
        let cleaned = try sanitizeBase64(text)
        guard let data = Data(base64Encoded: cleaned) else {
            throw CodecError.notBase64
        }
        guard let string = String(data: data, encoding: .utf8) else {
            throw CodecError.notUTF8
        }
        return string
    }

    /// 清洗 + 补齐，返回可直接喂 `Data(base64Encoded:)` 的串。JWT 段也走这里。
    static func sanitizeBase64(_ text: String) throws -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // data URI：`data:image/png;base64,xxxx`
        if body.lowercased().hasPrefix("data:"), let comma = body.firstIndex(of: ",") {
            body = String(body[body.index(after: comma)...])
        }

        var cleaned = ""
        cleaned.reserveCapacity(body.count)
        for character in body {
            switch character {
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/":
                cleaned.append(character)
            case "-":
                cleaned.append("+")
            case "_":
                cleaned.append("/")
            case "=":
                // 填充位后面再来什么都不合法，直接丢掉避免 `==` 叠成 `====`。
                continue
            default:
                // 换行、空格、引号、JSON 包裹的 `"` 一律丢。
                continue
            }
        }

        guard !cleaned.isEmpty else { throw CodecError.notBase64 }

        let remainder = cleaned.count % 4
        switch remainder {
        case 0: break
        case 1: throw CodecError.notBase64
        case 2: cleaned += "=="
        default: cleaned += "="
        }
        return cleaned
    }

    // MARK: - Unicode

    enum UnicodeStyle: String, CaseIterable, Identifiable, Sendable {
        /// `\u4E2D` / `\uD83D\uDE80` —— 与 `JSON.stringify` 一致。
        case js
        /// `\u{4E2D}` —— Swift 字符串字面量。
        case swift
        /// `&#x4E2D;` —— HTML 实体。
        case html

        var id: String { rawValue }

        var title: String {
            switch self {
            case .js: "\\uXXXX"
            case .swift: "\\u{…}"
            case .html: "HTML"
            }
        }
    }

    /// 转义成 `\uXXXX` / `\u{…}` / HTML 实体。
    ///
    /// `surrogatePairs` 只对 `.js` 且内容超出 BMP（如 emoji）时起作用：
    /// `🚀` → `\uD83D\uDE80`（开着）或 `\u{1F680}`（关着）。
    /// 前者才能被老式 JSON 解析器与 JS 源码直接消化。
    static func unicodeEncode(
        _ text: String,
        style: UnicodeStyle,
        uppercase: Bool,
        onlyNonASCII: Bool,
        surrogatePairs: Bool
    ) -> String {
        // 按 UTF-16 码元走：代理对是两个码元，长度与 JS 的 `\uXXXX` 串天然对齐。
        if style == .js, surrogatePairs {
            var output = ""
            output.reserveCapacity(text.utf16.count * 6)
            for unit in text.utf16 {
                if onlyNonASCII, (0x20...0x7E).contains(unit), let scalar = UnicodeScalar(unit) {
                    output.append(Character(scalar))
                } else {
                    output += "\\u" + hex(unit, width: 4, uppercase: uppercase)
                }
            }
            return output
        }

        var output = ""
        for scalar in text.unicodeScalars {
            if onlyNonASCII, (0x20...0x7E).contains(scalar.value) {
                output.append(Character(scalar))
                continue
            }
            switch style {
            case .js, .swift:
                output += "\\u{" + hex(scalar.value, uppercase: uppercase) + "}"
            case .html:
                output += "&#x" + hex(scalar.value, uppercase: uppercase) + ";"
            }
        }
        return output
    }

    /// 还原 `\uXXXX`（含代理对）、`\u{…}`、`&#x…;` / `&#…;`。
    ///
    /// 三种形式混在一段文本里也能解 —— 从日志里拼凑出来的串经常是这样。
    static func unicodeDecode(_ text: String) throws -> String {
        var units: [UInt16] = []
        units.reserveCapacity(text.utf16.count)

        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]

            if character == "\\", let (value, next) = try parseBackslashEscape(text, from: index) {
                units.append(contentsOf: utf16Units(of: value))
                index = next
                continue
            }

            if character == "&", let (value, next) = parseEntity(text, from: index) {
                units.append(contentsOf: utf16Units(of: value))
                index = next
                continue
            }

            units.append(contentsOf: String(character).utf16)
            index = text.index(after: index)
        }

        return String(decoding: units, as: UTF16.self)
    }

    /// `\uXXXX` 或 `\u{XXXXX}`。不是这两种就返回 nil（交回调用方原样输出）。
    private static func parseBackslashEscape(
        _ text: String,
        from index: String.Index
    ) throws -> (UInt32, String.Index)? {
        let uIndex = text.index(after: index)
        guard uIndex < text.endIndex, text[uIndex] == "u" else { return nil }
        let after = text.index(after: uIndex)

        if after < text.endIndex, text[after] == "{" {
            guard let close = text[after...].firstIndex(of: "}") else {
                throw CodecError.invalidUnicodeEscape("\\u{ 没有闭合的 }")
            }
            let hexPart = String(text[text.index(after: after)..<close])
            guard let value = UInt32(hexPart, radix: 16) else {
                throw CodecError.invalidUnicodeEscape("\\u{\(hexPart)} 不是十六进制")
            }
            return (value, text.index(after: close))
        }

        guard let end = text.index(after, offsetBy: 4, limitedBy: text.endIndex) else {
            throw CodecError.invalidUnicodeEscape("\\u 后面不足 4 位")
        }
        let hexPart = String(text[after..<end])
        guard let value = UInt32(hexPart, radix: 16) else {
            throw CodecError.invalidUnicodeEscape("\\u\(hexPart) 不是十六进制")
        }
        return (value, end)
    }

    /// `&#x1F680;` 或 `&#128640;`。
    private static func parseEntity(
        _ text: String,
        from index: String.Index
    ) -> (UInt32, String.Index)? {
        let hash = text.index(after: index)
        guard hash < text.endIndex, text[hash] == "#" else { return nil }
        let body = text.index(after: hash)

        var cursor = body
        var radix = 10
        if cursor < text.endIndex, text[cursor] == "x" || text[cursor] == "X" {
            radix = 16
            cursor = text.index(after: cursor)
        }

        let digitsStart = cursor
        while cursor < text.endIndex, text[cursor].isHexDigit || (radix == 10 && text[cursor].isNumber) {
            cursor = text.index(after: cursor)
        }
        guard cursor > digitsStart, cursor < text.endIndex, text[cursor] == ";" else { return nil }

        let digits = String(text[digitsStart..<cursor])
        guard let value = UInt32(digits, radix: radix) else { return nil }
        return (value, text.index(after: cursor))
    }

    /// 码点 → UTF-16 码元。超出 BMP 的会自动折成代理对。
    ///
    /// `\uXXXX` 里的 XXXX 本来就是**码元**，不是码点 —— JS 里 `\ud83d\ude00` 是两个
    /// 合法的代理码元。以前这里一律先过 `UnicodeScalar`，而代理区（D800–DFFF）
    /// 不是合法标量，`UnicodeScalar(0xD83D)` 直接返回 nil，于是整对代理被解成
    /// 两个 U+FFFD。凡是 emoji 都踩这个坑，所以 BMP 区间必须原样返回。
    private static func utf16Units(of value: UInt32) -> [UInt16] {
        if value <= 0xFFFF { return [UInt16(value)] }
        guard let scalar = UnicodeScalar(value) else { return [0xFFFD] }
        return Array(String(scalar).utf16)
    }

    private static func hex(_ value: UInt32, width: Int = 0, uppercase: Bool) -> String {
        var text = String(value, radix: 16, uppercase: uppercase)
        while text.count < width { text = "0" + text }
        return text
    }

    private static func hex(_ value: UInt16, width: Int = 0, uppercase: Bool) -> String {
        hex(UInt32(value), width: width, uppercase: uppercase)
    }

    // MARK: - JWT

    struct JWTDecoded {
        var header: String
        var payload: String
        var signature: String
        var headerFieldCount: Int
        var payloadFieldCount: Int
        var algorithm: String?
        var issuedAt: Date?
        var expiresAt: Date?
        var notBefore: Date?
    }

    /// 只解码、**不验签**。
    ///
    /// 这件事必须在界面上说清楚：签名段原样展示，不做任何处理。
    /// "能解开" 只说明它是合法 Base64URL，不代表 token 有效。
    static func decodeJWT(_ token: String) throws -> JWTDecoded {
        var body = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.lowercased().hasPrefix("bearer ") {
            body = String(body.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 有些地方会把 token 连引号一起复制过来
        if body.hasPrefix("\""), body.hasSuffix("\""), body.count > 2 {
            body = String(body.dropFirst().dropLast())
        }

        let segments = body.components(separatedBy: ".")
        guard segments.count == 3 else {
            throw CodecError.jwtSegmentCount(segments.count)
        }

        let headerData = try jsonSegment(segments[0], name: "header")
        let payloadData = try jsonSegment(segments[1], name: "payload")

        let headerObject = try object(headerData, name: "header")
        let payloadObject = try object(payloadData, name: "payload")

        return JWTDecoded(
            header: try prettyPrinted(headerData),
            payload: try prettyPrinted(payloadData),
            signature: segments[2],
            headerFieldCount: headerObject.count,
            payloadFieldCount: payloadObject.count,
            algorithm: headerObject["alg"] as? String,
            issuedAt: date(payloadObject["iat"]),
            expiresAt: date(payloadObject["exp"]),
            notBefore: date(payloadObject["nbf"])
        )
    }

    private static func jsonSegment(_ segment: String, name: String) throws -> Data {
        let cleaned = try sanitizeBase64(segment)
        guard let data = Data(base64Encoded: cleaned) else {
            throw CodecError.jwtInvalidSegment(name)
        }
        return data
    }

    private static func object(_ data: Data, name: String) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodecError.jwtInvalidSegment(name)
        }
        return object
    }

    private static func prettyPrinted(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
              ),
              let text = String(data: pretty, encoding: .utf8) else {
            throw CodecError.jwtInvalidSegment("json")
        }
        return tightenColons(text)
    }

    /// `JSONSerialization` 的 prettyPrinted 输出是 `"alg" : "HS256"` —— 冒号前多一个空格。
    /// 这不是 JSON 的惯例写法，粘到别处会显得像手抖；所以显示前收掉。
    ///
    /// 逐行只认**行首就是键**的那种冒号（键必然以未转义引号开头）。
    /// 不做全局字符串替换：值里出现 `" : "` 的会被误伤。
    private static func tightenColons(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                var characters = Array(line)
                var index = 0
                while index < characters.count, characters[index] == " " || characters[index] == "\t" {
                    index += 1
                }
                guard index < characters.count, characters[index] == "\"" else { return String(line) }
                index += 1
                // 找到这个键的闭合引号，跳过 `\"` 这类转义。
                while index < characters.count {
                    if characters[index] == "\\" {
                        index += 2
                        continue
                    }
                    if characters[index] == "\"" { break }
                    index += 1
                }
                guard index + 2 < characters.count,
                      characters[index] == "\"",
                      characters[index + 1] == " ",
                      characters[index + 2] == ":"
                else { return String(line) }
                characters.remove(at: index + 1)
                return String(characters)
            }
            .joined(separator: "\n")
    }

    /// `iat` / `exp` / `nbf` 是秒级时间戳。个别实现会发字符串，一并认。
    private static func date(_ value: Any?) -> Date? {
        if let number = value as? Double { return Date(timeIntervalSince1970: number) }
        if let number = value as? Int { return Date(timeIntervalSince1970: Double(number)) }
        if let text = value as? String, let number = Double(text) {
            return Date(timeIntervalSince1970: number)
        }
        return nil
    }
}

// MARK: - 错误

enum CodecError: LocalizedError {
    case invalidPercentEscape(Int)
    case notBase64
    case notUTF8
    case invalidUnicodeEscape(String)
    case jwtSegmentCount(Int)
    case jwtInvalidSegment(String)

    var errorDescription: String? {
        switch self {
        case .invalidPercentEscape(let index):
            "第 \(index + 1) 个字符处的 % 转义不完整（需要 % 后跟两位十六进制）"
        case .notBase64:
            "不是合法的 Base64（去掉空白后长度或字符集不匹配）"
        case .notUTF8:
            "解码结果不是 UTF-8 文本 —— 这是二进制数据，用「图片工具」还原"
        case .invalidUnicodeEscape(let detail):
            "Unicode 转义有误：\(detail)"
        case .jwtSegmentCount(let count):
            "JWT 应该由 3 段组成（header.payload.signature），当前是 \(count) 段"
        case .jwtInvalidSegment(let name):
            "JWT 的 \(name) 段解不出 JSON —— 可能不是 Base64URL，或 token 被截断"
        }
    }
}
