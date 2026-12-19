import SwiftUI
import HandyBarKit

/// light-switch 专属窗口（地基⑨ 设计 §6，**J1 两态**）：深/浅 segmented +
/// 错误区 + 状态行。`.auto` 不渲染（R1 spike 裁决 2026-12-19：defaults 写
/// auto 不即时生效 → J1 回退；`setMode(.auto)` UI 不可达；引擎回读 `.auto`
/// 时状态行显「自动」——J1 裁决追加 mode.auto 显示键：写路径回退不豁免
/// 显示路径诚实，A1）。
///
/// 本视图只消费 `LightSwitchController` 公开面；窗口关闭不影响已切换的系统
/// 外观（切换已写入系统；控制器是 app 生命周期 `@StateObject`，接线 T3）。
struct LightSwitchWindowView: View {
    @EnvironmentObject private var lightSwitch: LightSwitchController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. 模式 picker（J1 两态：深/浅）。变更即 setMode，无确认——
            //    与系统设置一致；`selectedMode` 是控制器 UI 意图真源（setMode
            //    成败都更新，控制器语义，测试 7 钉值）。
            Picker(selection: modeBinding) {
                Text(LocalizedStringKey("lightswitch.mode.dark")).tag(AppearanceMode.dark)
                Text(LocalizedStringKey("lightswitch.mode.light")).tag(AppearanceMode.light)
            } label: {
                // §0.3 J1 键表无 picker 标签键（设计 = 仅分段控件 + 状态行）；
                // SwiftUI 无无标签 Picker 初始化器，EmptyView 标签 = 无可见标签。
                EmptyView()
            }
            .pickerStyle(.segmented)

            // 2. 错误区（A1 诚实呈现：lastError 成功即清——控制器语义；
            //    失败如实，不伪造成功）。
            errorSection

            // 3. 状态行（底部次要色小字）：当前外观；nil（未读）或 .auto
            //    （J1 无 auto 词汇）→ unknown。
            statusRow
        }
        .padding(16)
        .frame(minWidth: 320)
        .onAppear { lightSwitch.refresh() }
    }

    // MARK: - 布局分区

    /// 错误区：tccDenied → 授权引导对（红色错误 + 次要色引导）；其余错误 →
    /// 通用 apply 失败文案（A1，不伪造细节）。
    @ViewBuilder
    private var errorSection: some View {
        if let error = lightSwitch.lastError {
            VStack(alignment: .leading, spacing: 4) {
                if case .tccDenied = error {
                    Text(LocalizedStringKey("lightswitch.error.tcc"))
                        .font(.caption)
                        .foregroundStyle(Color.red)
                    Text(LocalizedStringKey("lightswitch.hint.tcc"))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                } else {
                    Text(LocalizedStringKey("lightswitch.error.apply"))
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }
            }
        }
    }

    /// 状态行：可读 → format + 模式名（深/浅/自动三态词汇——J1 裁决追加
    /// auto 显示键）；nil（未读）→ unknown（不伪造）。
    @ViewBuilder
    private var statusRow: some View {
        if let mode = lightSwitch.currentMode, let name = Self.modeName(mode) {
            Text(verbatim: String(format: Self.currentModeFormat, name))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        } else {
            Text(LocalizedStringKey("lightswitch.status.unknown"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    // MARK: - 绑定

    /// picker 绑定：读 `selectedMode`（UI 意图）；写 = `setMode`（变更即生效，
    /// 无确认）。`selectedMode` 为 private(set)，不可直绑——经控制器方法
    /// （沿 Awake 主开关绑定同构：读 @Published / 写公开方法）。
    private var modeBinding: Binding<AppearanceMode> {
        Binding(
            get: { lightSwitch.selectedMode },
            set: { lightSwitch.setMode($0) }
        )
    }

    // MARK: - 状态行格式化

    /// `lightswitch.status.current.format` 用 `%@`/`%1$@`（字符串占位符）：
    /// `Text(LocalizedStringKey)` 不吃格式化参数，故经 String(format:) +
    /// verbatim 落地（沿 Awake 先例）。
    private static let currentModeFormat = NSLocalizedString(
        "lightswitch.status.current.format",
        comment: "Status line showing the currently applied appearance. %@ is the mode name."
    )

    /// 模式名（本地化，状态行用）：深/浅/自动三态词汇——J1 裁决追加
    /// `lightswitch.mode.auto` 显示键（写路径不渲染 auto，显示路径诚实，
    /// A1）。返回类型保持 Optional：statusRow if-let 链结构不动
    /// （currentMode nil → unknown 仍走该分支）。
    private static func modeName(_ mode: AppearanceMode) -> String? {
        switch mode {
        case .dark:
            return NSLocalizedString("lightswitch.mode.dark",
                                    comment: "Segmented picker option: dark appearance.")
        case .light:
            return NSLocalizedString("lightswitch.mode.light",
                                    comment: "Segmented picker option: light appearance.")
        case .auto:
            return NSLocalizedString("lightswitch.mode.auto",
                                    comment: "Status line mode name for automatic appearance (display only; the picker does not render it).")
        }
    }
}