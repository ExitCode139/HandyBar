import SwiftUI
import AppKit
import HandyBarKit
import UniformTypeIdentifiers

/// ImageResizer 窗口（地基⑧ 设计 D1/D4）：规格区 + 文件入口 + 预览表 + 底部操作栏。
/// 零业务逻辑——所有计数/状态来自 `ImageResizerController`（A1：summary 计数如实；
/// 像素串来自 item.sourceSize/targetSize）。窗口标题/scene 接线在 T5
/// （`window.image-resizer.title`，720×540 P17）；本视图经 environmentObject
/// 消费控制器（T5 注入）。
struct ImageResizerWindow: View {
    @EnvironmentObject private var controller: ImageResizerController
    @State private var showConfirmDialog = false

    /// 自定义宽/高输入（P21：视图层状态；有效 → 写 spec，无效 → 不写 +
    /// inline 红提示 + Apply 禁用）。
    @State private var customWidthText = ""
    @State private var customHeightText = ""

    /// Picker 选择镜像（Kit 的 ResizeTarget/OutputFormat 非 Hashable；沿
    /// AwakeWindowView.DurationOption 先例——视图层枚举，选择变化回写 spec）。
    /// 默认 medium 与 spec 默认一致（P24）。
    @State private var targetChoice: TargetChoice = .preset(.medium)
    @State private var formatChoice: FormatChoice = .keepOriginal

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            specSection
            fileEntryRow
            previewSection
            bottomBar
        }
        .padding(16)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - 规格区

    /// 规格区：目标 Picker（小/中/大/自定义，P1 标签含边界框数字）+ 自定义
    /// 宽高（P21）+ 格式 Picker + 质量 Slider（format != .png 时显示，P8 镜像）
    /// + meta.hint 常驻可见（设计 D5 / A1 透明——元数据剥离 + 方向烘入披露）。
    private var specSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(LocalizedStringKey("imageresizer.target.label"),
                   selection: $targetChoice) {
                Text(LocalizedStringKey("imageresizer.preset.small")).tag(TargetChoice.preset(.small))
                Text(LocalizedStringKey("imageresizer.preset.medium")).tag(TargetChoice.preset(.medium))
                Text(LocalizedStringKey("imageresizer.preset.large")).tag(TargetChoice.preset(.large))
                Text(LocalizedStringKey("imageresizer.preset.custom")).tag(TargetChoice.custom)
            }
            .pickerStyle(.menu)
            .onChange(of: targetChoice) { _, _ in syncSpecFromChoices() }

            if targetChoice == .custom {
                HStack(spacing: 8) {
                    TextField(LocalizedStringKey("imageresizer.custom.width"),
                              text: $customWidthText)
                        .frame(width: 100)
                        .onChange(of: customWidthText) { _, _ in syncSpecFromChoices() }
                    TextField(LocalizedStringKey("imageresizer.custom.height"),
                              text: $customHeightText)
                        .frame(width: 100)
                        .onChange(of: customHeightText) { _, _ in syncSpecFromChoices() }
                }
                if isCustomInvalid {
                    Text(LocalizedStringKey("imageresizer.custom.invalid"))
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }
            }

            Picker(LocalizedStringKey("imageresizer.format.label"),
                   selection: $formatChoice) {
                Text(LocalizedStringKey("imageresizer.format.keep")).tag(FormatChoice.keepOriginal)
                Text(LocalizedStringKey("imageresizer.format.jpeg")).tag(FormatChoice.jpeg)
                Text(LocalizedStringKey("imageresizer.format.png")).tag(FormatChoice.png)
            }
            .pickerStyle(.menu)
            .onChange(of: formatChoice) { _, newValue in
                controller.spec.format = newValue.outputFormat
            }

            if controller.spec.format != .png {
                HStack(spacing: 8) {
                    Text(LocalizedStringKey("imageresizer.quality.label"))
                    Slider(value: qualityPercentBinding, in: 10...100, step: 1)
                    Text(verbatim: "\(Int((controller.spec.jpegQuality * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }

            // 设计 D5 / A1 透明：元数据剥离 + 方向烘入披露必须常驻可见。
            Text(LocalizedStringKey("imageresizer.meta.hint"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    // MARK: - 文件入口

    /// 文件入口行：添加文件/选择文件夹按钮（NSOpenPanel P18）+ 拖拽提示
    /// （整窗 `.onDrop`，沿 PowerRenameWindow 先例）。
    private var fileEntryRow: some View {
        HStack(spacing: 8) {
            Button(LocalizedStringKey("imageresizer.add.files")) {
                addViaPanel(directoriesAllowed: false)
            }
            Button(LocalizedStringKey("imageresizer.add.folder")) {
                addViaPanel(directoriesAllowed: true)
            }
            Spacer()
            Text(LocalizedStringKey("imageresizer.drop.hint"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    /// NSOpenPanel（P18）：文件面板 = canChooseFiles + 多选 + 图像内容类型
    /// （`allowedContentTypes = [UTType.image]`）；文件夹面板 = canChooseDirectories
    /// （canChooseFiles=false）。返回 URLs 统一走 `controller.addFiles`——目录
    /// 枚举/包忽略全在控制器内。
    private func addViaPanel(directoriesAllowed: Bool) {
        let panel = NSOpenPanel()
        if directoriesAllowed {
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
        } else {
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = true
            panel.allowedContentTypes = [UTType.image]
        }
        if panel.runModal() == .OK {
            controller.addFiles(panel.urls)
        }
    }

    // MARK: - 预览区

    /// 预览区（P19）：表头 + basename +（ready 行：原W×H → 目标W×H）+ 行尾
    /// 状态词（P16 着色）；files 为空 → empty 空态文案。
    @ViewBuilder
    private var previewSection: some View {
        if controller.files.isEmpty {
            Text(LocalizedStringKey("imageresizer.empty"))
                .font(.callout)
                .foregroundStyle(Color.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedStringKey("imageresizer.preview.header"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.secondary)
                List {
                    // items 与 files 逐位对应（planner 按 files 顺序 1:1 产出）→
                    // 行索引即 removeFiles 的文件索引（P15）。
                    ForEach(Array(controller.items.enumerated()), id: \.element.id) { index, item in
                        previewRow(index: index, item: item)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    /// 单条预览行（P19）：basename +（ready 行：原尺寸 → 目标尺寸整数像素串）+
    /// 状态词 + 行尾删除按钮（P15 trash；a11y 标签复用 Upscaler 先例键，
    /// controller 裁决②——通用动作词语义中性）。
    private func previewRow(index: Int, item: ResizeItem) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: item.sourceURL.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            if item.status == .ready, let source = item.sourceSize, let target = item.targetSize {
                Text(verbatim: Self.pixelString(source))
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                Text(verbatim: Self.pixelString(target))
            }
            Spacer(minLength: 8)
            statusLabel(item.status)
            Button {
                controller.removeFiles(at: IndexSet(integer: index))
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .accessibilityLabel(Text(LocalizedStringKey("upscaler.action.remove")))
        }
        .padding(.vertical, 2)
    }

    /// 状态词（P16 着色）：ready 无状态词（默认色即「可应用」，§0.3 无 ready 键）；
    /// 其余四态各对应一个本地化键——noChange .secondary / unsupported+conflict
    /// .orange / invalid .red。
    @ViewBuilder
    private func statusLabel(_ status: ResizeStatus) -> some View {
        switch status {
        case .ready:
            EmptyView()
        case .noChange:
            Text(LocalizedStringKey("imageresizer.status.nochange"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        case .unsupported:
            Text(LocalizedStringKey("imageresizer.status.unsupported"))
                .font(.caption)
                .foregroundStyle(Color.orange)
        case .conflict:
            Text(LocalizedStringKey("imageresizer.status.conflict"))
                .font(.caption)
                .foregroundStyle(Color.orange)
        case .invalid:
            Text(LocalizedStringKey("imageresizer.status.invalid"))
                .font(.caption)
                .foregroundStyle(Color.red)
        }
    }

    /// CGSize → 整数像素串（P19 钉值 `"\(Int(size.width))×\(Int(size.height))"`）。
    private static func pixelString(_ size: CGSize) -> String {
        "\(Int(size.width))×\(Int(size.height))"
    }

    // MARK: - 底部操作栏

    /// 底部操作栏：Resize Images（禁用 = 无 ready 项 || 自定义尺寸无效）→ 确认
    /// 对话框（P13）；summary 非 nil → inline banner（P14）；canUndo → 撤销按钮。
    @ViewBuilder
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = controller.summary {
                summaryBanner(summary)
            }
            HStack(spacing: 10) {
                Button(LocalizedStringKey("imageresizer.apply")) {
                    showConfirmDialog = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canApply)
                .confirmationDialog(
                    LocalizedStringKey("imageresizer.confirm.title"),
                    isPresented: $showConfirmDialog
                ) {
                    Button(LocalizedStringKey("imageresizer.apply")) {
                        controller.applyReady()
                    }
                    // Cancel 键复用 Upscaler 先例（与 PowerRename T4 同一 controller
                    // 裁决：通用动作词语义中性；§0.3 的 29 键表无专用 cancel 键，
                    // 不为此追加键）。
                    Button(LocalizedStringKey("upscaler.action.cancel"), role: .cancel) { }
                } message: {
                    Text(verbatim: String(format: Self.confirmMessageFormat,
                                          readyCount, skippedCount))
                }

                if controller.canUndo {
                    Button(LocalizedStringKey("imageresizer.undo")) {
                        controller.undoLastBatch()
                    }
                }
                Spacer()
            }
        }
    }

    /// 汇总 banner（P14）：计数如实来自 `controller.summary`（A1）。中性底色
    /// ——结果混合（成功/跳过/失败），不做情绪化着色（沿 PowerRename 先例）。
    private func summaryBanner(_ summary: ResizeSummary) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.secondary)
            Text(verbatim: String(format: Self.summaryMessageFormat,
                                  summary.resized, summary.skipped, summary.failed))
                .font(.caption)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 拖拽（沿 PowerRenameWindow 先例照抄）

    /// 载入全部 drop provider 的文件 URL 后交控制器——目录枚举/包忽略/去重
    /// 全在 `controller.addFiles` 内。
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

    // MARK: - 自定义尺寸（P21）/ 质量 / 计数

    /// 自定义有效性（P21 UI 层）：选中自定义且宽高均解析 Int ∈ 1...10000 之外
    /// → 无效；无效时不写 spec + inline 红提示 + Apply 禁用。
    private var isCustomInvalid: Bool {
        guard targetChoice == .custom else { return false }
        return Self.parsedSide(customWidthText) == nil || Self.parsedSide(customHeightText) == nil
    }

    /// 单边解析：trim 空白（沿 Awake commitCustom 先例）+ Int + 1...10000 范围。
    private static func parsedSide(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)),
              (1...10000).contains(value) else { return nil }
        return value
    }

    /// 选择/文本 → spec 同步：preset → 直写 target；custom → 仅双边有效才写
    /// （无效 = 保持最近有效值，P21「不写 spec」）。
    private func syncSpecFromChoices() {
        switch targetChoice {
        case .preset(let preset):
            controller.spec.target = .preset(preset)
        case .custom:
            guard let width = Self.parsedSide(customWidthText),
                  let height = Self.parsedSide(customHeightText) else { return }
            controller.spec.target = .custom(width: width, height: height)
        }
    }

    /// 质量滑杆绑定：10...100 整数百分比 ↔ spec.jpegQuality = 值/100（§9 授权
    /// builder 决策：整数百分比步进 1%；get 端 rounded 防浮点漂移）。
    private var qualityPercentBinding: Binding<Double> {
        Binding(
            get: { (controller.spec.jpegQuality * 100).rounded() },
            set: { controller.spec.jpegQuality = $0 / 100 }
        )
    }

    /// ready 项数；skipped = 其余项数（P13 confirm.message 两占位符）。
    private var readyCount: Int { controller.items.filter { $0.status == .ready }.count }
    private var skippedCount: Int { controller.items.count - readyCount }

    /// Apply 禁用条件（brief 钉值）：无 ready 项 || 自定义尺寸无效（P21）。
    private var canApply: Bool { readyCount > 0 && !isCustomInvalid }

    /// 格式化键消费模式沿项目先例（PowerRenameWindow）：`NSLocalizedString` +
    /// `String(format:)` + `Text(verbatim:)`。键尚未入 xcstrings（T5 追加）——
    /// 运行时回落为键串属预期（controller 裁决①）。
    private static let confirmMessageFormat = NSLocalizedString(
        "imageresizer.confirm.message",
        comment: "Confirmation dialog body. First %lld is the number of items that will be resized; second %lld is the number of items that will be skipped."
    )
    private static let summaryMessageFormat = NSLocalizedString(
        "imageresizer.summary.message",
        comment: "Inline result banner after apply/undo. %lld = resized count, %lld = skipped count, %lld = failed count."
    )
}

/// Picker 选择镜像（Kit 枚举非 Hashable；沿 AwakeWindowView.DurationOption 先例）。
private enum TargetChoice: Hashable {
    case preset(Preset)
    case custom
}

private enum FormatChoice: Hashable {
    case keepOriginal, jpeg, png

    var outputFormat: OutputFormat {
        switch self {
        case .keepOriginal: return .keepOriginal
        case .jpeg: return .jpeg
        case .png: return .png
        }
    }
}