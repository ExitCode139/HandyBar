import SwiftUI
import HandyBarKit

/// hosts 专属窗口（地基⑩ 设计 §6 App 层 / plan Task 3，N11 UI 钉值）：
/// ① 添加/编辑共享表单（行内「编辑」载入 + 「取消」退出，无 sheet）② dirty
/// 徽标 + 保存（`!isDirty` disabled——防 save 空文档清空 /etc/hosts 的边，
/// T2 转达①）③ 条目列表（空态 `hosts.empty`；行 = IP + 域名等宽小字 +
/// 编辑/删除）④ 状态行（0.3 错误映射钉值；caption 次要色）⑤ 备份 disclosure
/// （`hosts.backup.title.format`；空态 `hosts.backup.empty`）⑥ 底部提示
/// （`hosts.hint.comments`）。零业务逻辑——一切状态来自 `HostsController`
/// （A1：错误如实呈现）。本视图只消费控制器公开面；scene/窗口标题接线与
/// xcstrings 键入册均 T4（本文件只引用键名）。
struct HostsWindowView: View {
    @EnvironmentObject private var hosts: HostsController

    // MARK: - 表单状态（添加/编辑共享，N11）

    /// nil = 添加模式；非 nil = 编辑模式（被编辑条目 id）。
    @State private var editingID: UUID?
    @State private var ipText = ""
    @State private var domainsText = ""
    @State private var showBackups = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            formSection
            saveRow
            entriesSection
            statusSection
            backupSection
            hintRow
        }
        .padding(16)
        .frame(minWidth: 380)
        .onAppear { hosts.refresh() }
    }

    // MARK: - ① 共享表单

    /// 添加/编辑共享表单（N11：无 sheet）：IP + 域名（单 TextField，空白
    /// 分隔）+ 提交按钮；编辑态加「取消」。域名 <1 → 按钮 disabled（T2 转达③，
    /// 沿 PowerRename canApply 先例）。提交校验失败时表单值保留——状态行
    /// inline 原因，用户可直接修正（设计 §6「校验失败 inline 原因」）。
    private var formSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(LocalizedStringKey("hosts.field.ip"), text: $ipText)
                TextField(LocalizedStringKey("hosts.field.domains"), text: $domainsText)
            }
            HStack(spacing: 8) {
                Button(submitLabel) { submit() }
                    .disabled(parsedDomains.isEmpty)
                if editingID != nil {
                    Button(LocalizedStringKey("hosts.action.cancel")) { cancelEditing() }
                }
                Spacer()
            }
        }
    }

    /// 提交按钮文案：添加模式 = Add；编辑模式 = Update。
    private var submitLabel: LocalizedStringKey {
        editingID == nil
            ? LocalizedStringKey("hosts.action.add")
            : LocalizedStringKey("hosts.action.update")
    }

    /// 域名输入拆分（T2 转达③钉值）：空白分隔，过滤空串。
    private var parsedDomains: [String] {
        domainsText.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
    }

    private func submit() {
        let domains = parsedDomains
        if let id = editingID {
            hosts.updateEntry(id: id, ip: ipText, domains: domains)
        } else {
            hosts.addEntry(ip: ipText, domains: domains)
        }
    }

    /// 「取消」退出编辑模式：清空表单回添加态（沿先例无 sheet；载入值若
    /// 残留在表单中会在添加态下误重复添加）。
    private func cancelEditing() {
        ipText = ""
        domainsText = ""
        editingID = nil
    }

    // MARK: - ② dirty 徽标 + 保存

    /// 保存行：dirty 徽标（仅 isDirty 时显示）+ 保存（`!isDirty` disabled，
    /// T2 转达①）。
    private var saveRow: some View {
        HStack(spacing: 8) {
            if hosts.isDirty {
                Text(LocalizedStringKey("hosts.badge.dirty"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            Button(LocalizedStringKey("hosts.action.save")) {
                hosts.save()
            }
            .disabled(!hosts.isDirty)
            Spacer()
        }
    }

    // MARK: - ③ 条目列表

    /// 条目列表：空态 `hosts.empty`（沿 PowerRename previewSection 形态）；
    /// 否则 List 行。
    @ViewBuilder
    private var entriesSection: some View {
        if hosts.entries.isEmpty {
            Text(LocalizedStringKey("hosts.empty"))
                .font(.callout)
                .foregroundStyle(Color.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(hosts.entries) { entry in
                    entryRow(entry)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// 单行（N11）：IP + 域名等宽小字（沿 hosts 文件行形态，空格拼接一行），
    /// 编辑/删除按钮。
    private func entryRow(_ entry: HostsEntry) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: entry.ip + " " + entry.domains.joined(separator: " "))
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button(LocalizedStringKey("hosts.action.edit")) {
                loadIntoForm(entry)
            }
            .controlSize(.small)
            Button(LocalizedStringKey("hosts.action.delete")) {
                hosts.deleteEntry(id: entry.id)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    /// 「编辑」载入表单（N11：行内，无 sheet）。
    private func loadIntoForm(_ entry: HostsEntry) {
        ipText = entry.ip
        domainsText = entry.domains.joined(separator: " ")
        editingID = entry.id
    }

    // MARK: - ④ 状态行

    /// 状态行（0.3 钉值）：错误优先（lastError 非 nil → 映射文案），否则
    /// 结果状态。caption 次要色（N11）。
    @ViewBuilder
    private var statusSection: some View {
        if let error = hosts.lastError {
            Text(verbatim: Self.errorText(error))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        } else if let status = hosts.lastStatus {
            Text(verbatim: Self.statusText(status))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    // MARK: - ⑤ 备份 disclosure

    /// 备份区：disclosure 标题 = `hosts.backup.title.format`（%d = 数量，
    /// String(format:) + verbatim 沿 Awake 先例）；空态 `hosts.backup.empty`；
    /// 行 = 时间 + 恢复（恢复同弹授权框——控制器语义，N7）。
    private var backupSection: some View {
        DisclosureGroup(isExpanded: $showBackups) {
            if hosts.backups.isEmpty {
                Text(LocalizedStringKey("hosts.backup.empty"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hosts.backups) { backup in
                        backupRow(backup)
                    }
                }
            }
        } label: {
            Text(verbatim: String(format: Self.backupTitleFormat, hosts.backups.count))
        }
    }

    /// 单条备份行：创建时间（locale 自适应）+ 恢复按钮。
    private func backupRow(_ backup: HostsBackup) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: backup.createdAt.formatted(date: .abbreviated,
                                                       time: .shortened))
                .font(.caption)
                .foregroundStyle(Color.secondary)
            Spacer()
            Button(LocalizedStringKey("hosts.action.restore")) {
                hosts.restore(backup)
            }
            .controlSize(.small)
        }
    }

    // MARK: - ⑥ 底部提示

    /// 底部提示：保存时注释与空行原样保留（L3 用户可见面）。
    private var hintRow: some View {
        Text(LocalizedStringKey("hosts.hint.comments"))
            .font(.caption)
            .foregroundStyle(Color.secondary)
    }

    // MARK: - 文案映射（0.3 钉值，逐字）

    /// 错误 → 文案：`.authCanceled` → status.canceled；`.invalidIP` →
    /// error.invalid-ip；`.invalidHostname` → error.invalid-hostname（T2 转达②：
    /// 空 domains 的 `.invalidHostname("")` 亦走此键——键表无「至少 1 域名」
    /// 键，A1 不伪造键；固定文案无空文案问题）；`.shellFailed`/`.unknown` →
    /// 统一 error.save（controller 不区分读/写语境，通用文案不伪造细节，A1）。
    private static func errorText(_ error: HostsError) -> String {
        switch error {
        case .authCanceled:
            return NSLocalizedString("hosts.status.canceled",
                                    comment: "Status line: the write was not performed because the authorization dialog was canceled.")
        case .invalidIP:
            return NSLocalizedString("hosts.error.invalid-ip",
                                    comment: "Validation error: the entered IP address is invalid.")
        case .invalidHostname:
            return NSLocalizedString("hosts.error.invalid-hostname",
                                    comment: "Validation error: a hostname is invalid. Also shown when no hostname was entered.")
        case .shellFailed, .unknown:
            return NSLocalizedString("hosts.error.save",
                                    comment: "Generic failure message for save/read-back failure (no detail fabricated, A1).")
        }
    }

    /// 状态 → 文案：saved/restored → 对应键；flushWarning → status.flush-warning。
    private static func statusText(_ status: HostsStatus) -> String {
        switch status {
        case .saved:
            return NSLocalizedString("hosts.status.saved",
                                    comment: "Status line: the hosts file was saved successfully.")
        case .restored:
            return NSLocalizedString("hosts.status.restored",
                                    comment: "Status line: the hosts file was restored from a backup copy.")
        case .flushWarning:
            return NSLocalizedString("hosts.status.flush-warning",
                                    comment: "Status line: saved, but the DNS cache refresh failed.")
        }
    }

    /// `hosts.backup.title.format`（%d = 备份数量）：`Text(LocalizedStringKey)`
    /// 不吃格式化参数，故经 String(format:) + verbatim 落地（沿 Awake 先例）。
    private static let backupTitleFormat = NSLocalizedString(
        "hosts.backup.title.format",
        comment: "Backups disclosure title. %d is the number of backup copies."
    )
}