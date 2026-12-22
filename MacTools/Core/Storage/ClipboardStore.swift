import Foundation
import GRDB
import CryptoKit

struct Clip: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "clips"

    var id: Int64?
    var contentHash: String
    var content: String
    var createdAt: Date
    var lastSeenAt: Date
    var pasteCount: Int
    var isPinned: Bool
}

enum ClipUpsertOutcome: Sendable {
    case stored
    case duplicate
    case skippedTooLong
    /// 比「最少字符数」还短。默认不启用（0 = 不限制），开了才可能出现。
    case skippedTooShort
}

/// 「顺带淘汰」的节流闸门：60s 内只放行一次。
///
/// 淘汰是一条全表 `DELETE … NOT IN (SELECT … LIMIT n)`，500 条实测 1.5ms
/// （见自检）。复制是高频动作，每次 upsert 都跑一遍等于给每个写事务外加一次
/// 全表扫描，WAL 也因此更频繁地被逼着 checkpoint。
///
/// 真正的上限不靠这里保证：`enforceLimit()`（启动、下调上限、清空）是立即执行的，
/// 这个闸门只负责"平时慢慢收口"。
final class EvictionGate: @unchecked Sendable {

    private let lock = NSLock()
    private var last: Date = .distantPast
    private let interval: TimeInterval

    init(interval: TimeInterval = 60) {
        self.interval = interval
    }

    /// 距上次放行已满一个间隔就返回 true 并重新计时。
    func consumeIfDue(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}

/// 存储上限的可变快照（设置变更时由主线程更新，后台读取）。
///
/// 两个长度阈值都按**字符**（`String.count`，即用户眼里的"字数"）算，不按字节：
/// 同一个上限下，中文能存 1000 字、英文也只能存 1000 字，比"100 KB 中文只有 3 万字"
/// 更符合"我复制了一段文字"的直觉。
final class ClipboardLimits: @unchecked Sendable {
    private let lock = NSLock()
    private var storedMaxChars: Int
    private var storedMinChars: Int
    private var storedMaxClips: Int

    init(maxChars: Int, minChars: Int, maxClips: Int) {
        storedMaxChars = maxChars
        storedMinChars = minChars
        storedMaxClips = maxClips
    }

    var maxChars: Int {
        lock.lock(); defer { lock.unlock() }
        return storedMaxChars
    }

    /// 0 = 不限制。
    var minChars: Int {
        lock.lock(); defer { lock.unlock() }
        return storedMinChars
    }

    var maxClips: Int {
        lock.lock(); defer { lock.unlock() }
        return storedMaxClips
    }

    func update(maxChars: Int, minChars: Int, maxClips: Int) {
        lock.lock(); defer { lock.unlock() }
        storedMaxChars = maxChars
        storedMinChars = minChars
        storedMaxClips = maxClips
    }
}

/// GRDB + FTS5。所有 SQL 在后台队列执行，主线程只应用结果。
/// 表结构与 `kv` 设置表同处一个 `settings.sqlite`（见 `AppDatabase`）。
final class ClipboardStore: Sendable {

    let limits: ClipboardLimits
    private let dbQueue: DatabaseQueue
    /// 顺带淘汰的节流闸门（见 `EvictionGate`）。
    private let evictionGate = EvictionGate()

    /// 两次顺带淘汰之间允许多存的条数（软上限 = `maxClips + evictSlack`）。
    ///
    /// 上限按比例走：上限 500 时允许短暂多存 62 条（12%），上限 20 时只多存 8 条 ——
    /// 否则小上限下会攒出一倍的内存库。真正的硬上限由 `enforceLimit()` 保证。
    static func evictSlack(for maxClips: Int) -> Int {
        max(8, maxClips / 8)
    }

    init(database: AppDatabase, limits: ClipboardLimits) {
        self.limits = limits
        self.dbQueue = database.queue
    }

    /// 测试 / 自检：内存库。
    convenience init(inMemory limits: ClipboardLimits) throws {
        self.init(database: try AppDatabase.inMemory(), limits: limits)
    }

    // MARK: 写入

    /// 长度超限跳过（不截断）；太短（低于「最少字符数」）同样跳过；重复内容只更新
    /// lastSeenAt / pasteCount。
    ///
    /// 两头都按**字符数**判：`text.count` 数的是"用户看到的字"（emoji、组合字符算一个），
    /// 拿字节数当"字数"会让中文用户的上限缩水到三分之一。
    @discardableResult
    func upsert(text: String) async throws -> ClipUpsertOutcome {
        let length = text.count
        guard length <= limits.maxChars else { return .skippedTooLong }
        // 0 = 不限制；大于 0 时要求「达到」这个长度（含）才收。
        let minChars = limits.minChars
        guard minChars == 0 || length >= minChars else { return .skippedTooShort }

        let hash = SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let now = Date()
        let maxClips = limits.maxClips

        return try await dbQueue.write { db in
            let existing = try Clip.filter(Column("contentHash") == hash).fetchOne(db)
            if existing != nil {
                // 重复内容只更新时间戳 / 次数，不新增行，所以不可能超限 —— 淘汰可以整个跳过。
                try db.execute(
                    sql: "UPDATE clips SET lastSeenAt = ?, pasteCount = pasteCount + 1 WHERE contentHash = ?",
                    arguments: [now, hash]
                )
            } else {
                let clip = Clip(
                    id: nil,
                    contentHash: hash,
                    content: text,
                    createdAt: now,
                    lastSeenAt: now,
                    pasteCount: 0,
                    isPinned: false
                )
                try clip.insert(db)
                // 顺带淘汰 60s 才跑一次（见 `EvictionGate`）；闸门没开的这段时间里
                // 万一条数已经明显超出，就用一次 count 兜住 —— 这条 count 走 B-tree
                // 不排序，比 `DELETE … NOT IN (SELECT …)` 便宜两个数量级。
                var shouldEvict = evictionGate.consumeIfDue(now: now)
                if !shouldEvict {
                    shouldEvict = try Clip.fetchCount(db) > maxClips + Self.evictSlack(for: maxClips)
                }
                if shouldEvict {
                    try Self.evict(db, limit: maxClips)
                }
            }
            return existing == nil ? .stored : .duplicate
        }
    }

    /// 淘汰：保留最近使用的 maxClips 条，置顶项永不淘汰。
    private static func evict(_ db: Database, limit: Int) throws {
        try db.execute(
            sql: """
                DELETE FROM clips WHERE isPinned = 0 AND id NOT IN (
                    SELECT id FROM clips ORDER BY lastSeenAt DESC LIMIT ?
                )
                """,
            arguments: [limit]
        )
    }

    func enforceLimit() async throws {
        let maxClips = limits.maxClips
        try await dbQueue.write { db in
            try Self.evict(db, limit: maxClips)
        }
    }

    // MARK: 读取

    func recent(limit: Int) async throws -> [Clip] {
        try await dbQueue.read { db in
            try Clip
                .order(Column("isPinned").desc, Column("lastSeenAt").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func count() async throws -> Int {
        try await dbQueue.read { db in
            try Clip.fetchCount(db)
        }
    }

    /// 搜索：CJK 走 LIKE（unicode61 不切分中文），其余走 FTS5 前缀匹配。
    func search(_ query: String, limit: Int) async throws -> [Clip] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try await recent(limit: limit) }

        if Self.containsCJK(trimmed) {
            return try await dbQueue.read { db in
                try Clip
                    .filter(sql: "content LIKE ?", arguments: ["%\(trimmed)%"])
                    .order(Column("isPinned").desc, Column("lastSeenAt").desc)
                    .limit(limit)
                    .fetchAll(db)
            }
        }

        let pattern = Self.ftsPattern(trimmed)
        guard !pattern.isEmpty else { return try await recent(limit: limit) }
        return try await dbQueue.read { db in
            try Clip.fetchAll(db, sql: """
                SELECT clips.* FROM clips
                JOIN clips_fts ON clips_fts.rowid = clips.id
                WHERE clips_fts MATCH ?
                ORDER BY clips.isPinned DESC, clips.lastSeenAt DESC
                LIMIT ?
                """, arguments: [pattern, limit])
        }
    }

    private static func ftsPattern(_ query: String) -> String {
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()*:")) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "" }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    // MARK: 变更

    func markUsed(_ id: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE clips SET lastSeenAt = ?, pasteCount = pasteCount + 1 WHERE id = ?", arguments: [Date(), id])
        }
    }

    func setPinned(_ id: Int64, pinned: Bool) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE clips SET isPinned = ? WHERE id = ?", arguments: [pinned, id])
        }
    }

    func delete(id: Int64) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM clips WHERE id = ?", arguments: [id])
        }
    }

    func clearAll() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM clips")
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES('rebuild')")
        }
    }
}
