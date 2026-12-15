import SwiftUI
import AppKit
import HandyBarKit
import UniformTypeIdentifiers

/// The standalone upscaler window — implemented from the owner-approved
/// interaction spec (docs/design/upscale-window-v1.html, frames 1–5):
/// empty state (queue merged into it), files-queued state, running state,
/// mixed-results state, and the >30 MP soft warning.
struct UpscalerWindowView: View {
    @EnvironmentObject private var upscaler: UpscalerController
    @State private var showFileImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Queue-state write failures (Task 9 minor #3) — never silent.
            if let persistenceError = upscaler.queue.persistenceError {
                PersistenceNoteView(error: persistenceError)
            }
            // Empty state: drop zone only when the queue holds no files
            // (frames 1/2 — rejected rows don't count as "files").
            if upscaler.queue.items.isEmpty {
                DropZoneView { showFileImporter = true }
            }
            // >30 MP soft warning: inline, non-blocking (frame 5).
            if upscaler.softWarningActive {
                SoftWarningBarView(pixelCount: upscaler.softWarningPixelCount)
            }
            if !upscaler.queue.items.isEmpty || !upscaler.rejectedInputs.isEmpty {
                FileListView()
            }
            // While running, the configuration/start block is replaced by the
            // cancel-all row (frame 3); items carry their own model/scale,
            // so those controls are inert mid-run.
            if upscaler.isRunning {
                RunningControlsRow()
            } else {
                ConfigurationRow()
                OutputRow()
                StartRow()
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: Self.allowedImportTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                upscaler.addFiles(urls)
            }
        }
    }

    /// Loads every dropped provider's file URL, then hands them to the
    /// controller (extension filter + readability pre-check happen there).
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                upscaler.addFiles(urls)
            }
        }
        return true
    }

    /// One dropped item → its file URL (`public.file-url` providers deliver
    /// either a `URL` or the URL's UTF-8 `Data`).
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

    /// Importer whitelist = the drop-zone contract. WebP has no declared
    /// `UTType` constant in this SDK, so it's built from its filename
    /// extension (the importer then accepts `.webp` files; decoding is
    /// decode-only downstream anyway).
    private static var allowedImportTypes: [UTType] {
        var types: [UTType] = [.png, .jpeg, .heic, .tiff]
        if let webp = UTType(filenameExtension: "webp", conformingTo: .image) {
            types.append(webp)
        }
        return types
    }
}

// MARK: - Drop zone (frame 1)

/// Dashed drop target; the whole zone is also a "click to choose" button.
struct DropZoneView: View {
    let onChoose: () -> Void

    var body: some View {
        Button(action: onChoose) {
            VStack(spacing: 6) {
                Text(LocalizedStringKey("upscaler.dropzone.title"))
                    .font(.system(size: 14, weight: .medium))
                Text(LocalizedStringKey("upscaler.dropzone.hint"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor),
                              style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
    }
}

// MARK: - Soft warning (frame 5)

/// Inline yellow bar for >30 MP inputs: warns about slowness, never blocks.
struct SoftWarningBarView: View {
    let pixelCount: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.yellow)
            warningText
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.yellow.opacity(0.45))
        )
    }

    /// Positional format arguments: zh-Hans quotes the 万-count (%1$lld),
    /// en the megapixel count (%2$lld). Numeric specifiers only — passing Int
    /// to a `%@` specifier crashes (Task 9 review Important #2).
    private var warningText: Text {
        guard let pixelCount else {
            return Text(LocalizedStringKey("upscaler.warning.large"))
        }
        let wanCount = Int((Double(pixelCount) / 10_000).rounded())
        let megaPixelCount = Int((Double(pixelCount) / 1_000_000).rounded())
        return Text(verbatim: String(format: NSLocalizedString(
            "upscaler.warning.megapixels",
            comment: "Soft warning for very large images. %1$lld is the pixel count in 万 (10k) units for zh-Hans; %2$lld is the count in megapixels for en."
        ), wanCount, megaPixelCount))
    }
}

// MARK: - File list (frames 2–4)

/// One list entry: either a queue item or a rejected (unreadable) input.
private enum FileListRow: Identifiable {
    case item(QueueItem)
    case rejected(RejectedInput)

    var id: String {
        switch self {
        case .item(let item): return "item-\(item.id)"
        case .rejected(let rejected): return "rejected-\(rejected.id)"
        }
    }
}

/// Bordered, scrollable list of queue items + rejected inputs, one per row.
struct FileListView: View {
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                let rows = buildRows()
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    switch row {
                    case .item(let item):
                        QueueItemRowView(item: item)
                    case .rejected(let rejected):
                        RejectedInputRowView(rejected: rejected)
                    }
                    if index < rows.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .frame(maxHeight: 300)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor))
        )
    }

    private func buildRows() -> [FileListRow] {
        upscaler.queue.items.map(FileListRow.item)
            + upscaler.rejectedInputs.map(FileListRow.rejected)
    }
}

/// Shared 34×34 image placeholder thumbnail (the mockup's 🖼 cell).
struct FileThumbnailView: View {
    var body: some View {
        Image(systemName: "photo")
            .font(.system(size: 14))
            .foregroundStyle(Color.secondary)
            .frame(width: 34, height: 34)
            .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// One queue row: name + state-specific meta line, status widget, actions.
/// Mirrors frames 3 (running: progress + 取消) and 4 (done/failed/cancelled/
/// interrupted badges with 在访达中显示 / 重试 / 恢复).
struct QueueItemRowView: View {
    let item: QueueItem
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        HStack(spacing: 10) {
            FileThumbnailView()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.inputURL.lastPathComponent)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                metaLine
                    .font(.system(size: 11))
                    .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            statusWidget
            actionButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .opacity(item.state == .cancelled ? 0.55 : 1)
    }

    @ViewBuilder
    private var metaLine: some View {
        switch item.state {
        case .queued:
            // Frame 2: dimensions while idle; frame 3: the item's own
            // model · scale once the batch is running.
            if upscaler.isRunning {
                Self.modelScaleMeta(item)
            } else if let size = upscaler.imageSizes[item.id] {
                Text(verbatim: "\(size.width) × \(size.height)")
            }
        case .running:
            Self.modelScaleMeta(item)
        case .completed:
            Text(verbatim: item.outputURL.lastPathComponent)
        case .failed:
            Text(LocalizedStringKey("upscaler.meta.failed"))
                + Text(verbatim: item.errorMessage ?? "")
        case .cancelled:
            Text(LocalizedStringKey("upscaler.meta.cancelled"))
        case .interrupted:
            Text(LocalizedStringKey("upscaler.meta.interrupted"))
        }
    }

    /// "Model display name · scale" — the meta line of running/queued items
    /// (frames 2–3). The model display name is manifest-driven (key per
    /// manifest id).
    private static func modelScaleMeta(_ item: QueueItem) -> some View {
        HStack(spacing: 4) {
            Text(LocalizedStringKey("upscaler.model.\(item.modelID)"))
            Text(verbatim: "· \(item.scale)x")
        }
    }

    @ViewBuilder
    private var statusWidget: some View {
        switch item.state {
        case .queued:
            Text(LocalizedStringKey("upscaler.badge.queued"))
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
        case .running:
            HStack(spacing: 8) {
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 150)
                Text(verbatim: "\(Int((item.progress * 100).rounded()))%")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        case .completed:
            StatusBadge(textKey: "upscaler.badge.completed", style: .success)
        case .failed:
            StatusBadge(textKey: "upscaler.badge.failed", style: .error)
        case .cancelled:
            StatusBadge(textKey: "upscaler.badge.cancelled", style: .neutral)
        case .interrupted:
            StatusBadge(textKey: "upscaler.badge.interrupted", style: .interrupted)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch item.state {
        case .queued:
            EmptyView()
        case .running:
            Button(LocalizedStringKey("upscaler.action.cancel")) {
                upscaler.cancel(id: item.id)
            }
            .controlSize(.small)
        case .completed:
            Button(LocalizedStringKey("upscaler.action.reveal")) {
                upscaler.revealOutput(of: item)
            }
            .controlSize(.small)
            .disabled(!FileManager.default.fileExists(atPath: item.outputURL.path))
        case .failed, .cancelled:
            Button(LocalizedStringKey("upscaler.action.retry")) {
                Task { @MainActor in await upscaler.retry(id: item.id) }
            }
            .controlSize(.small)
        case .interrupted:
            Button(LocalizedStringKey("upscaler.action.resume")) {
                Task { @MainActor in await upscaler.retry(id: item.id) }
            }
            .controlSize(.small)
        }
    }
}

/// A file rejected by the pre-enqueue readability check: failed-style row
/// with the localized 「文件不存在或无法读取」 message, retry + remove.
struct RejectedInputRowView: View {
    let rejected: RejectedInput
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        HStack(spacing: 10) {
            FileThumbnailView()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: rejected.url.lastPathComponent)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(LocalizedStringKey("upscaler.input.unreadable"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.red)
            }
            Spacer(minLength: 8)
            StatusBadge(textKey: "upscaler.badge.failed", style: .error)
            Button(LocalizedStringKey("upscaler.action.retry")) {
                upscaler.retryRejected(rejected)
            }
            .controlSize(.small)
            Button {
                upscaler.dismissRejected(rejected)
            } label: {
                Image(systemName: "xmark")
            }
            .controlSize(.small)
            .accessibilityLabel(Text(LocalizedStringKey("upscaler.action.remove")))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// Small colored capsule badge (frame 4: ✓完成 / 失败 / 已取消 / 已中断).
struct StatusBadge: View {
    enum Style {
        case success, error, interrupted, neutral
    }

    let textKey: LocalizedStringKey
    let style: Style

    var body: some View {
        Text(textKey)
            .font(.system(size: 11))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(backgroundColor, in: Capsule())
    }

    private var backgroundColor: Color {
        switch style {
        case .success: return Color.green.opacity(0.15)
        case .error: return Color.red.opacity(0.12)
        case .interrupted: return Color.orange.opacity(0.15)
        case .neutral: return Color.gray.opacity(0.18)
        }
    }

    private var foregroundColor: Color {
        switch style {
        case .success: return Color.green
        case .error: return Color.red
        case .interrupted: return Color.orange
        case .neutral: return Color.gray
        }
    }
}

// MARK: - Configuration (frames 1/2/5)

/// Model picker (manifest-driven options — Task 9 minor #1) + 2x/4x segment.
struct ConfigurationRow: View {
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        HStack(spacing: 10) {
            Picker(LocalizedStringKey("upscaler.model.label"),
                   selection: $upscaler.selectedModelID) {
                ForEach(upscaler.modelEntries, id: \.id) { entry in
                    Text(LocalizedStringKey("upscaler.model.\(entry.id)")).tag(entry.id)
                }
            }
            .frame(width: 260)

            Picker(LocalizedStringKey("upscaler.scale.label"),
                   selection: $upscaler.selectedScale) {
                Text(verbatim: "2x").tag(2)
                Text(verbatim: "4x").tag(4)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// Output-directory row: shows the effective target (settings path, or the
/// default "next to the input") plus the ⚙ that opens Settings — changing the
/// output directory happens only there (frame 1 annotation).
struct OutputRow: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 8) {
            Text(LocalizedStringKey("upscaler.output.label"))
            if let path = settings.outputDirectoryPath {
                Text(verbatim: path)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(LocalizedStringKey("upscaler.output.next-to-input"))
            }
            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .help(Text(LocalizedStringKey("upscaler.action.open-settings")))
            .accessibilityLabel(Text(LocalizedStringKey("upscaler.action.open-settings")))
        }
    }
}

/// Start row: primary button (disabled while the queue is empty — frame 1
/// annotation — or while models resolve) + queued-count hint (frame 2).
struct StartRow: View {
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { @MainActor in await upscaler.start() }
            } label: {
                if upscaler.isResolvingEngines {
                    Text(LocalizedStringKey("upscaler.action.resolving"))
                } else {
                    Text(LocalizedStringKey("upscaler.action.start"))
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!upscaler.hasQueuedItems || upscaler.isResolvingEngines)

            if upscaler.queuedCount > 0 {
                Text(verbatim: String(format: NSLocalizedString(
                    "upscaler.queue.count",
                    comment: "Hint next to the Start button. %lld is the number of queued files."
                ), upscaler.queuedCount))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }
}

/// Running-state row (frame 3): cancel-all replaces the start block, with
/// the output-naming hint alongside.
struct RunningControlsRow: View {
    @EnvironmentObject private var upscaler: UpscalerController

    var body: some View {
        HStack(spacing: 10) {
            Button(LocalizedStringKey("upscaler.action.cancel-all")) {
                upscaler.cancelAll()
            }
            Text(LocalizedStringKey("upscaler.output.naming"))
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Persistence note (Task 9 minor #3)

/// Inline note shown when the queue's JSON state can't be written, so the
/// user knows the queue won't survive a restart.
struct PersistenceNoteView: View {
    let error: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey("upscaler.note.persistence-failed"))
                    .font(.caption)
                Text(verbatim: error)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.orange.opacity(0.4))
        )
    }
}