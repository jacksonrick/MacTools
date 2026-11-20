import Foundation

/// 有序 JSON 树。
///
/// 为什么不用 `JSONSerialization`：它把对象解析成 `NSDictionary`，键顺序按哈希重排，
/// 生成出来的类字段顺序每次都不一样；数字还会统一成 `NSNumber`，`1.50` / `1e3` 这种写法
/// 要么丢精度要么被改写。这里只解析、不序列化，键序与数字字面量都照原文留着。
///
/// 与 `JSONFormatter` 的分工：那边的格式化是**字符扫描**（保证格式幂等、保留原始排版习惯），
/// 这边的解析只服务于「生成代码」，需要的是结构、键序和类型推断。
indirect enum JSONNode {
    case object([(key: String, value: JSONNode)])
    case array([JSONNode])
    case string(String)
    case number(String)
    case bool(Bool)
    case null
}

extension JSONNode: Equatable {
    static func == (lhs: JSONNode, rhs: JSONNode) -> Bool {
        switch (lhs, rhs) {
        case let (.object(a), .object(b)):
            guard a.count == b.count else { return false }
            for (left, right) in zip(a, b) where left.key != right.key || left.value != right.value {
                return false
            }
            return true
        case let (.array(a), .array(b)):
            return a == b
        case let (.string(a), .string(b)):
            return a == b
        case let (.number(a), .number(b)):
            return a == b
        case let (.bool(a), .bool(b)):
            return a == b
        case (.null, .null):
            return true
        default:
            return false
        }
    }
}

/// 递归下降解析器：只认标准 JSON，报错带行列，够定位。
struct JSONNodeParser {

    struct ParseError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let chars: [Character]
    private var index = 0

    private init(_ text: String) {
        chars = Array(text)
    }

    static func parse(_ text: String) throws -> JSONNode {
        var parser = JSONNodeParser(text)
        return try parser.run()
    }

    private mutating func run() throws -> JSONNode {
        skipWhitespace()
        let node = try parseValue()
        skipWhitespace()
        guard index >= chars.count else {
            throw error("结尾有多余内容")
        }
        return node
    }

    // MARK: - 值

    private mutating func parseValue() throws -> JSONNode {
        guard index < chars.count else { throw error("内容不完整") }
        switch chars[index] {
        case "{": return try parseObject()
        case "[": return try parseArray()
        case "\"": return .string(try parseString())
        case "t": try expect("true"); return .bool(true)
        case "f": try expect("false"); return .bool(false)
        case "n": try expect("null"); return .null
        default:
            if chars[index] == "-" || chars[index].isNumber {
                return .number(try parseNumber())
            }
            throw error("无法识别的字符「\(chars[index])」")
        }
    }

    private mutating func parseObject() throws -> JSONNode {
        index += 1
        skipWhitespace()
        var members: [(String, JSONNode)] = []
        if index < chars.count, chars[index] == "}" {
            index += 1
            return .object(members)
        }
        while true {
            skipWhitespace()
            guard index < chars.count, chars[index] == "\"" else {
                throw error("对象的键必须是字符串")
            }
            let key = try parseString()
            skipWhitespace()
            guard index < chars.count, chars[index] == ":" else {
                throw error("键「\(key)」后面缺少 :")
            }
            index += 1
            skipWhitespace()
            let value = try parseValue()
            members.append((key, value))
            skipWhitespace()
            guard index < chars.count else { throw error("对象没有闭合") }
            if chars[index] == "," {
                index += 1
                continue
            }
            if chars[index] == "}" {
                index += 1
                return .object(members)
            }
            throw error("对象里期待 , 或 }")
        }
    }

    private mutating func parseArray() throws -> JSONNode {
        index += 1
        skipWhitespace()
        var items: [JSONNode] = []
        if index < chars.count, chars[index] == "]" {
            index += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            items.append(try parseValue())
            skipWhitespace()
            guard index < chars.count else { throw error("数组没有闭合") }
            if chars[index] == "," {
                index += 1
                continue
            }
            if chars[index] == "]" {
                index += 1
                return .array(items)
            }
            throw error("数组里期待 , 或 ]")
        }
    }

    private mutating func parseString() throws -> String {
        index += 1   // 开引号
        var out = ""
        while index < chars.count {
            let character = chars[index]
            if character == "\"" {
                index += 1
                return out
            }
            guard character == "\\" else {
                out.append(character)
                index += 1
                continue
            }
            index += 1
            guard index < chars.count else { break }
            let escape = chars[index]
            index += 1
            switch escape {
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            case "/": out.append("/")
            case "b": out.append("\u{08}")
            case "f": out.append("\u{0C}")
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "u":
                guard let scalar = try readUnicodeEscape() else {
                    throw error("\\u 转义不完整")
                }
                out.unicodeScalars.append(scalar)
            default:
                throw error("无法识别的转义 \\\(escape)")
            }
        }
        throw error("字符串没有闭合")
    }

    /// 读 `\uXXXX`；遇到 UTF-16 代理对时把紧随的 `\uYYYY` 一起吃掉。
    /// 进入时 `index` 已越过 `\u` 的 `u`。
    private mutating func readUnicodeEscape() throws -> Unicode.Scalar? {
        guard let first = readHex4() else { return nil }
        if (0xD800...0xDBFF).contains(first) {
            guard index + 1 < chars.count, chars[index] == "\\", chars[index + 1] == "u" else {
                return nil
            }
            index += 2
            guard let second = readHex4(), (0xDC00...0xDFFF).contains(second) else { return nil }
            let combined = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
            return Unicode.Scalar(combined)
        }
        return Unicode.Scalar(first)
    }

    private mutating func readHex4() -> UInt32? {
        guard index + 4 <= chars.count else { return nil }
        var value: UInt32 = 0
        for offset in 0..<4 {
            guard let digit = hexValue(chars[index + offset]) else { return nil }
            value = value * 16 + digit
        }
        index += 4
        return value
    }

    private func hexValue(_ character: Character) -> UInt32? {
        guard character.isHexDigit, let ascii = character.asciiValue else { return nil }
        switch ascii {
        case 0x30...0x39: return UInt32(ascii - 0x30)
        case 0x61...0x66: return UInt32(ascii - 0x61 + 10)
        case 0x41...0x46: return UInt32(ascii - 0x41 + 10)
        default: return nil
        }
    }

    private mutating func parseNumber() throws -> String {
        var raw = ""
        while index < chars.count, isNumberCharacter(chars[index]) {
            raw.append(chars[index])
            index += 1
        }
        guard !raw.isEmpty, raw != "-" else { throw error("数字格式有误") }
        return raw
    }

    private func isNumberCharacter(_ character: Character) -> Bool {
        character.isNumber || character == "-" || character == "+"
            || character == "." || character == "e" || character == "E"
    }

    // MARK: - 工具

    private mutating func expect(_ word: String) throws {
        for character in word {
            guard index < chars.count, chars[index] == character else {
                throw error("期待 \(word)")
            }
            index += 1
        }
    }

    private mutating func skipWhitespace() {
        while index < chars.count, chars[index].isWhitespace {
            index += 1
        }
    }

    /// 报错带上行列：几千行的接口响应里，「第几行」比「哪里错了」更好用。
    private func error(_ message: String) -> ParseError {
        var line = 1
        var column = 1
        var cursor = 0
        while cursor < min(index, chars.count) {
            if chars[cursor] == "\n" {
                line += 1
                column = 1
            } else {
                column += 1
            }
            cursor += 1
        }
        return ParseError(message: "第 \(line) 行第 \(column) 列：\(message)")
    }
}

/// 结构统计：右栏顶部那行「N 个对象 · M 个字段 · 深度 D」。
struct JSONNodeStats: Equatable {
    var objects = 0
    var arrays = 0
    var fields = 0
    var depth = 0

    var isEmpty: Bool { objects == 0 && arrays == 0 && fields == 0 }

    /// 「3 对象 · 12 字段 · 深度 4」，空结构返回 nil。
    var summary: String? {
        guard !isEmpty else { return nil }
        var parts: [String] = []
        if objects > 0 { parts.append("\(objects) 对象") }
        if fields > 0 { parts.append("\(fields) 字段") }
        if arrays > 0 { parts.append("\(arrays) 数组") }
        parts.append("深度 \(depth)")
        return parts.joined(separator: " · ")
    }
}

// MARK: - 代码生成

enum JSONCodeGenerator {

    enum Language: String, CaseIterable, Identifiable, Sendable {
        case java
        case python

        var id: String { rawValue }

        var title: String {
            switch self {
            case .java: "Java"
            case .python: "Python"
            }
        }
    }

    static func parse(_ text: String) throws -> JSONNode {
        try JSONNodeParser.parse(text)
    }

    /// 两个节点是不是「同一个形状」：键名、嵌套结构、值的类型一致，**值本身不比**。
    ///
    /// 数组元素判定必须用这个而不是 `==`：`[{ "sku": "A-1" }, { "sku": "B-2" }]`
    /// 的值并不相等，但它们是同一个类；用值相等去判会把所有对象数组退化成 `List<Object>`。
    static func sameShape(_ lhs: JSONNode, _ rhs: JSONNode) -> Bool {
        switch (lhs, rhs) {
        case let (.object(a), .object(b)):
            guard a.count == b.count else { return false }
            for (left, right) in zip(a, b) {
                if left.key != right.key { return false }
                if !sameShape(left.value, right.value) { return false }
            }
            return true
        case let (.array(a), .array(b)):
            guard let firstA = a.first, let firstB = b.first else {
                return a.isEmpty && b.isEmpty
            }
            return sameShape(firstA, firstB)
        case (.string, .string), (.bool, .bool), (.null, .null), (.number, .number):
            return true
        default:
            return false
        }
    }

    static func stats(_ node: JSONNode) -> JSONNodeStats {
        var result = JSONNodeStats()
        walk(node, depth: 1, into: &result)
        return result
    }

    private static func walk(_ node: JSONNode, depth: Int, into stats: inout JSONNodeStats) {
        stats.depth = max(stats.depth, depth)
        switch node {
        case .object(let members):
            stats.objects += 1
            stats.fields += members.count
            for member in members {
                walk(member.value, depth: depth + 1, into: &stats)
            }
        case .array(let items):
            stats.arrays += 1
            for item in items {
                walk(item, depth: depth + 1, into: &stats)
            }
        default:
            break
        }
    }

    static func java(_ node: JSONNode, rootName: String, getters: Bool) -> String {
        JavaGenerator(getters: getters).generate(node, rootName: rootName)
    }

    static func python(_ node: JSONNode, rootName: String) -> String {
        PythonGenerator().generate(node, rootName: rootName)
    }
}

// MARK: - 命名

/// 键名 → 各类标识符。三个语言的规则写在一处，避免生成结果风格漂移。
private enum Identifier {

    static let javaKeywords: Set<String> = [
        "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class",
        "const", "continue", "default", "do", "double", "else", "enum", "extends", "final",
        "finally", "float", "for", "goto", "if", "implements", "import", "instanceof", "int",
        "interface", "long", "native", "new", "package", "private", "protected", "public",
        "return", "short", "static", "strictfp", "super", "switch", "synchronized", "this",
        "throw", "throws", "transient", "try", "void", "volatile", "while", "true", "false",
        "null", "record", "var", "yield",
    ]

    /// 只收真正的关键字。`id` / `list` / `type` 这些是内建函数，当字段名合法
    /// （同名只是遮蔽了内建，不报错），把它们改写成 `id_` 反而和原 JSON 对不上。
    static let pythonKeywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
        "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
        "return", "try", "while", "with", "yield", "match", "case",
    ]

    /// 按非字母数字切开，丢掉空段。
    private static func words(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for character in raw {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// 再按大小写切一刀（`userName` → `user` `Name`），全大写词保持整体（`ID` 不拆成 `i` `d`）。
    private static func camelParts(_ token: String) -> [String] {
        if token.allSatisfy({ $0.isUppercase || $0.isNumber }) {
            return [token.lowercased()]
        }
        var parts: [String] = []
        var current = ""
        for character in token {
            if character.isUppercase, !current.isEmpty {
                parts.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    private static func capitalized(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + word.dropFirst()
    }

    /// `user_name` / `user-name` / `UserName` → `userName`
    static func lowerCamel(_ raw: String) -> String {
        let tokens = words(raw).flatMap(camelParts)
        guard let first = tokens.first else { return "field" }
        let head = first.lowercased()
        return tokens.dropFirst().reduce(head) { $0 + capitalized($1) }
    }

    /// `user_name` → `UserName`
    static func upperCamel(_ raw: String) -> String {
        let name = lowerCamel(raw)
        return capitalized(name)
    }

    /// `userName` → `user_name`
    static func snake(_ raw: String) -> String {
        let tokens = words(raw).flatMap(camelParts)
        guard !tokens.isEmpty else { return "field" }
        return tokens.map { $0.lowercased() }.joined(separator: "_")
    }

    /// 标识符不能以数字开头，也不能为空。
    static func legal(_ name: String) -> String {
        guard let first = name.first else { return "field" }
        return first.isNumber ? "_" + name : name
    }

    static func javaField(_ raw: String) -> String {
        var name = legal(lowerCamel(raw))
        if javaKeywords.contains(name) { name += "_" }
        return name
    }

    static func javaClass(_ raw: String) -> String {
        let name = legal(upperCamel(raw))
        return name.isEmpty ? "Root" : name
    }

    static func pythonField(_ raw: String) -> String {
        var name = legal(snake(raw))
        if pythonKeywords.contains(name) { name += "_" }
        return name
    }

    static func pythonClass(_ raw: String) -> String {
        legal(upperCamel(raw))
    }

    /// `items` → `item`、`categories` → `category`。够用就好，不追求覆盖所有不规则复数。
    static func singular(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasSuffix("ies"), raw.count > 3 {
            return String(raw.dropLast(3)) + "y"
        }
        if lower.hasSuffix("ses"), raw.count > 3 {
            return String(raw.dropLast(2))
        }
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), raw.count > 1 {
            return String(raw.dropLast())
        }
        return raw
    }
}

// MARK: - Java

/// JSON → Java POJO。嵌套对象生成 `public static class`，数组生成 `List<T>`。
private final class JavaGenerator {

    private let useGetters: Bool
    private var usesList = false

    init(getters: Bool) {
        useGetters = getters
    }

    func generate(_ root: JSONNode, rootName: String) -> String {
        var header: [String] = []
        var body = ""

        switch root {
        case .object:
            body = classText(name: Identifier.javaClass(rootName), node: root, depth: 0, isNested: false)
        case .array(let items):
            if let first = items.first, case .object = first {
                let name = Identifier.javaClass(Identifier.singular(rootName))
                header.append("// 顶层是数组，元素类型：List<\(name)>")
                body = classText(name: name, node: first, depth: 0, isNested: false)
            } else {
                usesList = true
                header.append("// 顶层是数组，元素类型：List<Object>（元素不是统一的对象结构）")
            }
        default:
            header.append("// 顶层是单个值，没有可生成的类")
        }

        var out = "// Generated by MacTools · JSON → Java\n"
        if usesList {
            out += "import java.util.List;\n"
        }
        if !header.isEmpty {
            out += "\n" + header.joined(separator: "\n") + "\n"
        }
        if !body.isEmpty {
            out += "\n" + body
        }
        return out
    }

    private func indent(_ depth: Int) -> String {
        String(repeating: "    ", count: depth)
    }

    /// 类文本 = 字段 + 存取器 + 嵌套类。
    ///
    /// 字段类型只推断一次并存下来：`typeName` 会「顺手」把嵌套对象登记进 `children`，
    /// 为了生成存取器再推断一遍就会生成两份同名类（后一份还会把前一份顶掉）。
    private func classText(name: String, node: JSONNode, depth: Int, isNested: Bool) -> String {
        guard case .object(let members) = node else { return "" }

        var children: [(String, JSONNode)] = []
        var used: Set<String> = []
        var fields: [(type: String, name: String, origin: String?)] = []

        for member in members {
            let type = typeName(member.value, hint: member.key, children: &children)
            var field = Identifier.javaField(member.key)
            var counter = 2
            while used.contains(field) {
                field = Identifier.javaField(member.key) + "\(counter)"
                counter += 1
            }
            used.insert(field)
            // 字段名被改写过（`user-name` → `userName`）时留一行出处，方便对回原字段。
            fields.append((type, field, field == member.key ? nil : member.key))
        }

        var out = "\(indent(depth))public \(isNested ? "static " : "")class \(name) {\n"
        if fields.isEmpty {
            out += "\(indent(depth + 1))// 空对象\n"
        } else {
            for field in fields {
                out += "\(indent(depth + 1))private \(field.type) \(field.name);"
                if let origin = field.origin { out += "    // \"\(origin)\"" }
                out += "\n"
            }
        }

        if useGetters, !fields.isEmpty {
            // 存取器写成多行标准样式。单行 `public void setX(T x) { ... }` 七十多个字符，
            // 在 1120 宽窗口的半栏里正好会折行——代码视图一折行，行号就和逻辑行对不上了。
            for field in fields {
                let cap = Identifier.upperCamel(field.name)
                out += "\n"
                out += "\(indent(depth + 1))public \(field.type) get\(cap)() {\n"
                out += "\(indent(depth + 2))return \(field.name);\n"
                out += "\(indent(depth + 1))}\n"
                out += "\n"
                out += "\(indent(depth + 1))public void set\(cap)(\(field.type) \(field.name)) {\n"
                out += "\(indent(depth + 2))this.\(field.name) = \(field.name);\n"
                out += "\(indent(depth + 1))}\n"
            }
        }

        for child in children {
            out += "\n" + classText(name: child.0, node: child.1, depth: depth + 1, isNested: true)
        }
        out += "\(indent(depth))}\n"
        return out
    }

    // MARK: 类型

    private func typeName(
        _ node: JSONNode,
        hint: String,
        children: inout [(String, JSONNode)]
    ) -> String {
        switch node {
        case .string:
            return "String"
        case .number(let raw):
            return numberType(raw)
        case .bool:
            return "Boolean"
        case .null:
            return "Object"
        case .object:
            let name = uniqueClassName(Identifier.javaClass(hint), children: children)
            children.append((name, node))
            return name
        case .array(let items):
            usesList = true
            guard let first = items.first else { return "List<Object>" }
            switch first {
            case .object:
                guard items.allSatisfy({ JSONCodeGenerator.sameShape($0, first) }) else { return "List<Object>" }
                let name = uniqueClassName(Identifier.javaClass(Identifier.singular(hint)), children: children)
                children.append((name, first))
                return "List<\(name)>"
            case .number:
                guard items.allSatisfy({ if case .number = $0 { return true } else { return false } }) else {
                    return "List<Object>"
                }
                let floating = items.contains {
                    if case .number(let raw) = $0 { return isFloating(raw) }
                    return false
                }
                if floating { return "List<Double>" }
                return "List<\(integerType(items))>"
            case .string:
                let uniform = items.allSatisfy { if case .string = $0 { return true } else { return false } }
                return uniform ? "List<String>" : "List<Object>"
            case .bool:
                let uniform = items.allSatisfy { if case .bool = $0 { return true } else { return false } }
                return uniform ? "List<Boolean>" : "List<Object>"
            case .array, .null:
                return "List<Object>"
            }
        }
    }

    private func numberType(_ raw: String) -> String {
        if isFloating(raw) { return "Double" }
        if let value = Int(raw), value >= Int32.min, value <= Int32.max { return "Integer" }
        return "Long"
    }

    private func integerType(_ items: [JSONNode]) -> String {
        for item in items {
            guard case .number(let raw) = item else { continue }
            if let value = Int(raw), value < Int32.min || value > Int32.max {
                return "Long"
            }
        }
        return "Integer"
    }

    private func isFloating(_ raw: String) -> Bool {
        raw.contains(".") || raw.contains("e") || raw.contains("E")
    }

    /// 同一个类里不能出现两个同名嵌套类；与字段名的冲突交给 Java 自己解决（不同命名空间）。
    private func uniqueClassName(_ base: String, children: [(String, JSONNode)]) -> String {
        var name = base
        var counter = 2
        while children.contains(where: { $0.0 == name }) {
            name = base + "\(counter)"
            counter += 1
        }
        return name
    }
}

// MARK: - Python

/// JSON → Python `@dataclass`。Python 没有嵌套类，所有类平铺在模块顶层。
private final class PythonGenerator {

    private var usesList = false
    private var usesOptional = false
    private var usesAny = false

    /// 已生成的类：`classes` 里是最终文本，`registered` 用于同名同形复用。
    private var classes: [String] = []
    private var registered: [String: JSONNode] = [:]
    /// 同名但结构不同的类，追加序号避免互相覆盖。
    private var takenNames: Set<String> = []

    func generate(_ root: JSONNode, rootName: String) -> String {
        var header: [String] = []
        switch root {
        case .object:
            buildClass(name: Identifier.pythonClass(rootName), node: root)
        case .array(let items):
            if let first = items.first, case .object = first {
                let name = Identifier.pythonClass(Identifier.singular(rootName))
                header.append("# 顶层是数组，元素类型：List[\(name)]")
                buildClass(name: name, node: first)
            } else {
                usesList = true
                usesAny = true
                header.append("# 顶层是数组，元素类型：List[Any]（元素不是统一的对象结构）")
            }
        default:
            header.append("# 顶层是单个值，没有可生成的类")
        }

        var out = "# Generated by MacTools · JSON → Python\n"
        var imports: [String] = []
        if !classes.isEmpty {
            // 必须开这个：父类字段会引用「后面才定义」的子类（`owner: Owner`），
            // 否则注解在类创建时求值，import 那一刻就 NameError。
            imports.append("from __future__ import annotations")
            imports.append("from dataclasses import dataclass")
        }
        var typing: [String] = []
        if usesAny { typing.append("Any") }
        if usesList { typing.append("List") }
        if usesOptional { typing.append("Optional") }
        if !typing.isEmpty {
            imports.append("from typing import " + typing.sorted().joined(separator: ", "))
        }
        if !imports.isEmpty {
            out += imports.joined(separator: "\n") + "\n"
        }
        if !header.isEmpty {
            out += "\n" + header.joined(separator: "\n") + "\n"
        }
        if !classes.isEmpty {
            out += "\n\n" + classes.joined(separator: "\n\n")
        }
        return out
    }

    private func buildClass(name: String, node: JSONNode) {
        guard case .object(let members) = node else { return }
        if let existing = registered[name] {
            // 同名同形：已经生成过，直接复用；同名不同形：换一个名字再建。
            if existing == node { return }
        }
        var className = name
        var counter = 2
        while takenNames.contains(className) {
            className = name + "\(counter)"
            counter += 1
        }
        takenNames.insert(className)
        registered[className] = node

        var fieldLines: [String] = []
        var pending: [(String, JSONNode)] = []
        var usedFields: Set<String> = []

        for member in members {
            let type = typeName(member.value, hint: member.key, pending: &pending)
            var field = Identifier.pythonField(member.key)
            var counter = 2
            while usedFields.contains(field) {
                field = Identifier.pythonField(member.key) + "\(counter)"
                counter += 1
            }
            usedFields.insert(field)
            var line = "    \(field): \(type)"
            if field != member.key {
                line += "  # \"\(member.key)\""
            }
            fieldLines.append(line)
        }

        // 先占位，保证父类排在子类前面（读起来像「先定义再引用」）。
        classes.append("")
        let slot = classes.count - 1
        for child in pending {
            buildClass(name: child.0, node: child.1)
        }

        var text = "@dataclass\nclass \(className):\n"
        text += fieldLines.isEmpty ? "    pass\n" : fieldLines.joined(separator: "\n") + "\n"
        classes[slot] = text
    }

    private func typeName(
        _ node: JSONNode,
        hint: String,
        pending: inout [(String, JSONNode)]
    ) -> String {
        switch node {
        case .string:
            return "str"
        case .number(let raw):
            return raw.contains(".") || raw.contains("e") || raw.contains("E") ? "float" : "int"
        case .bool:
            return "bool"
        case .null:
            usesOptional = true
            usesAny = true
            return "Optional[Any]"
        case .object:
            let name = Identifier.pythonClass(hint)
            pending.append((name, node))
            return name
        case .array(let items):
            usesList = true
            guard let first = items.first else {
                usesAny = true
                return "List[Any]"
            }
            switch first {
            case .object:
                guard items.allSatisfy({ JSONCodeGenerator.sameShape($0, first) }) else {
                    usesAny = true
                    return "List[Any]"
                }
                let name = Identifier.pythonClass(Identifier.singular(hint))
                pending.append((name, first))
                return "List[\(name)]"
            case .number:
                let allNumbers = items.allSatisfy { if case .number = $0 { return true } else { return false } }
                guard allNumbers else {
                    usesAny = true
                    return "List[Any]"
                }
                let floating = items.contains {
                    if case .number(let raw) = $0 {
                        return raw.contains(".") || raw.contains("e") || raw.contains("E")
                    }
                    return false
                }
                return floating ? "List[float]" : "List[int]"
            case .string:
                let uniform = items.allSatisfy { if case .string = $0 { return true } else { return false } }
                return uniform ? "List[str]" : "List[Any]"
            case .bool:
                let uniform = items.allSatisfy { if case .bool = $0 { return true } else { return false } }
                return uniform ? "List[bool]" : "List[Any]"
            case .array, .null:
                usesAny = true
                return "List[Any]"
            }
        }
    }
}
