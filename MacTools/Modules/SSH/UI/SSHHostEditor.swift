import SwiftUI
import AppKit

/// 新建 / 编辑主机。宽 460，字段按"连接必需 → 认证 → 备注"排列。
///
/// 密码默认脱敏显示，右侧眼睛切明文（决策：密码同库存放，敢存就要敢让人核对）。
/// 编辑态清空密码用单独的「清除」按钮，"留空 = 不修改"会让用户永远删不掉密码。
struct SSHHostEditor: View {

    enum Mode {
        case create(groupID: String?)
        case edit(SSHHost)
    }

    let mode: Mode
    let groups: [SSHGroup]
    /// 设置里的「自动接受首次指纹」。只用来把"测试连接"的提示说准，
    /// 真正的连接策略由 `SSHSession` 在启动 ssh 时读同一份设置。
    var autoAcceptHostKey: Bool = false
    var onSave: (SSHHost) -> Void
    var onCancel: () -> Void

    @State private var draft: SSHHost
    @State private var revealed = false
    @State private var testing = false
    @State private var testResult: SSHConnectionTester.Outcome?
    /// 失败原因完整弹出：徽标一行放不下，而"到底哪一步挂了"恰恰是要读全的那句。
    @State private var testFailure: String?
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name
        case host
        case password
    }

    init(
        mode: Mode,
        groups: [SSHGroup],
        autoAcceptHostKey: Bool = false,
        onSave: @escaping (SSHHost) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.mode = mode
        self.groups = groups
        self.autoAcceptHostKey = autoAcceptHostKey
        self.onSave = onSave
        self.onCancel = onCancel
        switch mode {
        case .create(let groupID):
            _draft = State(initialValue: SSHHost(groupID: groupID))
        case .edit(let host):
            _draft = State(initialValue: host)
        }
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var canSave: Bool {
        draft.isConfigured && (1...65535).contains(draft.port)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isEditing ? "编辑主机" : "新建主机")
                .font(.system(size: 13, weight: .semibold))
                .padding(.bottom, 14)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    label("名称")
                    TextField("host-01", text: $draft.name)
                        .focused($focus, equals: .name)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    label("分组")
                    Picker("", selection: $draft.groupID) {
                        Text("未分组").tag(String?.none)
                        ForEach(groups) { group in
                            Text(group.name).tag(String?.some(group.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 180, alignment: .leading)
                }

                GridRow {
                    label("地址")
                    HStack(spacing: 8) {
                        TextField("192.168.1.100", text: $draft.host)
                            .focused($focus, equals: .host)
                            .textFieldStyle(.roundedBorder)
                        // `.grouping(.never)`：默认的 `.number` 会给 2222 显示成 2,222，
                        // 端口是个标识符，不是数值，不能有千分位。
                        TextField("端口", value: $draft.port, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                            .help("1–65535，默认 22")
                    }
                }

                GridRow {
                    label("用户名")
                    TextField("root", text: $draft.username)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    label("认证")
                    Picker("", selection: $draft.authKind) {
                        ForEach(SSHAuthKind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    // 固定宽度而不是 `.fixedSize()`：后者在 macOS 上会按**选中项**的宽度
                    // 收缩，未选中的那几段直接被裁掉（只剩"自动"一个按钮）。
                    // 174 = 三段各 58，够放下两个汉字又不撑满整列。
                    .frame(width: 174, alignment: .leading)
                }

                // 每一档都说清楚会发生什么。"自动"尤其需要 —— 否则用户会以为
                // 没填凭据就是"没配置好"（这正是之前必须二选一的原因）。
                GridRow {
                    label("")
                    Text(draft.authKind.hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if draft.authKind == .password {
                    GridRow {
                        label("密码")
                        passwordField
                    }
                } else if draft.authKind == .key {
                    GridRow {
                        label("私钥")
                        HStack(spacing: 8) {
                            TextField("~/.ssh/id_ed25519", text: Binding(
                                get: { draft.identityPath ?? "" },
                                set: { draft.identityPath = $0.isEmpty ? nil : $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            Button("选择…") { chooseIdentity() }
                                .controlSize(.small)
                        }
                    }
                    GridRow {
                        label("口令")
                        TextField("私钥口令（可留空）", text: Binding(
                            get: { draft.password ?? "" },
                            set: { draft.password = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }

                GridRow {
                    label("默认目录")
                    TextField("留空为登录目录，如 /data", text: Binding(
                        get: { draft.defaultRemotePath ?? "" },
                        set: { draft.defaultRemotePath = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .help("SFTP 标签连上后直接进入这个目录（支持 ~ 开头）；目录不存在会回落到登录目录")
                }

                GridRow {
                    label("备注")
                    TextField("可选", text: Binding(
                        get: { draft.remark ?? "" },
                        set: { draft.remark = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

            }

            Divider()
                .padding(.vertical, 14)

            HStack(spacing: 8) {
                // 边填边测：这是"测试连接"最常用的时机（地址刚敲完、密码还没验证）。
                Button {
                    runTest()
                } label: {
                    HStack(spacing: 5) {
                        if testing {
                            ProgressView().controlSize(.mini)
                        }
                        Text(testing ? "测试中…" : "测试连接")
                            .font(.system(size: 11))
                    }
                    .frame(width: 68)
                }
                .disabled(testing || !canSave)
                .help("不改动任何设置，只验证网络、SSH 服务与认证")

                if let testResult {
                    resultBadge(testResult)
                }

                Spacer(minLength: 6)

                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "保存" : "创建") { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
        // sheet 默认由窗口背景填充；显式画一层才能在快照里看出真实底色，
        // 也避免深浅色切换时 sheet 底色和字段底色不同源。
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if !isEditing { focus = .name }
            #if DEBUG
            // 抓"测试连接失败"弹窗用：自动点一次测试（正常运行时不会命中）。
            if ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SSH_TEST"] == "1" {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    runTest()
                }
            }
            #endif
        }
        // 表单一变，上一次的测试结论就过期了 —— 留着比没有更危险。
        .onChange(of: draft) { _, _ in
            testResult = nil
            testFailure = nil
        }
        .alert("测试连接失败", isPresented: Binding(
            get: { testFailure != nil },
            set: { if !$0 { testFailure = nil } }
        )) {
            Button("好", role: .cancel) { testFailure = nil }
        } message: {
            Text(testFailure ?? "")
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
            // 54 = "默认目录"四个字在 11pt 下刚好放得下；窄了会折成两行，整块表单跟着变高。
            .frame(width: 54, alignment: .trailing)
    }

    /// 密码：默认 `SecureField`，眼睛切 `TextField` 看明文。
    ///
    /// 两者互换会丢焦点与光标位置，所以用 `.id(revealed)` 强制重建并把焦点还回去。
    /// 已保存的密码本来就在 `draft.password` 里，眼睛直接看到明文，不需要二次读取。
    private var passwordField: some View {
        HStack(spacing: 6) {
            Group {
                if revealed {
                    TextField("密码（留空则连接时输入）", text: Binding(
                        get: { draft.password ?? "" },
                        set: { draft.password = $0.isEmpty ? nil : $0 }
                    ))
                } else {
                    SecureField("密码（留空则连接时输入）", text: Binding(
                        get: { draft.password ?? "" },
                        set: { draft.password = $0.isEmpty ? nil : $0 }
                    ))
                }
            }
            .id(revealed)
            .focused($focus, equals: .password)
            .textFieldStyle(.roundedBorder)

            Button {
                revealed.toggle()
                focus = .password
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help(revealed ? "隐藏密码" : "显示密码")

            if draft.password?.isEmpty == false {
                Button("清除") { draft.password = nil }
                    .controlSize(.small)
            }
        }
    }

    private func runTest() {
        var host = draft
        host.host = host.host.trimmingCharacters(in: .whitespacesAndNewlines)
        host.username = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = host.authKind == .password ? host.password : nil

        testing = true
        testResult = nil
        testFailure = nil
        Task { @MainActor in
            let result = await SSHConnectionTester.test(
                host,
                password: password,
                autoAcceptHostKey: autoAcceptHostKey
            )
            testing = false
            // 失败走弹窗（信息要读全），通过 / 半通留在按钮右边（不打断填写）。
            if case .failure(let message) = result {
                testFailure = describeFailure(message, host: host)
            } else {
                testResult = result
            }
        }
    }

    /// 弹窗第一行先给"试的是哪台"，下面才是测出来的原因。
    private func describeFailure(_ message: String, host: SSHHost) -> String {
        let target = "\(host.username)@\(host.host):\(host.port)"
        return message.isEmpty ? "连不上 \(target)。" : "\(target)\n\n\(message)"
    }

    /// 三态配色只在正文里表达，不弹窗：用户在填表单，弹窗会打断输入。
    private func resultBadge(_ outcome: SSHConnectionTester.Outcome) -> some View {
        let style = badgeStyle(outcome)
        return HStack(spacing: 4) {
            Image(systemName: style.symbol)
                .font(.system(size: 10))
                .foregroundStyle(style.tint)
            Text(style.text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help(style.text)
    }

    private func badgeStyle(_ outcome: SSHConnectionTester.Outcome) -> (symbol: String, tint: Color, text: String) {
        switch outcome {
        case .ok(let message):
            ("checkmark.circle.fill", .green, message)
        case .warning(let message):
            ("exclamationmark.triangle.fill", .orange, message)
        case .failure(let message):
            ("xmark.circle.fill", .red, message)
        }
    }

    private func chooseIdentity() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh", isDirectory: true)
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.identityPath = url.path
    }

    private func commit() {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSave else { return }
        var host = draft
        host.name = name.isEmpty ? host.host : name
        host.host = host.host.trimmingCharacters(in: .whitespacesAndNewlines)
        host.username = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
        // 只填空格等于没填：存成 nil 而不是 ""，`SFTPSession` 那边就不用再判空串。
        let directory = host.defaultRemotePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        host.defaultRemotePath = (directory?.isEmpty ?? true) ? nil : directory
        onSave(host)
    }
}
