import SwiftUI

/// 只读结果块：标题行（标题 + 说明 + 复制按钮）+ 等宽只读区。
///
/// 三处输出侧都用它：编解码的「输出」、AES / RSA 的「密文」、JWT 的 header / payload。
/// 统一在这里是为了让「复制」永远在同一个位置 —— 这些工具的高频动作就是复制结果，
/// 每页各放一个位置不同的按钮会让人找。
struct ResultBlock: View {
    var title: String
    var meta: String?
    var metaTint: Color?
    var text: String
    /// 空内容时的提示（居中、次要色）。
    var placeholder: String = "—"
    var isError: Bool = false
    var copyTitle: String = "复制"
    var onCopy: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlockHeader(title, meta: meta, metaTint: metaTint) {
                if let onCopy {
                    ToolButton(title: copyTitle, symbol: "doc.on.doc") {
                        onCopy()
                    }
                    .disabled(text.isEmpty)
                    .opacity(text.isEmpty ? 0.5 : 1)
                }
            }

            ZStack(alignment: .topLeading) {
                ReadOnlyTextView(text: text, isError: isError)

                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolWell(tint: isError ? Color.red.opacity(0.45) : Color.primary.opacity(0.08))
        }
    }
}
