import SwiftUI
import HandyBarKit

/// ColorPicker 历史调色板窗口（地基⑤ 设计 D3/G2）：最近 32 色块（最新在前）、
/// 点击重复制 + 瞬间高亮确认（无 toast、无新键——D3）、清空（无二次确认——
/// §9 裁决）、空态文案。窗口标题 = `window.color-picker.title`。
///
/// 取色本身不经此窗口——全局热键 ⌥⇧C + 覆盖窗（`ColorPickerSession` 接线）。
/// 本视图消费 `ColorHistoryStore`（environmentObject 注入——history 是独立
/// ObservableObject，网格需观察其 `entries` 变化）；重复制与控制器 commit 的
/// copy 闭包共用同一粘贴板写入路径（`ColorPickerSession.copyToPasteboard`
/// 单一出处；Kit copy 闭包私有且冻结）+ `ColorHex.string` hex 单一出处。
struct ColorPaletteWindow: View {
    @EnvironmentObject private var colorHistory: ColorHistoryStore

    /// 色块网格列数（builder 裁决）：adaptive 最小 76pt——默认窗宽 360pt
    /// （内容宽 328pt）恰好 4 列，更宽窗口自动增列。
    private static let columns = [GridItem(.adaptive(minimum: 76), spacing: 8)]

    /// 最近一次重复制的色块（瞬间高亮确认用）；identity = RGBA（store 保证
    /// 历史无重复，色块身份稳定）。
    @State private var recopied: RGBA?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if colorHistory.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: Self.columns, spacing: 10) {
                        ForEach(colorHistory.entries, id: \.self) { rgba in
                            swatch(rgba)
                        }
                    }
                }
                // 清空按钮仅在有条目时出现（空时无可清；幂等语义不变）。
                Button(LocalizedStringKey("colorpicker.palette.clear")) {
                    colorHistory.clear()
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, minHeight: 200)
    }

    // MARK: - 分区

    /// 空态：模块同款 SF Symbol（设计 §2：`eyedropper`）+ 文案键。
    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "eyedropper")
                .font(.system(size: 28))
                .foregroundStyle(Color.secondary)
            Text(LocalizedStringKey("colorpicker.palette.empty"))
                .font(.callout)
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 单个色块：色样（圆角色块 + 细描边衬浅色）+ hex 等宽小字；点击 =
    /// 重复制 + 瞬间高亮（accent 描边 + 轻微放大）。
    private func swatch(_ rgba: RGBA) -> some View {
        Button {
            recopy(rgba)
        } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(color(for: rgba))
                    .frame(height: 44)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.accentColor,
                                    lineWidth: recopied == rgba ? 3 : 0)
                    )
                    .scaleEffect(recopied == rgba ? 1.06 : 1)
                Text(verbatim: ColorHex.string(from: rgba))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 行为

    /// 重复制：hex 经 `ColorHex.string`（与 commit 单一出处）→ 粘贴板写入经
    /// `ColorPickerSession.copyToPasteboard`（与控制器 copy 闭包单一出处）。
    /// 高亮 0.9s 后回落；identity 守卫防旧计时器清掉新 highlights。
    private func recopy(_ rgba: RGBA) {
        ColorPickerSession.copyToPasteboard(ColorHex.string(from: rgba))
        recopied = rgba
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            withAnimation(.easeOut(duration: 0.2)) {
                if self.recopied == rgba {
                    self.recopied = nil
                }
            }
        }
    }

    /// 原始像素字节按 sRGB 解释显示——不做色彩转换（设计 §7.5 原始值裁决：
    /// hex = 原始值；alpha 不参与，与 ColorHex 契约一致）。
    private func color(for rgba: RGBA) -> Color {
        Color(.sRGB,
              red: Double(rgba.r) / 255.0,
              green: Double(rgba.g) / 255.0,
              blue: Double(rgba.b) / 255.0)
    }
}