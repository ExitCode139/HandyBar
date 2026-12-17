import SwiftUI
import HandyBarKit

/// awake 独立窗口（地基④ 设计 §3）：主开关 + 时长选择（含自定义哨兵）
/// + 剩余行 + 显示器睡眠开关 + 状态行。已知限制文案不进 UI（范围控制，
/// 记录于设计文档 §8）。
///
/// 本视图只消费 `AwakeController` 公开面；窗口关闭不影响激活态——
/// 控制器是 app 生命周期 `@StateObject`（语义边界 §5 / D7）。
struct AwakeWindowView: View {
    @EnvironmentObject private var awake: AwakeController

    /// 时长 picker 的本地选项：`AwakeDuration` 无 custom 案例，picker 绑
    /// 本地枚举（D1）；custom 哨兵只展开分钟输入框，不立即 selectDuration。
    private enum DurationOption: Hashable {
        case indefinite
        case m30
        case m60
        case m120
        case custom
    }

    /// picker 当前选中项：只在用户交互时写入控制器；控制器状态变化
    /// （激活/定时/到期）时由 `syncPickerSelection` 同步回来，
    /// 避免双源漂移（picker 显示以控制器为准）。
    @State private var pickerSelection: DurationOption = .indefinite
    /// 自定义分钟输入原文。
    @State private var customMinutes = ""
    /// 输入框可见性 = picker 显示「自定义」⇔ 输入框可见（不变量，修复设计 D-F2）：
    /// 提交后不收起（值留存即反馈）；关窗重开经 onAppear 同步自动展开并带出当前值。
    private var showCustomInput: Bool { pickerSelection == .custom }
    /// 自定义输入是否非法（行内红色错误，不生效）。
    @State private var customError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. 主开关：开 → activate / 关 → deactivate（幂等，契约 §1）。
            Toggle(LocalizedStringKey("awake.toggle.label"), isOn: mainToggleBinding)

            // 2. 时长选择 + 自定义输入。
            durationSection

            // 3. 剩余行（仅激活且定时；D5：此行即定时状态行，无独立键）。
            if let remaining = awake.remaining {
                Text(verbatim: String(format: Self.remainingFormat,
                                      Self.formatRemaining(remaining)))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }

            // 4. 显示器睡眠开关：直通控制器；激活中实时重建断言集
            //    （契约 §6 / 语义边界 §6，重建失败 → 状态诚实回 inactive）。
            Toggle(LocalizedStringKey("awake.allowDisplaySleep"), isOn: displaySleepBinding)

            // 5. 状态行（底部次要色小字）：错误优先（A1 诚实呈现）；
            //    定时状态已由剩余行承载（D5）。
            statusRow
        }
        .padding(16)
        .frame(minWidth: 320)
        .onAppear { syncPickerSelection() }
        .onChange(of: pickerSelection) { _, option in
            handlePickerChange(option)
        }
        .onChange(of: awake.activeDuration) { _, _ in
            syncPickerSelection()
        }
    }

    // MARK: - 布局分区

    /// 时长 picker（menu 风格，五选项）+ 自定义分钟输入（selection 为
    /// custom 时出现，D1）。
    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(LocalizedStringKey("awake.duration.label"),
                   selection: $pickerSelection) {
                Text(LocalizedStringKey("awake.duration.indefinite")).tag(DurationOption.indefinite)
                Text(LocalizedStringKey("awake.duration.30m")).tag(DurationOption.m30)
                Text(LocalizedStringKey("awake.duration.60m")).tag(DurationOption.m60)
                Text(LocalizedStringKey("awake.duration.120m")).tag(DurationOption.m120)
                Text(LocalizedStringKey("awake.duration.custom")).tag(DurationOption.custom)
            }
            .pickerStyle(.menu)

            if showCustomInput {
                TextField(LocalizedStringKey("awake.duration.custom.placeholder"),
                          text: $customMinutes)
                    .onSubmit { commitCustom() }
                Text(LocalizedStringKey("awake.duration.custom.hint"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                if customError {
                    Text(LocalizedStringKey("awake.duration.custom.error"))
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }
            }
        }
    }

    /// 状态行：lastError 优先（红色，A1 不伪造成功）→ 未激活 → 激活无限期；
    /// 激活定时无独立行（剩余行承载，D5）。
    @ViewBuilder
    private var statusRow: some View {
        if awake.lastError != nil {
            Text(LocalizedStringKey("awake.error.acquire"))
                .font(.caption)
                .foregroundStyle(Color.red)
        } else if !awake.isActive {
            Text(LocalizedStringKey("awake.status.inactive"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        } else if awake.expiresAt == nil {
            Text(LocalizedStringKey("awake.status.active.indefinite"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    // MARK: - 绑定

    /// 主开关绑定：读 `isActive`；写 = activate / deactivate。
    /// 激活前静默提交：自定义输入框若有**有效**值，先写入再激活，使激活采用
    /// 自定义时长（防「填了分钟未按回车就勾选 → 激活用旧时长、UI 却仍显示自定义」
    /// 的漂移）。空/无效 → 静默跳过、**不**弹错误（用户可能尚未填完）；picker 的
    /// 自定义显示由防冲掉守卫（setPickerSelection）保住，待其补填提交。
    private var mainToggleBinding: Binding<Bool> {
        Binding(
            get: { awake.isActive },
            set: { newValue in
                if newValue {
                    if pickerSelection == .custom,
                       let minutes = Int(customMinutes.trimmingCharacters(in: .whitespaces)),
                       (AwakeDuration.minMinutes...AwakeDuration.maxMinutes).contains(minutes) {
                        awake.selectDuration(.minutes(minutes))
                    }
                    awake.activate()
                } else {
                    awake.deactivate()
                }
            }
        )
    }

    /// 显示器睡眠绑定：直通 `setAllowDisplaySleep`（未激活仅记录开关；
    /// 激活中重建断言集，契约 §6）。
    private var displaySleepBinding: Binding<Bool> {
        Binding(
            get: { awake.allowDisplaySleep },
            set: { awake.setAllowDisplaySleep($0) }
        )
    }

    // MARK: - picker ↔ 控制器同步（D1 / 防双源漂移）

    /// 用户交互入口：预设选项 → selectDuration（带防回声守卫）；
    /// custom 哨兵 → 仅展开输入框，不立即 selectDuration（D1）。
    private func handlePickerChange(_ option: DurationOption) {
        customError = false
        switch option {
        case .indefinite:
            guard awake.selectedDuration != .indefinite else { return }
            awake.selectDuration(.indefinite)
        case .m30: applyPreset(30)
        case .m60: applyPreset(60)
        case .m120: applyPreset(120)
        case .custom:
            // 输入框可见性由 pickerSelection 派生（D-F2），此处无需动作；
            // 重选同值场景（onChange 不触发）由派生值天然覆盖——卡死消失。
            break
        }
    }

    /// 预设分钟写入：控制器已持有该时长则跳过（防回声——同步回写
    /// pickerSelection 会再触发 onChange；无守卫时「激活中打开窗口」
    /// 会把定时倒计时重置为满时长）。
    private func applyPreset(_ minutes: Int) {
        guard awake.selectedDuration != .minutes(minutes) else { return }
        awake.selectDuration(.minutes(minutes))
    }

    /// D1 自定义提交：整数 ∈ 1...1440 → selectDuration + 清错误；输入框
    /// 保持可见（D-F2，值留存即反馈）；否则行内红色错误，不生效（控制器另有防御钳制，契约 §3）。
    private func commitCustom() {
        guard let minutes = Int(customMinutes.trimmingCharacters(in: .whitespaces)),
              (AwakeDuration.minMinutes...AwakeDuration.maxMinutes).contains(minutes) else {
            customError = true
            return
        }
        customError = false
        awake.selectDuration(.minutes(minutes))
    }

    /// 控制器状态 → picker 显示（控制器为真源）：激活中用 activeDuration，
    /// 未激活用 selectedDuration；非预设分钟落到 custom 哨兵并带出当前值。
    /// 只写 pickerSelection / customMinutes；输入框可见性由 pickerSelection
    /// 派生（D-F2），同步无需管理收起。
    private func syncPickerSelection() {
        let duration: AwakeDuration
        if awake.isActive {
            guard let active = awake.activeDuration else { return }
            duration = active
        } else {
            duration = awake.selectedDuration
        }
        switch duration {
        case .indefinite:
            setPickerSelection(.indefinite)
        case .minutes(30):
            setPickerSelection(.m30)
        case .minutes(60):
            setPickerSelection(.m60)
        case .minutes(120):
            setPickerSelection(.m120)
        case .minutes(let minutes):
            pickerSelection = .custom
            customMinutes = String(minutes)
        }
    }

    /// 防冲掉守卫（owner 验收：选「自定义」→ 勾选「保持系统唤醒」→「自定义」跳走）。
    /// 根因：custom 哨兵是纯视图态——选中它不写控制器 `selectedDuration`（D1），
    /// 此刻并无「自定义时长」值存在；激活用旧时长，同步随即把 picker 冲回旧值。
    /// 守卫：用户停在「自定义」（分钟待输入/已提交）时，控制器侧的预设/无限期
    /// 不得改写 picker 显示。控制器仍为真源——状态行/剩余行照常反映实际生效
    /// 时长，不伪造；此处只保住用户的自定义编辑态，待其提交分钟或改选其他项。
    private func setPickerSelection(_ option: DurationOption) {
        if pickerSelection == .custom && option != .custom { return }
        pickerSelection = option
    }

    // MARK: - 剩余时间格式化

    /// 剩余秒 → 展示文本：≥1 小时 → `h:mm:ss`（如 `1:30:00`），
    /// 否则 `mm:ss`（如 `47:12`）。
    static func formatRemaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// `awake.remaining.format` 用 `%1$@`（字符串占位符）：
    /// `Text(LocalizedStringKey)` 不吃格式化参数，故经 String(format:)
    /// + verbatim 落地（D5 注记）。comment 与 xcstrings 逐字一致。
    private static let remainingFormat = NSLocalizedString(
        "awake.remaining.format",
        comment: "Status line while a timed duration is running. %1$@ is the remaining-time text."
    )
}
