import AppKit
import SwiftUI
import HandyBarKit

/// Launcher 浮动面板（⑭ 设计 §5）：可成 key 的 NSPanel（沿 ZoomItOverlayWindow
/// 先例三 override——canBecomeKey true / canBecomeMain false / hidesOnDeactivate
/// false 双写）。几何/层级由 LauncherSession 编排。
final class LauncherPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }
}

// MARK: - 面板内容视图

/// Launcher 面板内容（⑭ T2）：搜索区 + 内容区三态（空查询提示 / 无匹配 / 结果行）。
/// 面板复用（session 持单窗）→ onAppear 不重触发；每次 show 重新聚焦靠 showCount
/// 递增驱动（设计 §5）。键处理容器级（macOS 14+ .onKeyPress）；TextField 对
/// return/escape 的吞键风险以 onSubmit / .onExitCommand 兜底（见各注释，GUI 验收
/// 第 7 项核实）。
struct LauncherPanelView: View {
    @EnvironmentObject private var launcher: LauncherSession
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
            Divider()
            contentArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 键处理（设计 §5，容器级）：↑↓ 移动选中（session clamp 不环绕）/ ↵ 启动
        // 选中 / Esc 收起。
        .onKeyPress(.upArrow) {
            launcher.moveSelection(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            launcher.moveSelection(1)
            return .handled
        }
        .onKeyPress(.return) {
            launcher.launchSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            launcher.hide()
            return .handled
        }
        // plan B 兜底（brief 已知风险：聚焦 TextField 可能吞 return/escape）：Esc
        // 另走 .onExitCommand。与 onKeyPress(.escape) 双触发安全——hide() 有
        // isVisible 守卫，二次调用 no-op。
        .onExitCommand {
            launcher.hide()
        }
        // 自动聚焦：面板复用 → onAppear 不重触发；showCount 每次 show 递增
        // （设计 §5）→ onChange 重新聚焦。
        .onAppear { searchFocused = true }
        .onChange(of: launcher.showCount) { _, _ in searchFocused = true }
    }

    // MARK: - 搜索区

    /// query 为 @Published private(set) → 不能 $launcher.query；自定义 Binding 直通
    /// update(query:)（每键击即触发 rank + 选中复位 + 面板高度重算——设计 §5）。
    /// onSubmit = return 的 plan B 兜底（见容器 onExitCommand 注释）；与
    /// onKeyPress(.return) 双触发安全——launchSelected 二次调用被 hide() 清空的
    /// results 守卫挡住，绝不二次启动。
    private var searchField: some View {
        TextField("", text: Binding(get: { launcher.query },
                                    set: { launcher.update(query: $0) }),
                  prompt: Text(LocalizedStringKey("launcher.search.placeholder")))
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .focused($searchFocused)
            .onSubmit { launcher.launchSelected() }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }

    // MARK: - 内容区三态（设计 §5）

    @ViewBuilder
    private var contentArea: some View {
        if launcher.query.trimmingCharacters(in: .whitespaces).isEmpty {
            // 空查询 → 提示文案（launcher.empty-query）。
            Text(LocalizedStringKey("launcher.empty-query"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else if launcher.results.isEmpty {
            // 查询非空但无匹配 → 无匹配文案（launcher.no-matches）。
            Text(LocalizedStringKey("launcher.no-matches"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            // 结果行——**非惰性** VStack（R1 auto-height 先例：面板高由 session 按
            // 结果数重算，List/LazyVStack 惰性渲染与定高几何冲突）。行高 24 图标 +
            // 上下 padding 7×2 = 38 + 间距 2 = 40/行（对齐 panelHeight 的 40/行）。
            VStack(spacing: 2) {
                ForEach(launcher.results.indices, id: \.self) { index in
                    LauncherResultRow(app: launcher.results[index],
                                      isSelected: launcher.selectedIndex == index)
                        .onTapGesture { launcher.selectAndLaunch(index: index) }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - 结果行

/// 结果行（⑭ T2）：24pt 图标 + 名称；选中行背景沿面板 hover idiom
/// （Color.secondary.opacity(0.15) 圆角 6——HandyBarPanelView :167 同款）。图标
/// onAppear 懒加载（L6：加载前一帧空白可接受）。行点击 = 选中 + 启动（手势由父
/// 挂——本行保持哑视图）。
struct LauncherResultRow: View {
    let app: LauncherApp
    let isSelected: Bool

    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                } else {
                    Color.clear  // 图标加载前一帧空白（L6）
                }
            }
            .frame(width: 24, height: 24)
            .onAppear { icon = NSWorkspace.shared.icon(forFile: app.url.path) }
            // 索引身份复用守卫：查询变化致同索引换 app 时行视图复用、onAppear 不再
            // 触发 → 图标须随 app.url 重载（否则旧 app 图标滞留）。
            .onChange(of: app.url) { _, newURL in
                icon = NSWorkspace.shared.icon(forFile: newURL.path)
            }
            Text(app.name)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.secondary.opacity(0.15) : .clear)
        )
        .contentShape(Rectangle())
    }
}