import SwiftUI
import AppKit
import HandyBarKit
import UniformTypeIdentifiers

/// PowerRename 窗口（地基⑦ 设计 D1/D4）：规则区 + 文件入口 + 预览表 + 底部操作栏。
/// 零业务逻辑——所有计数/状态来自 `PowerRenameController`（A1：失败计数如实来自
/// summary，细节已由 planner 逐条 Logger）。窗口标题/scene 接线在 T5
/// （`window.power-rename.title`，720×540 P16）；本视图经 environmentObject
/// 消费控制器（T5 注入）。
struct PowerRenameWindow: View {
    @EnvironmentObject private var controller: PowerRenameController
    @State private var showConfirmDialog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ruleSection
            fileEntryRow
            previewSection
            bottomBar
        }
        .padding(16)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - 规则区

    /// 规则区：查找/替换输入 + 正则开关。items 为控制器计算属性（P11）——
    /// rule 变化即整表重算，天然实时预览。regex 开启显示 $1 提示；find 为空
    /// 显示 rule.empty 提示（P6，同时 Apply 禁用）。
    private var ruleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(LocalizedStringKey("powerrename.find.label"),
                          text: $controller.rule.find)
                TextField(LocalizedStringKey("powerrename.replace.label"),
                          text: $controller.rule.replace)
            }
            Toggle(LocalizedStringKey("powerrename.regex.label"),
                   isOn: $controller.rule.useRegex)
            if controller.rule.useRegex {
                Text(LocalizedStringKey("powerrename.regex.hint"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            if controller.rule.find.isEmpty {
                Text(LocalizedStringKey("powerrename.rule.empty"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    // MARK: - 文件入口

    /// 文件入口行：添加文件/选择文件夹按钮（NSOpenPanel P17）+ 拖拽提示
    /// （整窗 `.onDrop`，Upscaler 先例）。
    private var fileEntryRow: some View {
        HStack(spacing: 8) {
            Button(LocalizedStringKey("powerrename.add.files")) {
                addViaPanel(directoriesAllowed: false)
            }
            Button(LocalizedStringKey("powerrename.add.folder")) {
                addViaPanel(directoriesAllowed: true)
            }
            Spacer()
            Text(LocalizedStringKey("powerrename.drop.hint"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    /// NSOpenPanel（P17）：文件面板 = canChooseFiles + 多选；文件夹面板 =
    /// canChooseDirectories（canChooseFiles=false）。返回 URLs 统一走
    /// `controller.addFiles`——目录枚举/包目录忽略全在控制器内（P4）。
    private func addViaPanel(directoriesAllowed: Bool) {
        let panel = NSOpenPanel()
        if directoriesAllowed {
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
        } else {
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = true
        }
        if panel.runModal() == .OK {
            controller.addFiles(panel.urls)
        }
    }

    // MARK: - 预览区

    /// 预览区（P18）：表头 + 两列旧名 → 新名 + 行尾状态词/删除；files 为空
    /// → 空态文案（empty）。
    @ViewBuilder
    private var previewSection: some View {
        if controller.files.isEmpty {
            Text(LocalizedStringKey("powerrename.empty"))
                .font(.callout)
                .foregroundStyle(Color.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedStringKey("powerrename.preview.header"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.secondary)
                List {
                    // items 与 files 逐位对应（plan 按 files 顺序 1:1 产出）→
                    // 行索引即 removeFiles 的文件索引（P14）。
                    ForEach(Array(controller.items.enumerated()), id: \.element.id) { index, item in
                        previewRow(index: index, item: item)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    /// 单条预览行：旧 basename → 新 basename + 状态词（P15 着色）+ 行尾删除
    /// 按钮（P14 trash）。ruleError/invalid 空名行 newName 为空（T1 契约）→
    /// 省略箭头段，只显旧名 + 状态词。
    private func previewRow(index: Int, item: RenameItem) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: item.oldURL.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            if !item.newName.isEmpty {
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                Text(verbatim: item.newName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            statusLabel(item.status)
            Button {
                controller.removeFiles(at: IndexSet(integer: index))
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            // 无障碍标签复用 Upscaler 先例键（controller 裁决：通用动作词语义
            // 中性，不为此追加键——Remove/移除对删除按钮贴切）。
            .accessibilityLabel(Text(LocalizedStringKey("upscaler.action.remove")))
        }
        .padding(.vertical, 2)
    }

    /// 状态词（P15 着色）：ready 无状态词（默认色即「可应用」）；其余四态各
    /// 对应一个本地化键——noChange .secondary / conflict .orange /
    /// invalid+ruleError .red。
    @ViewBuilder
    private func statusLabel(_ status: RenameStatus) -> some View {
        switch status {
        case .ready:
            EmptyView()
        case .noChange:
            Text(LocalizedStringKey("powerrename.status.nochange"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        case .conflict:
            Text(LocalizedStringKey("powerrename.status.conflict"))
                .font(.caption)
                .foregroundStyle(Color.orange)
        case .invalid:
            Text(LocalizedStringKey("powerrename.status.invalid"))
                .font(.caption)
                .foregroundStyle(Color.red)
        case .ruleError:
            Text(LocalizedStringKey("powerrename.status.ruleerror"))
                .font(.caption)
                .foregroundStyle(Color.red)
        }
    }

    // MARK: - 底部操作栏

    /// 底部操作栏：Apply（禁用条件 = 无 ready 项 || find 为空）→ 确认对话框
    /// （P12）；summary 非 nil → inline banner（P13）；canUndo → 撤销按钮。
    @ViewBuilder
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = controller.summary {
                summaryBanner(summary)
            }
            HStack(spacing: 10) {
                Button(LocalizedStringKey("powerrename.apply")) {
                    showConfirmDialog = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canApply)
                .confirmationDialog(
                    LocalizedStringKey("powerrename.confirm.title"),
                    isPresented: $showConfirmDialog
                ) {
                    Button(LocalizedStringKey("powerrename.apply")) {
                        controller.applyReady()
                    }
                    // Cancel 键复用 Upscaler 先例（controller 裁决 a：通用动作词
                    // 语义中性；仓库已有跨模块复用先例 HandyBarApp → colorpicker.*）。
                    Button(LocalizedStringKey("upscaler.action.cancel"), role: .cancel) { }
                } message: {
                    Text(verbatim: String(format: Self.confirmMessageFormat,
                                          readyCount, skippedCount))
                }

                if controller.canUndo {
                    Button(LocalizedStringKey("powerrename.undo")) {
                        controller.undoLastBatch()
                    }
                }
                Spacer()
            }
        }
    }

    /// 汇总 banner（P13）：计数如实来自 `controller.summary`（A1）。中性底色
    /// ——结果混合（成功/跳过/失败），不做情绪化着色。
    private func summaryBanner(_ summary: RenameSummary) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.secondary)
            Text(verbatim: String(format: Self.summaryMessageFormat,
                                  summary.renamed, summary.skipped, summary.failed))
                .font(.caption)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 拖拽（Upscaler 先例照抄）

    /// 载入全部 drop provider 的文件 URL 后交控制器——目录枚举/包忽略/去重
    /// 全在 `controller.addFiles` 内（P2/P4）。
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                controller.addFiles(urls)
            }
        }
        return true
    }

    /// 单个 drop 项 → 文件 URL（`public.file-url` provider 交付 `URL` 或其
    /// UTF-8 `Data`）。
    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - 计数（brief 钉值：确认对话框两占位符）

    /// ready 项数；skipped = 其余项数（P12）。
    private var readyCount: Int { controller.items.filter { $0.status == .ready }.count }
    private var skippedCount: Int { controller.items.count - readyCount }

    /// Apply 禁用条件（brief 钉值）：无 ready 项 || find 为空（P6）。
    private var canApply: Bool { !controller.rule.find.isEmpty && readyCount > 0 }

    /// 格式化键消费模式沿项目先例（UpscalerWindow/HandyBarPanelView/SettingsView）：
    /// `NSLocalizedString` + `String(format:)` + `Text(verbatim:)`。
    private static let confirmMessageFormat = NSLocalizedString(
        "powerrename.confirm.message",
        comment: "Confirmation dialog body. First %lld is the number of items that will be renamed; second %lld is the number of items that will be skipped."
    )
    private static let summaryMessageFormat = NSLocalizedString(
        "powerrename.summary.message",
        comment: "Inline result banner after apply/undo. %lld = renamed count, %lld = skipped count, %lld = failed count."
    )
}