import Foundation
import GRDB
import Observation

/// 主机与分组的唯一数据源。
///
/// 所有写操作都是"改库 → 重读 → 通知"，不做增量维护：
/// 主机量级是个位数到几十台，重读一次不到 1ms，换来的是永远不会出现
/// "界面和库不一致"这类只能靠重启修的问题。
@Observable
@MainActor
final class SSHStore {

    /// 卡片显示设置的结果。`.full` 由调用方转成一句人话，不在这里弹 UI。
    enum QuickResult: Equatable {
        case ok
        case full
        case missing
    }

    private(set) var groups: [SSHGroup] = []
    private(set) var hosts: [SSHHost] = []
    /// SFTP 左栏的常用目录。**全局一份**，不按主机分：
    /// "我常从 ~/Downloads 传东西"是本机习惯，换台服务器也还是这个目录。
    private(set) var bookmarks: [String] = []

    @ObservationIgnored private let database: AppDatabase

    init(database: AppDatabase) {
        self.database = database
        reload()
    }

    // MARK: - 查询

    /// 卡片上的三台（按位次）。
    var quickHosts: [SSHHost] {
        hosts
            .filter { $0.quickIndex != nil }
            .sorted { ($0.quickIndex ?? 0) < ($1.quickIndex ?? 0) }
    }

    /// 按分组切好的侧栏数据。`group == nil` 是"未分组"，永远排在最后且不可删。
    ///
    /// **空分组也返回。** 建组的典型顺序是"先建组，再往里放主机"，如果空组
    /// 直接从侧栏消失，用户会以为"分组没建上"；建好一个组却看不到它，
    /// 这件事比侧栏多一行更让人困惑。
    var sections: [(group: SSHGroup?, hosts: [SSHHost])] {
        var result: [(group: SSHGroup?, hosts: [SSHHost])] = groups.map { group in
            (group: SSHGroup?.some(group), hosts: hosts.filter { $0.groupID == group.id })
        }
        let ungrouped = hosts.filter { host in
            host.groupID == nil || !groups.contains { $0.id == host.groupID }
        }
        if !ungrouped.isEmpty { result.append((nil, ungrouped)) }
        return result
    }

    func host(id: String) -> SSHHost? {
        hosts.first { $0.id == id }
    }

    // MARK: - 主机

    func save(_ host: SSHHost) {
        var host = host
        if host.name.trimmingCharacters(in: .whitespaces).isEmpty {
            host.name = host.host
        }
        if !hosts.contains(where: { $0.id == host.id }) {
            host.sortIndex = (hosts.map(\.sortIndex).max() ?? -1) + 1
        }
        let record = host
        let ok = write { db in
            try db.execute(sql: """
                INSERT INTO ssh_hosts
                    (id, groupID, name, host, port, username, authKind,
                     identityPath, password, defaultRemotePath, remark, quickIndex,
                     lastConnectedAt, sortIndex)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    groupID = excluded.groupID,
                    name = excluded.name,
                    host = excluded.host,
                    port = excluded.port,
                    username = excluded.username,
                    authKind = excluded.authKind,
                    identityPath = excluded.identityPath,
                    password = excluded.password,
                    defaultRemotePath = excluded.defaultRemotePath,
                    remark = excluded.remark,
                    quickIndex = excluded.quickIndex,
                    lastConnectedAt = excluded.lastConnectedAt,
                    sortIndex = excluded.sortIndex
                """, arguments: [
                    record.id, record.groupID, record.name, record.host, record.port,
                    record.username, record.authKind.rawValue, record.identityPath,
                    record.password, record.defaultRemotePath, record.remark,
                    record.quickIndex, record.lastConnectedAt, record.sortIndex,
                ])
        }
        if ok { reload() }
    }

    func delete(hostID: String) {
        if write({ db in
            try db.execute(sql: "DELETE FROM ssh_hosts WHERE id = ?", arguments: [hostID])
        }) {
            reload()
        }
    }

    /// 设置"是否显示在岛内卡片上"。位次取 0→1→2 的第一个空位，满了返回 `.full`。
    ///
    /// 刻意做成"设为某个值"而不是 toggle：卡片显示是一个**集合**（最多 3 台），
    /// 由一个小窗口里的一组勾选框编辑，勾选框必须能表达"已经是这个状态"，
    /// toggle 语义会在重复调用时把状态翻掉。
    @discardableResult
    func setQuick(hostID: String, enabled: Bool) -> QuickResult {
        guard let host = host(id: hostID) else { return .missing }
        guard enabled else {
            guard host.quickIndex != nil else { return .ok }
            setQuick(hostID, index: nil)
            return .ok
        }
        guard host.quickIndex == nil else { return .ok }
        let used = Set(hosts.compactMap(\.quickIndex))
        guard let slot = (0..<3).first(where: { !used.contains($0) }) else { return .full }
        setQuick(hostID, index: slot)
        return .ok
    }

    private func setQuick(_ hostID: String, index: Int?) {
        if write({ db in
            try db.execute(sql: "UPDATE ssh_hosts SET quickIndex = ? WHERE id = ?", arguments: [index, hostID])
        }) {
            reload()
        }
    }

    func markConnected(hostID: String) {
        if write({ db in
            try db.execute(
                sql: "UPDATE ssh_hosts SET lastConnectedAt = ? WHERE id = ?",
                arguments: [Date(), hostID]
            )
        }) {
            reload()
        }
    }

    // MARK: - 分组

    /// 新建分组。重名（忽略大小写）返回 nil，由调用方提示。
    @discardableResult
    func addGroup(named rawName: String) -> SSHGroup? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        guard !groups.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        let group = SSHGroup(name: name, sortIndex: (groups.map(\.sortIndex).max() ?? -1) + 1)
        let ok = write { db in
            try db.execute(
                sql: "INSERT INTO ssh_groups (id, name, sortIndex) VALUES (?, ?, ?)",
                arguments: [group.id, group.name, group.sortIndex]
            )
        }
        guard ok else { return nil }
        reload()
        return group
    }

    func renameGroup(id: String, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if write({ db in
            try db.execute(sql: "UPDATE ssh_groups SET name = ? WHERE id = ?", arguments: [name, id])
        }) {
            reload()
        }
    }

    /// 删除分组：组内主机落到"未分组"，**不级联删主机**。
    func deleteGroup(id: String) {
        let ok = write { db in
            try db.execute(sql: "UPDATE ssh_hosts SET groupID = NULL WHERE groupID = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM ssh_groups WHERE id = ?", arguments: [id])
        }
        if ok { reload() }
    }

    // MARK: - 常用目录

    func addBookmark(path: String) {
        guard !bookmarks.contains(path) else { return }
        let record = (id: UUID().uuidString, path: path)
        let index = (bookmarks.count)
        if write({ db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO ssh_bookmarks (id, path, sortIndex) VALUES (?, ?, ?)",
                arguments: [record.id, record.path, index]
            )
        }) {
            reload()
        }
    }

    func removeBookmark(path: String) {
        if write({ db in
            try db.execute(sql: "DELETE FROM ssh_bookmarks WHERE path = ?", arguments: [path])
        }) {
            reload()
        }
    }

    // MARK: - 读写

    private func write(_ body: (Database) throws -> Void) -> Bool {
        do {
            try database.queue.write(body)
            return true
        } catch {
            // 不打印整行主机记录（含密码），只报错误本身。
            Log.trace("[ssh] 写入失败：\(error)")
            return false
        }
    }

    private func reload() {
        do {
            let loaded = try database.queue.read { db -> (groups: [SSHGroup], hosts: [SSHHost], marks: [String]) in
                let groupRows = try SSHGroupRow.fetchAll(
                    db, sql: "SELECT id, name, sortIndex FROM ssh_groups ORDER BY sortIndex, name"
                )
                let hostRows = try SSHHostRow.fetchAll(
                    db, sql: """
                        SELECT id, groupID, name, host, port, username, authKind,
                               identityPath, password, defaultRemotePath, remark,
                               quickIndex, lastConnectedAt, sortIndex
                        FROM ssh_hosts ORDER BY sortIndex, name
                        """
                )
                let marks = try String.fetchAll(
                    db, sql: "SELECT path FROM ssh_bookmarks ORDER BY sortIndex, path"
                )
                return (groupRows.map(\.model), hostRows.map(\.model), marks)
            }
            groups = loaded.groups
            hosts = loaded.hosts
            bookmarks = loaded.marks
        } catch {
            Log.trace("[ssh] 读取失败：\(error)")
            groups = []
            hosts = []
            bookmarks = []
        }
    }
}
