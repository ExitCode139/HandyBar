import SwiftUI
import HandyBarKit

/// PowerOCR 文本历史窗口（地基⑥ 设计 G2/D3）：最近 32 条文本（最新在前）、
/// 点击重复制**完整原文** + 瞬间高亮确认（无 toast）、清空（无二次确认——
/// §9 owner 裁决先例）、空态文案。窗口标题 = `window.power-ocr.title`。
///
/// 识别本身不经此窗口——全局热键 ⌥⇧O + 拖拽框选覆盖窗（`PowerOCRSession`
/// 接线）。本视图消费 `TextHistoryStore`（environmentObject 注入——history
/// 是独立 ObservableObject，列表需观察其 `entries` 变化）；重复制与控制器
/// copy 闭包共用同一粘贴板写入路径（`PowerOCRSession.copyToPasteboard`
/// 单一出处）。
struct TextHistoryWindow: View {
    @EnvironmentObject private var ocrHistory: TextHistoryStore

    /// 最近一次重复制的文本（瞬间高亮确认用）；identity = 文本本身（store
    /// 保证历史无重复，文本唯一可作身份——镜像调色板 recopied 语义）。
    @State private var recopied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if ocrHistory.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(ocrHistory.entries, id: \.self) { text in
                            row(text)
                        }
                    }
                }
                // 清空按钮仅在有条目时出现（空时无可清；幂等语义不变）。
                Button(LocalizedStringKey("powerocr.history.clear")) {
                    ocrHistory.clear()
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, minHeight: 200)
    }

    // MARK: - 分区

    /// 空态：仅文案键，无 SF Symbol——设计非目标裁决：`text.viewfinder`
    /// 仅作模块身份元数据，不进 UI 渲染（调色板的 `eyedropper` 空态图标
    /// 在 OCR 侧无对应物；builder 记录）。
    private var emptyState: some View {
        Text(LocalizedStringKey("powerocr.history.empty"))
            .font(.callout)
            .foregroundStyle(Color.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 单条文本：截断预览（≤2 行，尾部截断）+ 点击 = 重复制完整原文 +
    /// 瞬间高亮（accent 描边——镜像调色板高亮语义）。
    private func row(_ text: String) -> some View {
        Button {
            recopy(text)
        } label: {
            Text(text)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.accentColor,
                                lineWidth: recopied == text ? 3 : 0)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 行为

    /// 重复制：粘贴板写入经 `PowerOCRSession.copyToPasteboard`（与控制器
    /// copy 闭包单一出处）——**完整原文**（store 存原文，§7.5；预览截断
    /// 仅显示层）。高亮 0.9s 后回落；identity 守卫防旧计时器清掉新高亮
    /// （镜像调色板 recopy）。
    private func recopy(_ text: String) {
        PowerOCRSession.copyToPasteboard(text)
        recopied = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            withAnimation(.easeOut(duration: 0.2)) {
                if self.recopied == text {
                    self.recopied = nil
                }
            }
        }
    }
}