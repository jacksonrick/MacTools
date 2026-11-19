import Foundation
import GRDB

/// 认证方式。对应 `ssh_hosts.authKind` 的字符串。
///
/// 三档而不是两档，是因为"存密码"和"指定私钥"都只是**可选的便利**：
/// `ssh` 本来就能用 agent 里的密钥、`~/.ssh/config` 或默认 `~/.ssh/id_*`，
/// 也可以连上再在终端里输密码。强制二选一会让"我就想连一台配置好的机器"
/// 这种最常见的场景卡在表单里。
enum SSHAuthKind: String, CaseIterable, Sendable {
    /// 不指定凭据，完全交给 ssh（agent / config / 默认私钥 / 终端里手输密码）。
    case automatic = "auto"
    case password
    case key

    var title: String {
        switch self {
        case .automatic: "自动"
        case .password: "密码"
        case .key: "密钥"
        }
    }

    /// 表单里那行灰字，解释这一档到底会做什么。
    var hint: String {
        switch self {
        case .automatic:
            "交给 ssh：agent 里的密钥、~/.ssh/config 或默认私钥；都没有时在终端里输入密码。"
        case .password:
            "存在本机，登录时自动填。留空也可以——那时在终端里输入，不会保存。"
        case .key:
            "指定私钥文件；口令留空表示这个私钥没有加密。"
        }
    }
}

/// 一级分组。没有嵌套 —— 主机管理的层级再深一档就会变成"找东西"，而不是"连东西"。
struct SSHGroup: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var sortIndex: Int

    init(id: String = UUID().uuidString, name: String, sortIndex: Int = 0) {
        self.id = id
        self.name = name
        self.sortIndex = sortIndex
    }
}

/// 一台主机。
///
/// `quickIndex` = 卡片上的位置（0/1/2）。它是**数据属性**，不是卡片状态：
/// 唯一修改入口在主机管理（右键"固定到卡片"或编辑表单），卡片只读（AGENTS.md §3.3）。
struct SSHHost: Identifiable, Hashable, Sendable {
    var id: String
    var groupID: String?
    var name: String
    var host: String
    var port: Int
    var username: String
    var authKind: SSHAuthKind
    var identityPath: String?
    var password: String?
    /// SFTP 连接后直接进入的远端目录（空 = 登录目录）。
    ///
    /// 放在主机上而不是 SFTP 面板的"常用目录"里：常用目录是**本机**的习惯
    /// （`~/Downloads`），而这个目录是**这台机器**的属性（`/var/www/site`），
    /// 换台主机就不成立。面板里那个书签条只记本地目录，两者不要混。
    var defaultRemotePath: String?
    var remark: String?
    var quickIndex: Int?
    var lastConnectedAt: Date?
    var sortIndex: Int

    init(
        id: String = UUID().uuidString,
        groupID: String? = nil,
        name: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "",
        authKind: SSHAuthKind = .automatic,
        identityPath: String? = nil,
        password: String? = nil,
        defaultRemotePath: String? = nil,
        remark: String? = nil,
        quickIndex: Int? = nil,
        lastConnectedAt: Date? = nil,
        sortIndex: Int = 0
    ) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authKind = authKind
        self.identityPath = identityPath
        self.password = password
        self.defaultRemotePath = defaultRemotePath
        self.remark = remark
        self.quickIndex = quickIndex
        self.lastConnectedAt = lastConnectedAt
        self.sortIndex = sortIndex
    }

    /// `user@host`，列表里的第二行。
    var login: String { "\(username)@\(host)" }

    /// 带端口时的完整写法（默认 22 不显示，省一列宽度）。
    var endpoint: String { port == 22 ? login : "\(login):\(port)" }

    /// 复制到剪贴板的等价命令。
    var sshCommand: String {
        var parts = ["ssh"]
        if port != 22 { parts += ["-p", String(port)] }
        if authKind == .key, let path = identityPath, !path.isEmpty {
            parts += ["-i", path]
        }
        parts.append(login)
        return parts.joined(separator: " ")
    }

    var isConfigured: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

// MARK: - 数据库行

/// 只负责和 SQLite 列对齐；业务逻辑留在 `SSHHost`。
/// 分开的理由：`authKind` 是枚举、日期是 `Date`，直接在行结构上做 decode 映射更直白，
/// 也避免以后改 UI 模型时连带改表结构。
struct SSHHostRow: FetchableRecord, Decodable {
    var id: String
    var groupID: String?
    var name: String
    var host: String
    var port: Int
    var username: String
    var authKind: String
    var identityPath: String?
    var password: String?
    var defaultRemotePath: String?
    var remark: String?
    var quickIndex: Int?
    var lastConnectedAt: Date?
    var sortIndex: Int

    var model: SSHHost {
        SSHHost(
            id: id,
            groupID: groupID,
            name: name,
            host: host,
            port: port,
            username: username,
            authKind: SSHAuthKind(rawValue: authKind) ?? .automatic,
            identityPath: identityPath,
            password: password,
            defaultRemotePath: defaultRemotePath,
            remark: remark,
            quickIndex: quickIndex,
            lastConnectedAt: lastConnectedAt,
            sortIndex: sortIndex
        )
    }
}

struct SSHGroupRow: FetchableRecord, Decodable {
    var id: String
    var name: String
    var sortIndex: Int

    var model: SSHGroup { SSHGroup(id: id, name: name, sortIndex: sortIndex) }
}
