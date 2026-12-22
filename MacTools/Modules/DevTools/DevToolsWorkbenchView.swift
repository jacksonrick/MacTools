import SwiftUI

/// 开发工具窗口的内容：一级标签（工具）+ 二级标签（该工具的功能页）+ 模块工具栏 + 工作区 + 状态行。
///
/// 布局分三层：
/// - 第一行：JSON / 编解码 / 加解密（`TabStrip(prominence: .primary)`，带图标与选中底色）
/// - 第二行：当前工具的二级标签（左）+ 该工具自己的选项 / 动作按钮（右）
/// - 第三行：当前工具的内容区（各模块的 `XxxPaneView`）
///
/// 一级 / 二级标签切换都不绑快捷键；底部状态行的按键提示只列各工具自己的动作键。
struct DevToolsWorkbenchView: View {
    let controller: DevToolsController

    var body: some View {
        WorkbenchShell(
            status: controller.statusText,
            tone: controller.statusTone,
            hint: controller.hintText
        ) {
            header
        } content: {
            content
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TabStrip(
                    items: primaryItems,
                    selection: sectionBinding,
                    prominence: .primary
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider().opacity(0.5)

            HStack(spacing: 10) {
                secondaryTabs
                Spacer(minLength: 8)
                moduleControls
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var primaryItems: [TabStrip<DevToolsController.Section>.Item] {
        DevToolsController.Section.allCases.map {
            .init(tab: $0, title: $0.title, symbol: $0.symbol)
        }
    }

    private var sectionBinding: Binding<DevToolsController.Section> {
        Binding(
            get: { controller.section },
            set: { controller.section = $0 }
        )
    }

    // MARK: - 二级标签

    @ViewBuilder
    private var secondaryTabs: some View {
        switch controller.section {
        case .json:
            TabStrip(
                items: JSONController.OutputKind.allCases.map { .init(tab: $0, title: $0.title) },
                selection: Binding(
                    get: { controller.json.outputKind },
                    set: { controller.json.setOutputKind($0) }
                )
            )
        case .codec:
            TabStrip(
                items: CodecController.Tab.allCases.map { .init(tab: $0, title: $0.title) },
                selection: Binding(
                    get: { controller.codec.tab },
                    set: { controller.codec.tab = $0 }
                )
            )
        case .crypto:
            TabStrip(
                items: CryptoController.Tab.allCases.map { .init(tab: $0, title: $0.title) },
                selection: Binding(
                    get: { controller.crypto.tab },
                    set: { controller.crypto.tab = $0 }
                )
            )
        }
    }

    // MARK: - 模块选项 / 动作

    @ViewBuilder
    private var moduleControls: some View {
        switch controller.section {
        case .json:
            JSONPaneControls(controller: controller.json)
        case .codec:
            CodecPaneControls(controller: controller.codec)
        case .crypto:
            CryptoPaneControls(controller: controller.crypto)
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch controller.section {
        case .json:
            JSONPaneView(controller: controller.json)
        case .codec:
            CodecPaneView(controller: controller.codec)
        case .crypto:
            CryptoPaneView(controller: controller.crypto)
        }
    }
}
