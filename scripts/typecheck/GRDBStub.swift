// GRDB 最小桩模块 —— 仅用于在无 Xcode / 无依赖 checkout 的机器上做全量类型检查。
// 只声明本工程真正用到的 API 形状，不做任何真实数据库操作。

import Foundation

public protocol SQLExpressible {}
extension String: SQLExpressible {}
extension Int: SQLExpressible {}
extension Int64: SQLExpressible {}
extension Int32: SQLExpressible {}
extension Double: SQLExpressible {}
extension Bool: SQLExpressible {}
extension Date: SQLExpressible {}
extension Data: SQLExpressible {}
extension Optional: SQLExpressible where Wrapped: SQLExpressible {}

public struct StatementArguments: ExpressibleByArrayLiteral {
    public init() {}
    public init(arrayLiteral elements: any SQLExpressible...) {}
}

public struct SQLExpression {}
public struct SQLOrderingTerm {}

public struct Column: SQLExpressible {
    public init(_ name: String) {}
    public init(_ name: String, of table: String) {}
    public var desc: SQLOrderingTerm { SQLOrderingTerm() }
    public var asc: SQLOrderingTerm { SQLOrderingTerm() }
}

public func == <V: SQLExpressible>(lhs: Column, rhs: V) -> SQLExpression { SQLExpression() }
public func != <V: SQLExpressible>(lhs: Column, rhs: V) -> SQLExpression { SQLExpression() }

public protocol TableRecord {
    static var databaseTableName: String { get }
}

public protocol FetchableRecord {}
public protocol PersistableRecord: TableRecord {}

public final class Database: @unchecked Sendable {
    public init() {}
    public func execute(sql: String, arguments: StatementArguments = StatementArguments()) throws {}
}

public struct QueryInterfaceRequest<Row: FetchableRecord> {
    public init() {}
    public func order(_ terms: SQLOrderingTerm...) -> Self { self }
    public func limit(_ value: Int) -> Self { self }
    public func filter(_ expression: SQLExpression) -> Self { self }
    public func filter(sql: String, arguments: StatementArguments = StatementArguments()) -> Self { self }
    public func fetchAll(_ db: Database) throws -> [Row] { [] }
    public func fetchOne(_ db: Database) throws -> Row? { nil }
    public func fetchCount(_ db: Database) throws -> Int { 0 }
}

extension FetchableRecord {
    public static func filter(_ expression: SQLExpression) -> QueryInterfaceRequest<Self> { .init() }
    public static func filter(sql: String, arguments: StatementArguments = StatementArguments()) -> QueryInterfaceRequest<Self> { .init() }
    public static func order(_ terms: SQLOrderingTerm...) -> QueryInterfaceRequest<Self> { .init() }
    public static func limit(_ value: Int) -> QueryInterfaceRequest<Self> { .init() }
    public static func fetchAll(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> [Self] { [] }
    public static func fetchOne(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> Self? { nil }
    public static func fetchCount(_ db: Database) throws -> Int { 0 }
    public static func fetchCount(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> Int { 0 }
}

extension Data: FetchableRecord {
    public static func fetchOne(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> Data? { nil }
    public static func fetchAll(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> [Data] { [] }
}

extension String: FetchableRecord {
    public static func fetchOne(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> String? { nil }
    public static func fetchAll(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> [String] { [] }
}

extension Int: FetchableRecord {
    public static func fetchOne(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> Int? { nil }
}

public protocol MutablePersistableRecord: PersistableRecord {}

extension PersistableRecord {
    public func insert(_ db: Database) throws {}
    public func update(_ db: Database) throws {}
    public func save(_ db: Database) throws {}
    public func delete(_ db: Database) throws {}
}

public struct Configuration: Sendable {
    public enum JournalMode: Sendable {
        case delete
        case wal
        case memory
    }

    public var journalMode: JournalMode = .delete
    private var prepareDatabaseHook: (@Sendable (Database) throws -> Void)?

    public init() {}

    public mutating func prepareDatabase(_ body: @escaping @Sendable (Database) throws -> Void) {
        prepareDatabaseHook = body
    }
}

public final class DatabaseQueue: @unchecked Sendable {
    public init() throws {}
    public init(path: String, configuration: Configuration = Configuration()) throws {}

    @discardableResult
    public func read<T>(_ body: (Database) throws -> T) throws -> T { try body(Database()) }

    @discardableResult
    public func write<T>(_ body: (Database) throws -> T) throws -> T { try body(Database()) }

    @discardableResult
    public func read<T>(_ body: @Sendable (Database) throws -> T) async throws -> T { try body(Database()) }

    @discardableResult
    public func write<T>(_ body: @Sendable (Database) throws -> T) async throws -> T { try body(Database()) }
}

public struct DatabaseMigrator: Sendable {
    public init() {}
    public mutating func registerMigration(_ identifier: String, migrate: @escaping @Sendable (Database) throws -> Void) {}
    public func migrate(_ queue: DatabaseQueue) throws {}
}
