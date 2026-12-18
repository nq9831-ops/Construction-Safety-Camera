import CSCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 设置页「云备份」分组

/// 设置页同步分组的正文与全部弹层。
///
/// 备份内核在 CSCore（`Backup/`，纯逻辑、macOS 可测），本视图只负责装配界面；
/// 状态与编排都在 `CloudBackupStore`（主线程单例），视图只读 `@Published` 并转发操作。
/// 沿用设置页现有的行组件与视觉（`SettingsValueRow` / `SettingsToggleRow` /
/// `SettingsIconBlock`），辅助功能标识统一用 `settings.backup.*` 前缀。
///
/// 产品铁律的落点：恢复功能只接受本 App 自己生成、带有效清单的备份包，
/// 恢复的是本 App 自己的取证记录（含原始哈希）——不提供任何外部图片导入入口，
/// 文案里也如实写明。
struct CloudBackupSectionView: View {
    @ObservedObject private var backup = CloudBackupStore.shared

    @State private var showFolderPicker = false
    @State private var showDisconnectDialog = false
    @State private var showPasswordSheet = false
    @State private var showRestoreSheet = false
    @State private var showTeamInfo = false

    var body: some View {
        Section("云备份") {
            locationRow
            autoBackupRow
            if autoUnavailable {
                Text(autoUnavailableReason)
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            backupNowRow
            if backup.isRunning {
                progressBlock
            }
            passwordRow
            restoreRow
            lastBackupRow
            if let error = backup.lastError, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(CSToken.danger)
                    .lineLimit(3)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .accessibilityIdentifier("settings.backup.lastError")
            }
            Text("数据在本机加密后才写入所选文件夹；备份密码只用于在新手机上恢复，不会上传。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            teamRow
        }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            // fileImporter 就是 UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            // 的 SwiftUI 封装：用户从「文件」App 选的文件夹可以是 iCloud 云盘，
            // 也可以是任何接入「文件」App 的网盘。
            if case .success(let urls) = result, let url = urls.first {
                backup.connectFolder(url)
            }
        }
        .confirmationDialog(
            "备份文件夹",
            isPresented: $showDisconnectDialog,
            titleVisibility: .visible
        ) {
            Button("更换文件夹") { showFolderPicker = true }
            Button("断开连接", role: .destructive) { backup.disconnectFolder() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前：\(backup.connectedFolderName ?? "")。断开后不再自动备份，云端已有备份包保留。")
        }
        .sheet(isPresented: $showPasswordSheet) { BackupPasswordSheet() }
        .sheet(isPresented: $showRestoreSheet) { BackupRestoreSheet() }
        .sheet(isPresented: $showTeamInfo) { teamInfoSheet }
    }

    // MARK: 行

    /// 存储位置：未连接显示「选择文件夹」，已连接显示文件夹名并可断开。
    private var locationRow: some View {
        SettingsValueRow(
            color: CSToken.accent,
            symbol: "externaldrive.fill",
            title: "存储位置",
            value: backup.isConnected ? (backup.connectedFolderName ?? "已连接") : "选择文件夹",
            showChevron: true,
            identifier: "settings.backup.location"
        ) {
            if backup.isConnected {
                showDisconnectDialog = true
            } else {
                showFolderPicker = true
            }
        }
    }

    /// 自动备份开关：未连接文件夹或未设置备份密码时不可用，说明原因。
    private var autoBackupRow: some View {
        SettingsToggleRow(
            color: CSToken.iconCyan,
            symbol: "arrow.triangle.2.circlepath.icloud",
            title: "自动备份新拍摄内容",
            identifier: "settings.backup.auto",
            isOn: autoBinding
        )
    }

    private var autoBinding: Binding<Bool> {
        Binding(
            get: { backup.autoBackupEnabled },
            set: { newValue in
                if newValue, !backup.canAutoBackup {
                    // 前置条件不满足：开关回弹，原因由下方说明行如实展示。
                    backup.autoBackupEnabled = false
                    return
                }
                backup.autoBackupEnabled = newValue
            }
        )
    }

    private var autoUnavailable: Bool {
        !backup.canAutoBackup
    }

    private var autoUnavailableReason: String {
        if !backup.isConnected && !backup.hasBackupPassword {
            return "自动备份需要先连接备份文件夹，并设置备份密码"
        }
        if !backup.isConnected {
            return "自动备份需要先连接备份文件夹"
        }
        return "自动备份需要先设置备份密码"
    }

    /// 立即备份：运行中禁用；前置条件不满足时同样禁用（原因见说明行）。
    private var backupNowRow: some View {
        SettingsValueRow(
            color: CSToken.accent,
            symbol: "arrow.up.icloud.fill",
            title: "立即备份",
            value: backup.isRunning ? "进行中…" : nil,
            identifier: "settings.backup.now"
        ) {
            backup.backupNow()
        }
        .disabled(backup.isRunning || !backup.isConnected || !backup.hasBackupPassword)
    }

    /// 进行中的进度条与文字：当前文件、N/M、百分比。
    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(progressPhaseText)
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.text)
                Spacer(minLength: 8)
                Text("\(backup.progress.completedCount)/\(max(backup.progress.totalCount, backup.progress.completedCount)) · \(Int(backup.progress.fraction * 100))%")
                    .font(.system(size: 13))
                    .foregroundStyle(CSToken.text2)
                    .monospacedDigit()
            }
            ProgressView(value: backup.progress.fraction)
            if let file = backup.progress.currentFile {
                Text(file)
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let started = backup.progress.startedAt, !backup.isRunning {
                Text(String(format: "用时 %.0f 秒", Date().timeIntervalSince(started)))
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("settings.backup.progress")
    }

    private var progressPhaseText: String {
        switch backup.progress.phase {
        case .preparing: "准备中"
        case .backingUp: "备份中"
        case .restoring: "恢复中"
        case .completed: "已完成"
        case .failed: "已失败"
        case .idle: "空闲"
        }
    }

    /// 备份密码：设置 / 修改。
    private var passwordRow: some View {
        SettingsValueRow(
            color: CSToken.iconPurple,
            symbol: "key.fill",
            title: "备份密码",
            value: backup.hasBackupPassword ? "已设置" : "未设置",
            showChevron: true,
            identifier: "settings.backup.password"
        ) {
            showPasswordSheet = true
        }
    }

    /// 从云备份恢复。
    private var restoreRow: some View {
        SettingsValueRow(
            color: CSToken.success,
            symbol: "arrow.down.icloud.fill",
            title: "从云备份恢复",
            showChevron: true,
            identifier: "settings.backup.restore"
        ) {
            showRestoreSheet = true
        }
    }

    private var lastBackupRow: some View {
        SettingsValueRow(
            color: CSToken.iconGray,
            symbol: "clock.fill",
            title: "上次备份",
            value: backup.lastBackupAt.map(Self.formatted) ?? "从未备份",
            identifier: "settings.backup.lastBackup"
        )
    }

    private var teamRow: some View {
        SettingsValueRow(
            color: CSToken.iconPurple, symbol: "person.3.fill",
            title: "团队协作",
            value: "预留接口",
            showChevron: true,
            identifier: "settings.team"
        ) {
            showTeamInfo = true
        }
    }

    private var teamInfoSheet: some View {
        SettingsInfoSheet(
            title: "团队协作",
            icon: "person.3.fill",
            color: CSToken.iconPurple,
            paragraphs: [
                "成员管理、打卡考勤、审批流均为预留能力，本版本不提供。",
                "当前版本是单人取证工具：所有数据仅保存在本机，不存在团队共享或云端流转。",
            ]
        )
    }

    private static func formatted(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 备份密码弹层

/// 设置 / 修改备份密码。已设置时要求先输当前密码（与 Keychain 里的派生密钥比对）。
struct BackupPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var backup = CloudBackupStore.shared

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    var body: some View {
        NavigationStack {
            Form {
                if backup.hasBackupPassword {
                    Section {
                        SecureField("当前密码", text: $currentPassword)
                    }
                }
                Section {
                    SecureField("备份密码（至少 4 位）", text: $newPassword)
                    SecureField("再次输入确认", text: $confirmPassword)
                } footer: {
                    Text("备份密码用于把主密钥封装进备份包。它只保存在你的脑子里，忘了就只能放弃这批备份重新开始；App 不存储密码，云端也没有任何重置途径。")
                }
                if let message = backup.passwordMessage {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(messageHasError ? CSToken.danger : CSToken.success)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("备份密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        backup.passwordMessage = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .bold()
                        .disabled(!canSave)
                }
            }
            .onAppear { backup.passwordMessage = nil }
        }
    }

    private var canSave: Bool {
        !newPassword.isEmpty && !confirmPassword.isEmpty
            && (!backup.hasBackupPassword || !currentPassword.isEmpty)
    }

    /// 保存成功（更新过 Keychain）时提示带成功色，失败时红色。
    private var messageHasError: Bool {
        guard let message = backup.passwordMessage else { return false }
        return !(message.contains("已设置") || message.contains("已修改"))
    }

    private func save() {
        guard newPassword == confirmPassword else {
            backup.passwordMessage = "两次输入的密码不一致"
            return
        }
        let saved = backup.setBackupPassword(
            oldPassword: backup.hasBackupPassword ? currentPassword : nil,
            newPassword: newPassword
        )
        if saved {
            // 保存成功后清空输入，稍候自动关闭（提示行已给成功反馈）。
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 900_000_000)
                dismiss()
            }
        }
    }
}

// MARK: - 恢复弹层

/// 从云备份恢复：选文件夹 → 摘要确认 → 输入备份密码 → 执行 → 结果。
struct BackupRestoreSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var backup = CloudBackupStore.shared

    @State private var showFolderPicker = false
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                restoreIntroduction
                folderSection
                if let preview = backup.restorePreview {
                    summarySection(preview)
                    passwordSection
                }
                if backup.isRunning {
                    progressSection
                }
                if let summary = backup.lastRestoreSummary, !backup.isRunning {
                    resultSection(summary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("从云备份恢复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        backup.clearRestoreSession()
                        dismiss()
                    }
                }
            }
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task { await backup.previewRestore(from: url) }
                }
            }
        }
    }

    /// 开场说明：只接受本 App 自己的备份包（铁律），恢复是非破坏性合并。
    private var restoreIntroduction: some View {
        Section {
            Text("恢复只接受本 App 生成的备份包（带有效清单与哈希），恢复的是本 App 自己的取证记录，不会从任何外部来源导入图片。")
                .font(.footnote)
                .foregroundStyle(CSToken.text2)
        } footer: {
            Text("恢复是非破坏性合并：与本机按 id 对比，已有且一致的内容跳过，不删除、不覆盖本机数据。")
        }
    }

    private var folderSection: some View {
        Section("1 · 选择备份文件夹") {
            Button {
                showFolderPicker = true
            } label: {
                HStack {
                    Label("选择文件夹…", systemImage: "folder.badge.plus")
                    Spacer()
                    if backup.restorePreview != nil {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(CSToken.success)
                    }
                }
            }
            .foregroundStyle(CSToken.accent)
        }
    }

    private func summarySection(_ preview: CloudBackupStore.RestorePreview) -> some View {
        Section("2 · 确认摘要") {
            row("备份时间", BackupRestoreSheet.formatted(preview.createdAt))
            row("来源设备", preview.deviceName)
            row("App 版本", preview.appVersion)
            row("记录数", "\(preview.recordCount)")
            row("文件数", "\(preview.fileCount)")
            row("总大小", ByteCountFormatter.string(fromByteCount: preview.totalBytes, countStyle: .file))
            if !preview.hasKeyWrap {
                Text("备份包里没有 key.wrap（密钥封装），将无法输入密码解封。")
                    .font(.footnote)
                    .foregroundStyle(CSToken.danger)
            }
        }
    }

    private var passwordSection: some View {
        Section {
            SecureField("备份密码", text: $password)
            Button {
                Task { await backup.performRestore(password: password) }
            } label: {
                if backup.isRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("恢复中…")
                    }
                } else {
                    Text("开始恢复")
                }
            }
            .disabled(password.isEmpty || backup.isRunning || backup.restorePreview == nil)
            .foregroundStyle(password.isEmpty || backup.isRunning ? CSToken.text2 : CSToken.accent)
            if let message = backup.restoreMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(CSToken.danger)
            }
        } header: {
            Text("3 · 输入备份密码")
        } footer: {
            Text("密码只在本机用于解封备份包里的主密钥，不参与任何上传。")
        }
    }

    private var progressSection: some View {
        Section {
            HStack {
                Text(backup.progress.phase == .restoring ? "恢复中" : "准备中")
                Spacer()
                Text("\(backup.progress.completedCount)/\(max(backup.progress.totalCount, backup.progress.completedCount)) · \(Int(backup.progress.fraction * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(CSToken.text2)
            }
            ProgressView(value: backup.progress.fraction)
            Button("取消", role: .destructive) { backup.cancel() }
        }
    }

    /// 恢复结果：插入/跳过/冲突/校验失败逐项如实展示。
    private func resultSection(_ summary: CloudBackupStore.RestoreSummary) -> some View {
        Section("恢复结果") {
            row("新增记录", "\(summary.insertedRecords)")
            row("跳过（本机已一致）", "\(summary.skippedIdentical)")
            row("恢复文件", "\(summary.filesRestored + summary.filesRewrapped)")
            row("校验通过", "\(summary.filesVerified)")
            row("重建缩略图", "\(summary.thumbnailsRebuilt)")
            if !summary.recordConflicts.isEmpty {
                Text("有 \(summary.recordConflicts.count) 条记录与本机不一致，已保留本机版本（不覆盖）")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
            }
            if !summary.conflictsKeptLocal.isEmpty {
                Text("有 \(summary.conflictsKeptLocal.count) 个文件与本机不一致，已保留本机版本")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
            }
            if !summary.verificationFailures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("校验失败 \(summary.verificationFailures.count) 个（哈希与清单不符，未恢复）：")
                        .font(.footnote)
                        .foregroundStyle(CSToken.danger)
                    ForEach(summary.verificationFailures.prefix(3)) { failure in
                        Text(failure.path)
                            .font(.caption2)
                            .foregroundStyle(CSToken.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if summary.verificationFailures.count > 3 {
                        Text("等 \(summary.verificationFailures.count) 个文件")
                            .font(.caption2)
                            .foregroundStyle(CSToken.text2)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(CSToken.text)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(CSToken.text2)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 15))
    }

    private static func formatted(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
