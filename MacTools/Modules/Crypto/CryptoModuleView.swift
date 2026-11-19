import SwiftUI

/// 加解密浮层内容：页签 + 三页（摘要 / AES / RSA）。
struct CryptoModuleView: View {
    let controller: CryptoController
    let router: HUDRouter

    var body: some View {
        ModuleCard(
            height: CardMetrics.workbenchHeight,
            status: controller.statusText,
            hint: controller.hintText,
            alert: controller.isError || controller.toast != nil
        ) {
            VStack(spacing: 9) {
                header
                pane
            }
        }
    }

    // MARK: - 页签行

    private var header: some View {
        HStack(spacing: 10) {
            TabStrip(items: tabItems, selection: tabBinding)
            Spacer(minLength: 0)
            headerControls
        }
        .frame(height: 26)
    }

    @ViewBuilder
    private var headerControls: some View {
        switch controller.tab {
        case .hash:
            ToggleChip(title: "大写", isOn: Binding(
                get: { controller.hashUppercase },
                set: { controller.hashUppercase = $0 }
            ))
        case .aes:
            SegmentedControl(
                options: [
                    .init(value: true, title: "加密"),
                    .init(value: false, title: "解密"),
                ],
                selection: Binding(
                    get: { controller.aesIsEncrypting },
                    set: { controller.aesIsEncrypting = $0 }
                )
            )
        case .rsa:
            SegmentedControl(
                options: CryptoController.RSAMode.allCases.map { .init(value: $0, title: $0.title) },
                selection: Binding(
                    get: { controller.rsaMode },
                    set: { controller.rsaMode = $0 }
                )
            )
        }
    }

    private var tabItems: [TabStrip<CryptoController.Tab>.Item] {
        CryptoController.Tab.allCases.map {
            .init(tab: $0, title: $0.title, badge: $0.badge)
        }
    }

    private var tabBinding: Binding<CryptoController.Tab> {
        Binding(get: { controller.tab }, set: { controller.tab = $0 })
    }

    // MARK: - 内容

    @ViewBuilder
    private var pane: some View {
        switch controller.tab {
        case .hash: hashPane
        case .aes: aesPane
        case .rsa: rsaPane
        }
    }

    // MARK: - 摘要

    private var hashPane: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                BlockHeader("原文", meta: "\(controller.hashInput.count) 字符") {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.paste(into: .hash)
                        }
                        ToolButton(title: "清空") {
                            controller.hashInput = ""
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(get: { controller.hashInput }, set: { controller.hashInput = $0 }),
                    fontSize: 12,
                    placeholder: "输入或粘贴原文"
                )
                .toolWell()
                .frame(height: 64)
            }

            VStack(spacing: 4) {
                hashRow("MD5", controller.hashes?.md5, length: 32)
                hashRow("SHA-1", controller.hashes?.sha1, length: 40)
                hashRow("SHA-256", controller.hashes?.sha256, length: 64)
                hashRow("SHA-512", controller.hashes?.sha512, length: 128)
            }
            // 居中而不是贴顶：四行固定 26pt，卡片是 430（按两栏页定的高），
            // 贴顶会让下半部分空出近三分之一。两种页签共用一张卡片，
            // 高度不能跟着页签跳，那就让内容在剩余空间里坐正。
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private func hashRow(_ name: String, _ value: String?, length: Int) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

            Text(value ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.primary.opacity(0.88)))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(length)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.quaternary)
                .frame(width: 24, alignment: .trailing)

            CopyIconButton {
                controller.copy(value ?? "", label: "已复制 \(name)")
            }
            .opacity(value == nil ? 0.3 : 1)
            .disabled(value == nil)
        }
        .frame(height: 26)
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        }
        // SHA-512 一行放不下 128 个字符，值会被中间省略。
        // 悬停补一个完整值，否则想核对一眼就得先复制出去。
        .help(value ?? "")
    }

    // MARK: - AES

    private var aesPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                SegmentedControl(
                    options: AESEngine.Mode.allCases.map {
                        .init(value: $0, title: $0.title, enabled: true)
                    },
                    selection: Binding(
                        get: { controller.aesMode },
                        set: { controller.aesMode = $0 }
                    )
                )

                if controller.aesMode.usesPadding {
                    ToggleChip(title: "PKCS7 填充", isOn: Binding(
                        get: { controller.aesUsesPadding },
                        set: { controller.aesUsesPadding = $0 }
                    ))
                } else {
                    Text("GCM 自带认证，无需填充")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 0)

                // 竖线是给「密钥 / IV 编码」划界的：它和左边那组（模式 / 填充）
                // 管的是两件事，只隔 8pt 的话六颗按钮会连成一片。
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 1, height: 14)

                Text("密钥 / IV")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    // 不加这两条，空间一紧就先被压成竖排的「密/钥」。
                    .lineLimit(1)
                    .fixedSize()
                SegmentedControl(
                    options: AESEngine.KeyFormat.allCases.map { .init(value: $0, title: $0.title) },
                    selection: Binding(
                        get: { controller.aesKeyFormat },
                        set: { controller.aesKeyFormat = $0 }
                    )
                )
            }
            .frame(height: 24)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    BlockHeader(controller.aesIsEncrypting ? "明文" : "密文") {
                        HStack(spacing: 6) {
                            ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                                controller.paste(into: .aesInput)
                            }
                            ToolButton(title: "清空") {
                                controller.aesInput = ""
                            }
                        }
                    }

                    PlainTextEditor(
                        text: Binding(get: { controller.aesInput }, set: { controller.aesInput = $0 }),
                        fontSize: 11.5,
                        placeholder: controller.aesIsEncrypting ? "要加密的文本" : "粘贴密文"
                    )
                    .toolWell()
                    .frame(maxHeight: .infinity)

                    field(
                        "密钥",
                        text: Binding(get: { controller.aesKey }, set: { controller.aesKey = $0 }),
                        placeholder: "16 / 24 / 32 字节",
                        trailing: controller.aesDescription
                    )

                    if controller.aesMode.needsIV {
                        field(
                            controller.aesMode == .gcm ? "Nonce" : "IV",
                            text: Binding(get: { controller.aesIV }, set: { controller.aesIV = $0 }),
                            placeholder: controller.aesMode == .gcm ? "12 字节" : "16 字节",
                            showsRandom: true
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 6) {
                    ResultBlock(
                        title: controller.aesIsEncrypting ? "密文" : "明文",
                        meta: controller.aesResult.isEmpty ? nil : "\(controller.aesResult.count) 字符",
                        text: controller.aesResult,
                        placeholder: "结果实时出现在这里",
                        isError: controller.aesError != nil,
                        onCopy: { controller.copyPrimary() }
                    )
                    .frame(maxHeight: .infinity)

                    // 输出编码放在**输出**下面，而不是挤在顶部那行：
                    // 它管的就是这半边的结果，放这里既顺语义又给顶行腾出了空间。
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        Text("输出")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                        SegmentedControl(
                            options: AESEngine.OutputFormat.allCases.map { .init(value: $0, title: $0.title) },
                            selection: Binding(
                                get: { controller.aesOutput },
                                set: { controller.aesOutput = $0 }
                            )
                        )
                    }
                    .frame(height: 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - RSA

    @ViewBuilder
    private var rsaPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                SegmentedControl(
                    options: RSAEngine.Padding.allCases.map { .init(value: $0, title: $0.title) },
                    selection: Binding(
                        get: { controller.rsaPadding },
                        set: { controller.rsaPadding = $0 }
                    )
                )

                Spacer(minLength: 0)

                if controller.rsaMode == .generate {
                    ToolButton(title: "生成 2048", symbol: "key", prominent: true) {
                        controller.generateRSAKey(size: .bits2048)
                    }
                    .disabled(controller.isGenerating)
                    ToolButton(title: "生成 4096") {
                        controller.generateRSAKey(size: .bits4096)
                    }
                    .disabled(controller.isGenerating)
                } else {
                    Text("输出")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                    SegmentedControl(
                        options: AESEngine.OutputFormat.allCases.map { .init(value: $0, title: $0.title) },
                        selection: Binding(
                            get: { controller.rsaOutput },
                            set: { controller.rsaOutput = $0 }
                        )
                    )
                }
            }
            .frame(height: 24)

            if controller.rsaMode == .generate {
                rsaGeneratedPane
            } else {
                rsaOperatePane
            }
        }
    }

    private var rsaOperatePane: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                BlockHeader(
                    controller.rsaMode == .encrypt ? "公钥" : "私钥",
                    meta: controller.rsaMode == .encrypt ? "PKCS#1 / SPKI 均可" : "PKCS#1 / PKCS#8 均可"
                ) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.paste(
                                into: controller.rsaMode == .encrypt ? .rsaPublic : .rsaPrivate
                            )
                        }
                        ToolButton(title: "清空") {
                            if controller.rsaMode == .encrypt {
                                controller.rsaPublicPEM = ""
                            } else {
                                controller.rsaPrivatePEM = ""
                            }
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(
                        get: {
                            controller.rsaMode == .encrypt
                                ? controller.rsaPublicPEM
                                : controller.rsaPrivatePEM
                        },
                        set: {
                            if controller.rsaMode == .encrypt {
                                controller.rsaPublicPEM = $0
                            } else {
                                controller.rsaPrivatePEM = $0
                            }
                        }
                    ),
                    fontSize: 10.5,
                    placeholder: "-----BEGIN PUBLIC KEY-----"
                )
                .toolWell()
                .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                BlockHeader(
                    controller.rsaMode == .encrypt ? "明文" : "密文",
                    meta: controller.rsaLimit.map { "单块上限 \($0) 字节" }
                ) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.paste(into: .rsaInput)
                        }
                        ToolButton(title: "清空") {
                            controller.rsaInput = ""
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(get: { controller.rsaInput }, set: { controller.rsaInput = $0 }),
                    fontSize: 11,
                    placeholder: controller.rsaMode == .encrypt ? "要加密的文本" : "粘贴密文"
                )
                .toolWell()
                .frame(height: 78)

                ResultBlock(
                    title: controller.rsaMode == .encrypt ? "密文" : "明文",
                    meta: controller.rsaResult.isEmpty ? nil : "\(controller.rsaResult.count) 字符",
                    text: controller.rsaResult,
                    placeholder: "结果实时出现在这里",
                    isError: controller.rsaError != nil,
                    onCopy: { controller.copyPrimary() }
                )
                .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    private var rsaGeneratedPane: some View {
        HStack(alignment: .top, spacing: 12) {
            ResultBlock(
                title: "公钥",
                meta: controller.rsaPublicPEM.isEmpty ? "未生成" : "RSA PUBLIC KEY",
                text: controller.rsaPublicPEM,
                placeholder: "点右上「生成 2048」",
                onCopy: { controller.copy(controller.rsaPublicPEM, label: "已复制公钥") }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ResultBlock(
                title: "私钥",
                meta: controller.rsaPrivatePEM.isEmpty ? "未生成" : "RSA PRIVATE KEY",
                text: controller.rsaPrivatePEM,
                placeholder: "私钥只在内存里，关闭浮层即清空",
                onCopy: { controller.copy(controller.rsaPrivatePEM, label: "已复制私钥") }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - 单行字段

    private func field(
        _ label: String,
        text: Binding<String>,
        placeholder: String,
        trailing: String? = nil,
        showsRandom: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .leading)

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    Capsule().fill(Color.primary.opacity(0.05))
                }
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .frame(height: 24)

            if showsRandom {
                ToolButton(title: "随机", symbol: "dice") {
                    controller.randomizeIV()
                }
            }

            if let trailing {
                Text(trailing)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(width: 84, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .frame(height: 24)
    }
}
