import SwiftUI

/// 加解密的二级内容：按当前页签展开（摘要四行 / AES 两栏 / RSA 密钥与结果）。
///
/// 顶部标签与模式切换 / 复制按钮在外层的开发工具窗口；这里只管当前页的内容。
struct CryptoPaneView: View {
    let controller: CryptoController

    var body: some View {
        VStack(spacing: 10) {
            pane
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        HSplitView {
            VStack(alignment: .leading, spacing: 6) {
                BlockHeader("原文", meta: "\(controller.hashInput.count) 字符") {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.paste(into: .hash)
                        }
                        ToolButton(title: "清空", enabled: !controller.hashInput.isEmpty) {
                            controller.hashInput = ""
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(get: { controller.hashInput }, set: { controller.hashInput = $0 }),
                    fontSize: 12.5,
                    placeholder: "输入或粘贴原文"
                )
                .toolWell()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 280)
            .padding(.trailing, 12)

            VStack(alignment: .leading, spacing: 6) {
                BlockHeader("摘要")

                VStack(alignment: .leading, spacing: 0) {
                    hashRow("MD5", controller.hashes?.md5, length: 32)
                    Divider().opacity(0.35)
                    hashRow("SHA-1", controller.hashes?.sha1, length: 40)
                    Divider().opacity(0.35)
                    hashRow("SHA-256", controller.hashes?.sha256, length: 64)
                    Divider().opacity(0.35)
                    hashRow("SHA-512", controller.hashes?.sha512, length: 128)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .toolWell()

                Spacer(minLength: 0)
            }
            .frame(minWidth: 320)
            .padding(.leading, 12)
        }
    }

    private func hashRow(_ name: String, _ value: String?, length: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(name)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
                .padding(.top, 1)

            // 摘要整串换行显示，不省略中间：SHA-512 是 128 个字符，在窄一点的窗口里
            // 折成两三行也比截断更好核对。
            Text(value ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.primary.opacity(0.88)))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(length)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.quaternary)
                .frame(width: 24, alignment: .trailing)
                .padding(.top, 1)

            CopyIconButton {
                controller.copy(value ?? "", label: "已复制 \(name)")
            }
            .opacity(value == nil ? 0.3 : 1)
            .disabled(value == nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - AES

    private var aesPane: some View {
        VStack(spacing: 10) {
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

                // 竖线给「密钥 / IV 编码」划界：它和左边那组（模式 / 填充）管的是两件事，
                // 只隔 8pt 的话六颗按钮会连成一片。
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

            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    BlockHeader(controller.aesIsEncrypting ? "明文" : "密文") {
                        HStack(spacing: 6) {
                            ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                                controller.paste(into: .aesInput)
                            }
                            ToolButton(title: "清空", enabled: !controller.aesInput.isEmpty) {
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
                .frame(minWidth: 340)
                .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 8) {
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
                .frame(minWidth: 340)
                .padding(.leading, 12)
            }
        }
    }

    // MARK: - RSA

    @ViewBuilder
    private var rsaPane: some View {
        VStack(spacing: 10) {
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
        HSplitView {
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
                        ToolButton(title: "清空", enabled: !currentPEM.isEmpty) {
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
                        get: { currentPEM },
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
            .frame(minWidth: 340)
            .padding(.trailing, 12)

            VStack(alignment: .leading, spacing: 8) {
                BlockHeader(
                    controller.rsaMode == .encrypt ? "明文" : "密文",
                    meta: controller.rsaLimit.map { "单块上限 \($0) 字节" }
                ) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.paste(into: .rsaInput)
                        }
                        ToolButton(title: "清空", enabled: !controller.rsaInput.isEmpty) {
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
                .frame(minHeight: 84, maxHeight: 140)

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
            .frame(minWidth: 340)
            .padding(.leading, 12)
        }
    }

    private var currentPEM: String {
        controller.rsaMode == .encrypt ? controller.rsaPublicPEM : controller.rsaPrivatePEM
    }

    private var rsaGeneratedPane: some View {
        HSplitView {
            ResultBlock(
                title: "公钥",
                meta: controller.rsaPublicPEM.isEmpty ? "未生成" : "RSA PUBLIC KEY",
                text: controller.rsaPublicPEM,
                placeholder: "点上方「生成 2048」",
                onCopy: { controller.copy(controller.rsaPublicPEM, label: "已复制公钥") }
            )
            .frame(minWidth: 340)
            .padding(.trailing, 12)

            ResultBlock(
                title: "私钥",
                meta: controller.rsaPrivatePEM.isEmpty ? "未生成" : "RSA PRIVATE KEY",
                text: controller.rsaPrivatePEM,
                placeholder: "私钥只在内存里，关窗即清空",
                onCopy: { controller.copy(controller.rsaPrivatePEM, label: "已复制私钥") }
            )
            .frame(minWidth: 340)
            .padding(.leading, 12)
        }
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

/// 加解密页的模式 / 选项 / 复制，放在开发工具窗口二级标签行的右侧。
struct CryptoPaneControls: View {
    let controller: CryptoController

    var body: some View {
        HStack(spacing: 12) {
            headerControls
            ToolButton(
                title: "复制结果",
                symbol: "doc.on.doc",
                prominent: true,
                enabled: controller.canCopy
            ) {
                controller.copyPrimary()
            }
        }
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
}
