import CSCore
import SwiftUI

// MARK: - 导入弹窗

/// 备份包导入弹窗：预览摘要 → 密码 → 复制进度。每个阶段都有明确文案。
struct ImportSheetView: View {
    @EnvironmentObject private var store: PackageLibraryStore

    @State private var password = ""

    var body: some View {
        VStack(spacing: 0) {
            switch store.importPhase {
            case .validating:
                validatingView
            case .awaitingPassword(let preview):
                passwordView(preview)
            case .importing(_, let completed, let total):
                progressView(completed: completed, total: total)
            case .idle:
                // 理论到不了这里（弹窗只在三个阶段打开）；出现时保持空白收起。
                Color.clear.frame(width: 0, height: 0)
            case .failed, .succeeded:
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .frame(width: 440)
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: 阶段视图

    private var validatingView: some View {
        VStack(spacing: 16) {
            ProgressView()
            Text("正在读取备份包…")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
        }
        .padding(.vertical, 30)
    }

    private func passwordView(_ preview: PackagePreview) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("导入备份包", systemImage: "shippingbox.fill")
                .font(.headline)
                .foregroundStyle(MSToken.text)

            previewSummary(preview)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("备份密码")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MSToken.text)
                SecureField("输入拍摄端设置的备份密码", text: $password)
                    .onSubmit(submit)
                if let error = store.lastImportError {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(MSToken.danger)
                }
                Text("解出主密钥后，密码本身不落盘、不写日志（与拍摄端同一约定）。")
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
            }

            HStack {
                Button("取消", role: .cancel) {
                    store.cancelImport()
                    password = ""
                }
                Spacer()
                Button("导入") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func progressView(completed: Int64, total: Int64) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("正在导入到本地", systemImage: "arrow.down.circle.fill")
                .font(.headline)
                .foregroundStyle(MSToken.text)
            Text("把备份包复制到本机存储区（之后管理台只依赖本地副本，源文件夹可以移走）。")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
            ProgressView(value: total > 0 ? Double(completed) / Double(total) : 0) {
                HStack {
                    Text(total > 0 ? "\(Int((Double(completed) / Double(total)) * 100))%" : "…")
                        .font(.callout.monospacedDigit())
                    Spacer()
                    Text("\(MSFormat.byteCount(completed)) / \(MSFormat.byteCount(total))")
                        .font(.caption)
                        .foregroundStyle(MSToken.text2)
                }
            }
            .progressViewStyle(.linear)
        }
    }

    private func previewSummary(_ preview: PackagePreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            row("设备", preview.manifest.deviceName.isEmpty ? "未知设备" : preview.manifest.deviceName)
            row("备份时刻", MSFormat.time(preview.manifest.createdAt))
            row("生成版本", preview.manifest.appVersion.isEmpty ? "未知" : preview.manifest.appVersion)
            row("记录数", "\(preview.manifest.recordCount) 条")
            row("媒体文件", "\(preview.manifest.fileCount) 个 · \(MSFormat.byteCount(preview.manifest.totalBytes))")
            if !preview.hasKeyWrap {
                Label("该备份包没有密钥封装（key.wrap），可能无法解密。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(MSToken.amber)
            }
        }
        .font(.callout)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .foregroundStyle(MSToken.text2)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .foregroundStyle(MSToken.text)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func submit() {
        store.confirmImport(password: password)
        // 密码不对时会回到 awaitingPassword，保留输入让用户改；对了之后清空。
        if case .awaitingPassword = store.importPhase {} else {
            password = ""
        }
    }
}

// MARK: - 导入结果提示

/// 失败 / 成功的收尾提示（独立小窗，不阻塞主界面）。
struct ImportResultPanel: View {
    @EnvironmentObject private var store: PackageLibraryStore

    var body: some View {
        switch store.importPhase {
        case .failed(let message):
            banner(
                icon: "exclamationmark.octagon.fill",
                color: MSToken.danger,
                title: "导入失败",
                message: message
            )
        case .succeeded:
            banner(
                icon: "checkmark.circle.fill",
                color: MSToken.success,
                title: "导入完成",
                message: "备份包已恢复到本地只读库，台账视图已打开。"
            )
        default:
            EmptyView()
        }
    }

    private func banner(icon: String, color: Color, title: String, message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MSToken.text)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(MSToken.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("知道了") { store.dismissImportResult() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(color.opacity(0.35), lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }
}
