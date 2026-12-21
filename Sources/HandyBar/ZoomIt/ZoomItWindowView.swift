import SwiftUI

/// zoomit 专属窗口（T2，P13）：描述 → 开始放大按钮 → 热键提示。
///
/// 按钮与 ⌥⇧Z 热键是同一动作（session.startZoom）的两条路径；本视图只消费
/// `ZoomItSession` 公开面（先例 17 同构：@EnvironmentObject 注入，T3 scene 接线）。
struct ZoomItWindowView: View {
    @EnvironmentObject private var zoomIt: ZoomItSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. 一句话描述（P13：.font(.body)）。
            Text(LocalizedStringKey("zoomit.description"))
                .font(.body)

            // 2. 主按钮（P13：.controlSize(.large) + .borderedProminent——先例 17
            //    MouseUtilsWindowView :19–23）。action = session.startZoom()——
            //    View.body @MainActor，无桥接。
            Button(LocalizedStringKey("zoomit.action.start")) {
                zoomIt.startZoom()
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)

            // 3. 热键提示（P13：.font(.caption) + .foregroundStyle(.secondary)）。
            Text(LocalizedStringKey("zoomit.hint.hotkey"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }
}