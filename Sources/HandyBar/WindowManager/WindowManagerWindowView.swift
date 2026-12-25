import SwiftUI
import HandyBarKit

/// ⑯ Window Manager 设置窗（Phase 4；plan Task 2 Step 2 / 设计 §6）：
/// Hosts/⑮ 模式——视图零业务逻辑，状态与命令全走 `WindowManagerSession`
/// （@EnvironmentObject 注入；T3 面板接线提供）。
struct WindowManagerWindowView: View {
    @EnvironmentObject private var session: WindowManagerSession

    // MARK: - 格式化文案（视图侧 static 副本——session 持同键副本）

    /// `window-manager.target.format`（%@ = 应用名）——Text(LocalizedStringKey)
    /// 不吃格式化参数，沿 Hosts/Awake 先例 String(format:) + verbatim。
    private static let targetFormat = NSLocalizedString(
        "window-manager.target.format",
        comment: "Target app line. %@ is the name of the app whose windows are listed."
    )

    /// `window-manager.frame.format`（%1$@×%2$@ @ (%3$@, %4$@)——宽/高/x/y）。
    private static let frameFormat = NSLocalizedString(
        "window-manager.frame.format",
        comment: "Window frame summary. Four %@ are width, height, x position and y position in points."
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            targetSection
            permissionSection
            windowsSection
            helpSection
        }
        .padding(16)
        .frame(minWidth: 420)
        .onAppear {
            // D2：列表 = 打开时快照——仅列表空时拉取（targetApp nil → refresh 为
            // no-op）；此后只随手动「刷新」钮（不自动刷新，避免列表跳变）。
            if session.windows.isEmpty {
                session.refresh()
            }
        }
    }

    // MARK: - ① 目标行

    /// 目标行：targetApp 名 +「刷新」钮（D2 手动刷新）；nil → no-target 空态
    /// （HandyBar 自己 frontmost / 刚启动——用户切目标 app 或激活通知补齐）。
    private var targetSection: some View {
        HStack(spacing: 8) {
            if let target = session.targetApp {
                Text(verbatim: String(format: Self.targetFormat, target.name))
                Spacer()
                Button(LocalizedStringKey("window-manager.refresh")) {
                    session.refresh()
                }
            } else {
                Text(LocalizedStringKey("window-manager.no-target"))
                    .font(.callout)
                    .foregroundStyle(Color.secondary)
                Spacer()
            }
        }
    }

    // MARK: - ② 权限行（D9 ⑮ 模板同构）

    /// 权限行：绿/红圆镜像 isTrusted（1s 轮询）；未授权 → permission.title +
    /// 授予按钮（showPermissionAlert：activate → request 登记 → NSAlert →
    /// Accessibility pane）；lastError = session 诚实诊断（verbatim——不伪造
    /// 本地化文案；⑮ lastTapError 同旨）。
    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.isTrusted ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                if !session.isTrusted {
                    Text(LocalizedStringKey("window-manager.permission.title"))
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                    Button(LocalizedStringKey("window-manager.grant-permission")) {
                        session.showPermissionAlert()
                    }
                }
                Spacer()
            }
            if let lastError = session.lastError {
                Text(verbatim: lastError)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    // MARK: - ③ 窗口列表

    /// 窗口列表：无目标 → EmptyView（no-target 空态归 targetSection）；目标无
    /// 标准窗口 → empty-state；否则 List 行（打开时快照，D2）。
    @ViewBuilder
    private var windowsSection: some View {
        if session.targetApp != nil {
            if session.windows.isEmpty {
                Text(LocalizedStringKey("window-manager.empty-state"))
                    .font(.callout)
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(session.windows) { window in
                        windowRow(window)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    /// 单行：标题（空 → untitled + " #index" 兜底）+ frame 摘要（等宽小字——
    /// Hosts 行形态）+ 4 按钮（左半/右半/最大化/撤销）；撤销钮仅 hasHistory 时
    /// 启用（D8）；degraded → 整行标灰禁用（D7——几何不可读，贴靠无意义）；
    /// 行下 snapStatus verbatim 状态行（D4 如实呈现——成功/被夹/被拒均显读回值）。
    private func windowRow(_ window: WindowSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(verbatim: titleText(window))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                // Note-3a 裁决（评审 fixup）：degraded → 破折号占位——几何不可读，
                // 不显误导性的「0×0 @ (0, 0)」（em dash 排版符号，无本地化需求）。
                Text(verbatim: window.degraded ? "—" : frameSummary(window))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.secondary)
                Button(LocalizedStringKey("window-manager.snap.left")) {
                    session.snap(window: window, target: .leftHalf)
                }
                .controlSize(.small)
                Button(LocalizedStringKey("window-manager.snap.right")) {
                    session.snap(window: window, target: .rightHalf)
                }
                .controlSize(.small)
                Button(LocalizedStringKey("window-manager.snap.maximize")) {
                    session.snap(window: window, target: .maximize)
                }
                .controlSize(.small)
                Button(LocalizedStringKey("window-manager.undo")) {
                    session.undo(window: window)
                }
                .controlSize(.small)
                .disabled(!session.hasHistory(for: window))
            }
            .foregroundStyle(window.degraded ? Color.secondary : Color.primary)
            if let status = session.snapStatus[window.identityKey] {
                Text(verbatim: status)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
        .padding(.vertical, 2)
        .disabled(window.degraded)
    }

    // MARK: - ④ 帮助区

    /// 帮助区：DisclosureGroup「贴靠原理与限制」+ 设计 §6 八条（全 caption 次要色
    /// ——⑮ helpSection 形态；默认折叠——八条展开过长）。
    private var helpSection: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey("window-manager.help.propose"))
                Text(LocalizedStringKey("window-manager.help.fullscreen"))
                Text(LocalizedStringKey("window-manager.help.space"))
                Text(LocalizedStringKey("window-manager.help.stage"))
                Text(LocalizedStringKey("window-manager.help.built-in-tiling"))
                Text(LocalizedStringKey("window-manager.help.tcc"))
                Text(LocalizedStringKey("window-manager.help.no-hotkey"))
                Text(LocalizedStringKey("window-manager.help.identity"))
            }
            .font(.caption)
            .foregroundStyle(Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            Text(LocalizedStringKey("window-manager.help.title"))
        }
    }

    // MARK: - 文案辅助

    /// 行名：空标题 → untitled + " #\(index)" 兜底（index 快照内唯一——plan Step 2 钉死）。
    private func titleText(_ window: WindowSnapshot) -> String {
        if window.title.isEmpty {
            return NSLocalizedString(
                "window-manager.untitled",
                comment: "Fallback name for a window whose title is empty. Followed by its window number."
            ) + " #\(window.index)"
        }
        return window.title
    }

    /// 几何摘要：宽×高 @ (x, y)——数值 %.0f locale-neutral。
    private func frameSummary(_ window: WindowSnapshot) -> String {
        String(format: Self.frameFormat,
               String(format: "%.0f", window.frame.width),
               String(format: "%.0f", window.frame.height),
               String(format: "%.0f", window.frame.x),
               String(format: "%.0f", window.frame.y))
    }
}