import AppKit
import SwiftUI
import HandyBarKit

/// ⑮ KeyboardManager 设置窗（Phase 3；设计 §4.2 / plan Task 2 Step 2，Hosts 模式）：
/// 零业务逻辑——一切状态来自 `KeyboardManagerSession`（@EnvironmentObject 注入，
/// T3 scene 接线）。
/// ① 启用 toggle（安全默认关；停用 = session disable-only）② 权限状态行（绿/红圆
/// + 授予按钮；tapRunning/lastTapError 如实呈现）③ 映射列表（空态 empty-state；
/// 行 = 源键名 → 目标键名 + 删除钮）④ 添加区（双槽录制：NSEvent 本地 monitor
/// 捕获 keyCode 并消费；「添加」预校验 = 两端已录 + 非自映射 + 表内无重复源——
/// 不合格 disabled；keyCode 越域由 session.addRule → RemapRule.init? 兜底）
/// ⑤ 保留键警告（D6 非阻塞； %@ 键名列表，String(format:) + verbatim 沿
/// LightSwitch/Awake 先例）⑥ 已知限制帮助区（设计 §9 四条：secure input / IME /
/// 修饰键 / 路径档 TCC）。
/// 录制态 = 视图局部 @State（交互态非业务态，session 不感知）；字符串键随本任务
/// 入册 xcstrings（17 键 = 计划 Task 3 表 15 键 + 视图增补 permission.title /
/// status.running；录制中取消复用 hosts.action.cancel 通用文案，不新增键）。
struct KeyboardManagerWindowView: View {
    @EnvironmentObject private var session: KeyboardManagerSession

    // MARK: - 录制状态（视图局部）

    /// nil = 未在录制；非 nil = 正在录制哪个槽。
    @State private var recording: RecordingSlot?
    @State private var sourceKeyCode: Int?
    @State private var targetKeyCode: Int?
    /// NSEvent 本地 monitor 句柄（录制结束 / 视图消失时摘除——PickerOverlayWindow
    /// 先例：不摘则 monitor 泄漏且误触下次录制）。
    @State private var keyMonitor: Any?

    private enum RecordingSlot { case source, target }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            enableRow
            permissionSection
            rulesSection
            reservedWarning
            addSection
            helpSection
        }
        .padding(16)
        .frame(minWidth: 400)
        .onDisappear { stopRecording() }
    }

    // MARK: - ① 启用 toggle

    /// 总开关（安全默认关，Review Focus 6）：Binding 直连 session.setEnabled
    /// （持久化 + tap 拉起/摘除由 session 负责，视图零逻辑）。
    private var enableRow: some View {
        Toggle(isOn: Binding(get: { session.isEnabled },
                             set: { session.setEnabled($0) })) {
            Text(LocalizedStringKey("keyboard-manager.enable"))
        }
    }

    // MARK: - ② 权限状态行

    /// 权限行：绿/红圆镜像 isTrusted（1s 轮询）；未授权 → permission.title +
    /// 授予按钮（showPermissionAlert：activate → request 登记 → NSAlert → 设置
    /// pane）；已授权且 tap 在跑 → status.running。lastTapError = session 诚实
    /// 诊断（英文技术串，verbatim 呈现——不伪造本地化文案； deliberate，报告记）。
    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.isTrusted ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                if session.isTrusted {
                    if session.tapRunning {
                        Text(LocalizedStringKey("keyboard-manager.status.running"))
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                } else {
                    Text(LocalizedStringKey("keyboard-manager.permission.title"))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Button(LocalizedStringKey("keyboard-manager.grant-permission")) {
                        session.showPermissionAlert()
                    }
                }
                Spacer()
            }
            if let tapError = session.lastTapError {
                Text(verbatim: tapError)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    // MARK: - ③ 映射列表

    /// 映射列表：空态 empty-state（沿 Hosts entriesSection 形态）；否则 List 行。
    @ViewBuilder
    private var rulesSection: some View {
        if session.table.rules.isEmpty {
            Text(LocalizedStringKey("keyboard-manager.empty-state"))
                .font(.callout)
                .foregroundStyle(Color.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(session.table.rules, id: \.sourceKeyCode) { rule in
                    ruleRow(rule)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// 单行：源键名 → 目标键名（等宽小字，沿 Hosts 行形态）+ 删除钮（symbol-only
    /// trash——避免新增键；VoiceOver 读 SF Symbol 默认标签）。
    private func ruleRow(_ rule: RemapRule) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(keyName(rule.sourceKeyCode)) → \(keyName(rule.targetKeyCode))")
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button {
                session.removeRule(source: rule.sourceKeyCode)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - ⑤ 保留键警告（D6 非阻塞）

    /// 警告行：表源键与内置 Carbon 热键冲突（tap 改码先于 Carbon 匹配——映射后
    /// 热键行为改变，用户自决，仅警告不阻塞）。%@ = 冲突键名逗号串
    /// （String(format:) + verbatim，沿 LightSwitch/Awake 先例；橙色警示沿
    /// ImageResizer 先例）。
    @ViewBuilder
    private var reservedWarning: some View {
        let conflicts = session.table.conflictsWithReservedKeys()
        if !conflicts.isEmpty {
            Text(verbatim: String(format: Self.reservedWarningFormat,
                                  conflicts.map { keyName($0) }.joined(separator: ", ")))
                .font(.caption)
                .foregroundStyle(Color.orange)
        }
    }

    // MARK: - ④ 添加区

    /// 添加区：双槽录制钮 + 「请按键…」提示（录制中）+ 添加钮（预校验不过
    /// disabled）。
    private var addSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                recordButton(.source)
                recordButton(.target)
                Spacer()
            }
            HStack(spacing: 8) {
                if recording != nil {
                    Text(LocalizedStringKey("keyboard-manager.recording"))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Button(LocalizedStringKey("keyboard-manager.add-rule")) { addRule() }
                    .disabled(!canAddRule)
                Spacer()
            }
        }
    }

    /// 录制钮：空闲 = 录制标签（+ 已录键名后缀，次要色）；录制中 = 取消
    /// （复用 hosts.action.cancel 通用文案——「Cancel/取消」语义通用，避免新增
    /// 键；报告记为 deliberate）。点击 toggle 开始/取消。
    private func recordButton(_ slot: RecordingSlot) -> some View {
        Button {
            toggleRecording(slot)
        } label: {
            if recording == slot {
                Text(LocalizedStringKey("hosts.action.cancel"))
            } else {
                HStack(spacing: 4) {
                    Text(slot == .source
                         ? LocalizedStringKey("keyboard-manager.record-source")
                         : LocalizedStringKey("keyboard-manager.record-target"))
                    if let keyCode = recordedKeyCode(slot) {
                        Text(verbatim: keyName(keyCode))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }
        }
    }

    private func recordedKeyCode(_ slot: RecordingSlot) -> Int? {
        switch slot {
        case .source: return sourceKeyCode
        case .target: return targetKeyCode
        }
    }

    /// 预校验（plan Step 2 钉死三条）：两端已录 + 非自映射（Review Focus 4）+
    /// 表内无重复源（Review Focus 2）。keyCode 合法域 0...127 由 session.addRule
    /// → RemapRule.init? 兜底静默拒绝（物理键录制恒在域内，钮不禁亦不误加）。
    private var canAddRule: Bool {
        guard let source = sourceKeyCode, let target = targetKeyCode else { return false }
        guard source != target else { return false }
        guard session.table.lookup(keyCode: source) == nil else { return false }
        return true
    }

    /// 添加：预校验通过后调 session（引擎再校验兜底）；成功后清空录制槽。
    private func addRule() {
        guard let source = sourceKeyCode, let target = targetKeyCode else { return }
        session.addRule(source: source, target: target)
        sourceKeyCode = nil
        targetKeyCode = nil
    }

    private func toggleRecording(_ slot: RecordingSlot) {
        if recording == slot {
            stopRecording()
        } else {
            startRecording(slot)
        }
    }

    /// 开始录制：先摘旧 monitor（同时只录一槽）→ 本地 monitor 捕获下一 keyDown
    /// 的 keyCode 并 `return nil` 消费（不派发给文本框等控件；PickerOverlayWindow
    /// :532 先例）→ 捕获即结束录制。@State 经捕获的结构体副本写入 = State 存储
    /// 盒引用，跨副本生效（SwiftUI 标准形态）。
    private func startRecording(_ slot: RecordingSlot) {
        stopRecording()
        recording = slot
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch slot {
            case .source: sourceKeyCode = Int(event.keyCode)
            case .target: targetKeyCode = Int(event.keyCode)
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        recording = nil
    }

    // MARK: - ⑥ 已知限制帮助区（设计 §9 四条）

    /// 帮助区：secure input / IME 组字 / 修饰键 v1 不可 remap / 路径档 TCC——
    /// 全部 caption 次要色（沿 Hosts hintRow 形态）。
    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey("keyboard-manager.help.secure-input"))
            Text(LocalizedStringKey("keyboard-manager.help.ime"))
            Text(LocalizedStringKey("keyboard-manager.help.modifiers"))
            Text(LocalizedStringKey("keyboard-manager.help.tcc"))
        }
        .font(.caption)
        .foregroundStyle(Color.secondary)
    }

    // MARK: - 文案辅助

    /// keyCode → 显示名；未知 → "KeyCode N" 兜底（设计 §4.1；Kit KeyName.name
    /// 未知回 nil，视图兜底逻辑在此——非业务逻辑）。
    private func keyName(_ keyCode: Int) -> String {
        KeyName.name(for: keyCode) ?? "KeyCode \(keyCode)"
    }

    /// `keyboard-manager.reserved-warning`（%@ = 冲突键名串）：
    /// `Text(LocalizedStringKey)` 不吃格式化参数，故经 String(format:) + verbatim
    /// 落地（沿 LightSwitch/Awake 先例）。
    private static let reservedWarningFormat = NSLocalizedString(
        "keyboard-manager.reserved-warning",
        comment: "Warning that mapped source keys conflict with HandyBar built-in hotkeys. %@ is the comma-joined list of conflicting key names."
    )
}