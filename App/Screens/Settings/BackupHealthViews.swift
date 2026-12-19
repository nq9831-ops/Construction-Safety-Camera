import CSCore
import SwiftUI

// MARK: - 跳转设置通知

extension Notification.Name {
    /// 图库顶部的备份健康度提示条点击后，由根视图切换到「设置」标签页。
    static let switchToSettingsTab = Notification.Name("csc.switchToSettingsTab")
}

// MARK: - 备份健康度提示条内容

/// 提示条本体（纯展示，不持有状态）。颜色按严重级别映射：
/// 正常不显示；未开启 / 提醒用琥珀色；失败 / 警告 / 已过期用红色。
struct BackupHealthBannerContent: View {
    let report: BackupHealthReport
    let showsChevron: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                    .lineLimit(1)
                Text(report.message)
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if showsChevron {
                Text("去设置 ›")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(tint.opacity(0.35), lineWidth: 1)
        )
    }

    private var tint: Color {
        switch report.severity {
        case .normal: CSToken.success
        case .info: CSToken.accent
        case .warning: CSToken.amber
        case .critical: CSToken.danger
        }
    }

    private var symbol: String {
        switch report.status {
        case .notEnabled: "icloud.slash.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .neverBackedUp: "externaldrive.badge.exclamationmark"
        case .healthy, .reminder, .warning, .expired: "clock.fill"
        }
    }
}

// MARK: - 图库顶部提示条

/// 图库顶部提示条：正常状态不出现；非正常状态点击跳到设置页。
struct LedgerBackupHealthBanner: View {
    @ObservedObject private var backup = CloudBackupStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()

    var body: some View {
        let report = backup.healthReport(at: now)
        Group {
            if report.shouldShowBanner {
                Button {
                    NotificationCenter.default.post(name: .switchToSettingsTab, object: nil)
                } label: {
                    BackupHealthBannerContent(report: report, showsChevron: true)
                }
                .buttonStyle(.pressScale)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ledger.backupHealth")
            }
        }
        .onAppear { now = Date() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
    }
}

// MARK: - 设置页「备份健康度」分组

/// 设置页云备份分组旁的备份健康度提示条：正常状态不打扰（整组不出现）。
struct BackupHealthSettingsSection: View {
    @ObservedObject private var backup = CloudBackupStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()

    var body: some View {
        let report = backup.healthReport(at: now)
        Group {
            if report.shouldShowBanner {
                Section("备份健康度") {
                    BackupHealthBannerContent(report: report, showsChevron: false)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("settings.backup.health")
                }
            }
        }
        .onAppear { now = Date() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
    }
}

// MARK: - 设置页「存储体检」分组

/// 存储体检：只读统计本 App 占用明细与合计，原图为证据不默认清理。
struct StorageAuditSection: View {
    @State private var report: StorageAuditReport?

    var body: some View {
        Section("存储体检") {
            if let report {
                ForEach(report.nonEmptyLines, id: \.category) { line in
                    HStack(spacing: 12) {
                        Text(line.category.title)
                            .font(.system(size: 15))
                            .foregroundStyle(CSToken.text)
                        Spacer(minLength: 8)
                        Text(StorageAudit.formattedBytes(line.bytes))
                            .font(.system(size: 15))
                            .foregroundStyle(CSToken.text2)
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.storageAudit.\(line.category.rawValue)")
                }
                if report.totalBytes == 0 {
                    Text("暂无本机数据")
                        .font(.system(size: 15))
                        .foregroundStyle(CSToken.text2)
                }
                HStack(spacing: 12) {
                    Text("合计")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                    Spacer(minLength: 8)
                    Text(StorageAudit.formattedBytes(report.totalBytes))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.storageAudit.total")
                Text("原图与视频是取证证据本体，不默认清理；只有删除记录才会释放空间。缩略图与导出缓存由系统按需回收。")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在统计本机占用…")
                        .font(.system(size: 15))
                        .foregroundStyle(CSToken.text2)
                }
                .accessibilityIdentifier("settings.storageAudit.loading")
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let temporary = fm.temporaryDirectory
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? documents
        let measured = await Task.detached(priority: .utility) {
            StorageAudit.measure(
                documents: documents,
                caches: caches,
                temporary: temporary,
                applicationSupport: support
            )
        }.value
        report = measured
    }
}
