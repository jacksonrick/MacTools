import Foundation

/// 两个列表项类型（`LocalItem` / `SFTPEntry`）共有的字段。
///
/// 抽这个协议只为了排序：本地和远端是两套模型（一个来自 `FileManager`、
/// 一个来自 SFTP），但"按名称/时间/大小排"的规则必须完全一致，
/// 否则同一个界面的两栏会出现两种排法。
protocol SFTPListItem {
    var name: String { get }
    var isDirectory: Bool { get }
    var size: UInt64 { get }
    var modified: Date? { get }
}

extension LocalItem: SFTPListItem {}
extension SFTPEntry: SFTPListItem {}

/// 文件列表的排序状态。本地、远端各存一份（互不影响）。
///
/// 目录永远排在文件前面：访达、`ls -l`、FileZilla 都是这个约定。让目录跟着
/// 大小或时间一起跑，用户点"大小"想看大文件时目录会插在中间，反而更难扫。
struct SFTPFileSort: Equatable {

    enum Column: String, CaseIterable, Identifiable {
        case name
        case modified
        case size

        var id: String { rawValue }

        var title: String {
            switch self {
            case .name: "文件名称"
            case .modified: "更新时间"
            case .size: "大小"
            }
        }

        /// 第一次点这一列时用哪个方向。
        ///
        /// 名称从小到大（a→z）是直觉；时间和大小反过来 —— 点"更新时间"的人
        /// 想看的是"最近改过什么"，点"大小"的人想找最大的那个，给升序等于白点一次。
        var defaultAscending: Bool {
            switch self {
            case .name: true
            case .modified, .size: false
            }
        }
    }

    var column: Column = .name
    var ascending = true

    /// 点表头：同一列切换升降序，换列则用该列的默认方向。
    mutating func toggle(_ target: Column) {
        if column == target {
            ascending.toggle()
        } else {
            column = target
            ascending = target.defaultAscending
        }
    }

    func sorted<T: SFTPListItem>(_ items: [T]) -> [T] {
        items.sorted { left, right in
            if left.isDirectory != right.isDirectory { return left.isDirectory }

            switch column {
            case .name:
                return orderedByName(left, right, ascending: ascending)
            case .modified:
                let lhs = left.modified ?? .distantPast
                let rhs = right.modified ?? .distantPast
                if lhs != rhs { return ascending ? lhs < rhs : lhs > rhs }
                return orderedByName(left, right)
            case .size:
                if left.size != right.size { return ascending ? left.size < right.size : left.size > right.size }
                return orderedByName(left, right)
            }
        }
    }

    /// 同值时的兜底：名称升序。没有它，相同大小的文件每次刷新顺序都可能变。
    private func orderedByName<T: SFTPListItem>(_ left: T, _ right: T) -> Bool {
        let order = left.name.localizedStandardCompare(right.name)
        if order == .orderedSame { return false }
        return order == .orderedAscending
    }

    /// 名称列本身也要认方向（上面那个兜底是固定升序，别混用）。
    private func orderedByName<T: SFTPListItem>(_ left: T, _ right: T, ascending: Bool) -> Bool {
        let order = left.name.localizedStandardCompare(right.name)
        if order == .orderedSame { return false }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }
}

/// 列表里的"更新时间"列。
///
/// 两件事都写死：
/// - **格式**：`.formatted(date:time:)` 跟着系统区域设置走，同一列里可能出现
///   `2026/11/15` 和 `15 Nov 2026`，还会因为宽度不同把列撑歪。这里 24 小时制、
///   当年只显示 `11-15 14:32`（去掉年份才塞得进 72pt 的列）。
/// - **实例**：`DateFormatter` 初始化要走一遍 ICU，每个行每帧新建一个，
///   几百个文件滚动时就会发涩。静态缓存，只在主线程用。
@MainActor
enum SFTPTimestamp {

    private static let withinYear: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let crossYear: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 缓存"今年"。跨年那一刻列表里的旧时间会显示成 `12-31 23:59` 而不是带年份，
    /// 下次刷新就正常了 —— 不值得为一个一年一次的边界每次都读一遍日历。
    private static let currentYear = Calendar.current.component(.year, from: Date())

    static func text(_ date: Date?) -> String {
        guard let date else { return "—" }
        let year = Calendar.current.component(.year, from: date)
        return year == currentYear
            ? withinYear.string(from: date)
            : crossYear.string(from: date)
    }
}
