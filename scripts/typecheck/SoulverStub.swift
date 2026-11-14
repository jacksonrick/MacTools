// SoulverCore 最小桩模块 —— 仅用于无依赖环境下的类型检查。
import Foundation

public final class Calculator {
    public struct Customization: Sendable {
        public static var standard: Customization { Customization() }
        public init() {}
    }

    public struct Result: Sendable {
        public var isFailedResult: Bool { false }
        public var isEmptyResult: Bool { false }
        public var stringValue: String { "" }
    }

    public var formattingPreferences: FormattingPreferences = FormattingPreferences()

    public init(customization: Customization) {}
    public func calculate(_ expression: String) -> Result { Result() }
}

public struct FormattingPreferences: Sendable {
    public enum NotationPreferences: Sendable {
        case off
        case automatic
    }

    public var notationPreferences: NotationPreferences = .automatic
    public var thousandsSeparatorDisabled: Bool = false

    public init() {}
}
