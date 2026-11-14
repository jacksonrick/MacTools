import SwiftUI

struct CalculatorModuleView: View {
    let controller: CalculatorController
    let router: HUDRouter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 计算器卡片按内容高度自适应：表达式在工具条里，卡片只放结果与辅助信息。
        //
        // 两种形态必须占用**同一高度**：切到历史时窗口不会缩、切回来不会长，
        // 卡片底边始终停在同一个位置。做法是让两个形态都参与测量、只显示其中一个 ——
        // 卡片高度 = 编辑态的自然高度（历史列表再按这个高度铺满）。
        // 如果给历史列表写死 200，切过去卡片立刻矮一截，窗口底部就露出一片空白。
        ModuleCard(status: cardStatus, hint: cardHint, alert: router.statusMessage != nil) {
            ZStack(alignment: .topLeading) {
                // 只让编辑态参与测量：历史列表自己不贡献高度（ScrollView 的理想高度是 0），
                // 所以卡片高度恒等于编辑态的自然高度，两种形态切换时不会变。
                // 注意别把历史列表也放进来占位 —— 那会多出一个永远不会滚动的 NSScrollView。
                editor.hidden()

                if controller.mode == .history {
                    historyList
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                } else {
                    editor
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                }
            }
        }
        .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: controller.mode)
    }

    private var cardStatus: String {
        if let message = router.statusMessage { return message }
        if controller.mode == .history { return "计算历史 · 最多 10 条" }
        return "实时求值"
    }

    private var cardHint: String {
        controller.mode == .history ? "↩ 键入结果 · ↑↓ 选择 · Esc 退出历史" : "↩ 键入结果 · ↓ 显示历史"
    }

    // MARK: 编辑

    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 结果居中展示，上下留出呼吸间距，取代原来靠 Spacer 撑满的大片空白。
            Group {
                if let result = controller.result {
                    Text(result.value)
                        .font(Typography.resultValue)
                        .foregroundStyle(Color.accentColor)
                        .textSelection(.enabled)
                } else if let reason = controller.unsupportedReason {
                    Text(reason)
                        .font(Typography.resultValueSmall)
                        .foregroundStyle(.secondary)
                } else {
                    Text(router.calcExpression.isEmpty ? "输入表达式" : "无法求值")
                        .font(Typography.resultValueSmall)
                        .foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 22)

            if !controller.history.records.isEmpty {
                divider
                recentList
                    .padding(.vertical, 12)
            }

            divider
            examples
                .padding(.top, 12)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 1)
    }

    /// 最近计算（只读概览，↓ 进入完整历史）。
    private var recentList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近")
                .font(Typography.statusHint)
                .foregroundStyle(.tertiary)

            ForEach(Array(controller.history.records.prefix(3))) { record in
                HStack(spacing: 10) {
                    Text(record.expression)
                        .font(Typography.listRow)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("=")
                        .font(Typography.listMeta)
                        .foregroundStyle(.tertiary)
                    Text(record.result)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("支持：四则 · 括号 · 百分比 · 单位换算")
                .font(Typography.hint)
                .foregroundStyle(.tertiary)
            HStack(spacing: 8) {
                ForEach(["23*4", "15% of 200", "1.5m to ft", "1000*10", "(3+5)*2"], id: \.self) { sample in
                    Text(sample)
                        .font(Typography.chipLabel)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .solidSurface(cornerRadius: 6)
                }
            }
        }
    }

    // MARK: 历史

    private var historyList: some View {
        Group {
            if controller.history.records.isEmpty {
                Text("暂无历史")
                    .font(Typography.hint)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 同上：↑↓ 移动高亮时让列表跟随，否则超出可视区后选中项会「跑丢」。
                //
                // 不给固定高度，让它跟着卡片走（卡片高度由编辑态决定，见 body）。
                // 之前写死 200：记录多时反而比编辑态矮一截，切过去窗口下方空一块。
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(controller.history.records.enumerated()), id: \.element.id) { index, record in
                                historyRow(record: record, selected: index == controller.historyIndex)
                                    .id(index)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: .infinity)
                    // 列表刚出现时也要对上：连着按 ↓ 时状态可能一次性推进多条，
                    // 那批变化发生在视图出现之前，onChange 不会补发。
                    .onAppear { alignHistory(proxy, to: controller.historyIndex, animated: false) }
                    .onChange(of: controller.historyIndex) { _, newValue in
                        alignHistory(proxy, to: newValue, animated: true)
                    }
                }
            }
        }
    }

    /// 让选中项滚进可视区。`animated` 只在「已经看得见、按键换行」时为真：
    /// 列表刚出现时直接定位，否则第一屏会先看到顶部再滚过去。
    private func alignHistory(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        guard index > 0 else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.12)) {
                proxy.scrollTo(index, anchor: .center)
            }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    private func historyRow(record: CalculationRecord, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Text(record.expression)
                .font(Typography.listRow)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(record.result)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.03))
        }
    }
}
