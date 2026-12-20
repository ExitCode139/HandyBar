import SwiftUI

/// mouse-utils 专属窗口（T2，P13）：描述 → 查找按钮 → 热键提示。
///
/// 按钮与 ⌥⇧M 热键是同一动作（session.showRipple）的两条路径；本视图只消费
/// `MouseUtilsSession` 公开面（先例 12 同构：@EnvironmentObject 注入，T3 scene 接线）。
struct MouseUtilsWindowView: View {
    @EnvironmentObject private var mouseUtils: MouseUtilsSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. 一句话描述（P13：.font(.body)）。
            Text(LocalizedStringKey("mouseutils.description"))
                .font(.body)

            // 2. 主按钮（P13：.controlSize(.large) + .borderedProminent——先例 11
            //    ImageResizerWindow :243）。action = session.showRipple()——View.body
            //    @MainActor，无桥接。
            Button(LocalizedStringKey("mouseutils.action.find")) {
                mouseUtils.showRipple()
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)

            // 3. 热键提示（P13：.font(.caption) + .foregroundStyle(.secondary)）。
            Text(LocalizedStringKey("mouseutils.hint.hotkey"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }
}