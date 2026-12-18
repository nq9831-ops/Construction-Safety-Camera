import CSCore
import SwiftUI

// MARK: - 主窗

/// 台账管理台：NavigationSplitView——侧栏（备份包 / 工程树）+ 表格。
///
/// 侧栏是自定义 List（不用系统 selection 绑定）：备份包切换与工程筛选是两个
/// 语义，系统 NavigationLink 的单选模型表达不了「选了某个工程、但备份包仍是
/// 另一个」的组合。
struct RootView: View {
    @EnvironmentObject private var store: PackageLibraryStore

    // 台账查询状态
    @State private var filter = LedgerFilter.all

    var body: some View {
        NavigationSplitView {
            SidebarView(filter: $filter)
        } detail: {
            LedgerPaneView(filter: $filter)
        }
        .navigationTitle("施工相机·管理台")
        .navigationSubtitle(store.activePackage.map { "\($0.deviceName) · \($0.recordCount) 条记录" } ?? "未导入备份包")
        .sheet(isPresented: importSheetBinding) {
            ImportSheetView()
                .environmentObject(store)
        }
        // 导入失败 / 成功的收尾提示（弹窗关掉后出现在主窗顶部）。
        .overlay(alignment: .top) {
            ImportResultPanel()
        }
    }

    /// 导入弹窗的出现条件：正在验证 / 等密码 / 复制中。
    /// （failed / succeeded 不弹——它们有独立的结果面板。）
    private var importSheetBinding: Binding<Bool> {
        Binding(
            get: {
                switch store.importPhase {
                case .validating, .awaitingPassword, .importing: true
                default: false
                }
            },
            set: { shown in
                if !shown { store.cancelImport() }
            }
        )
    }
}

// MARK: - 侧栏

/// 侧栏：备份包列表（点击切换激活）+ 工程树（点击筛选表格）。
struct SidebarView: View {
    @EnvironmentObject private var store: PackageLibraryStore
    @Binding var filter: LedgerFilter

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        List {
            Section("备份包") {
                ForEach(store.packages) { package in
                    packageRow(package)
                }
                Button {
                    MSPanel.pickBackupFolder { url in store.beginImport(from: url) }
                } label: {
                    Label("导入备份包…", systemImage: "square.and.arrow.down.on.square")
                }
                .buttonStyle(.plain)
                .foregroundStyle(MSToken.accent)
            }

            Section("工程树") {
                if let payload = store.activePayload {
                    allProjectsRow
                    ForEach(LedgerQuery.projects(from: payload), id: \.id) { project in
                        projectRow(project, payload: payload)
                    }
                } else {
                    Text("导入备份包后按工程浏览")
                        .font(.footnote)
                        .foregroundStyle(MSToken.text2)
                }
            }

            Section("工具") {
                Button {
                    openWindow(id: "verify-station")
                } label: {
                    Label("验真站", systemImage: "checkmark.seal")
                }
                .buttonStyle(.plain)
                Button {
                    openWindow(id: "report-factory")
                } label: {
                    Label("报告工厂", systemImage: "doc.text.below.magazine")
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            summaryFooter
        }
    }

    // MARK: 备份包行

    private func packageRow(_ package: ImportedPackage) -> some View {
        let isActive = package.id == store.activePackageID
        return Button {
            store.switchActive(to: package.id)
            // 切包后清掉工程筛选：新包里的工程 id 与旧包不互通。
            filter.projectID = nil
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox.fill")
                    .foregroundStyle(isActive ? MSToken.orange : MSToken.text2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(package.displayName)
                        .font(.callout.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(MSToken.text)
                        .lineLimit(1)
                    Text("\(package.recordCount) 条 · \(MSFormat.byteCount(package.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(MSToken.text2)
                }
                Spacer(minLength: 0)
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MSToken.orange)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? MSToken.orange.opacity(0.14) : Color.clear)
        )
        .contextMenu {
            Button("设为当前包", systemImage: "checkmark.circle") {
                store.switchActive(to: package.id)
                filter.projectID = nil
            }
            Divider()
            Button("移除本地副本…", systemImage: "trash", role: .destructive) {
                store.removePackage(id: package.id)
                if filter.projectID != nil { filter.projectID = nil }
            }
        }
    }

    // MARK: 工程树

    private var allProjectsRow: some View {
        projectLabel(title: "全部工程", systemImage: "folder.fill", detail: "全部记录", isSelected: filter.projectID == nil)
            .contentShape(Rectangle())
            .onTapGesture { filter.projectID = nil }
    }

    private func projectRow(_ project: ProjectDTO, payload: LibraryPayload) -> some View {
        let isSelected = filter.projectID == project.id
        let siteCount = LedgerQuery.siteCounts(from: payload)[project.id] ?? 0
        let recordCount = recordCounts(in: payload)[project.id] ?? 0
        let detail = "\(recordCount) 条 · \(siteCount) 个地点"
        return projectLabel(title: project.name, systemImage: "folder", detail: detail, isSelected: isSelected)
            .contentShape(Rectangle())
            .onTapGesture { filter.projectID = isSelected ? nil : project.id }
    }

    private func projectLabel(title: String, systemImage: String, detail: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(isSelected ? MSToken.orange : MSToken.text2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(MSToken.text)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? MSToken.orange.opacity(0.14) : Color.clear)
        )
    }

    /// 各工程的记录数（不含回收站）。
    private func recordCounts(in payload: LibraryPayload) -> [String: Int] {
        var counts: [String: Int] = [:]
        for capture in payload.captures where capture.deletedAt == nil {
            guard let projectID = capture.projectId else { continue }
            counts[projectID, default: 0] += 1
        }
        return counts
    }

    // MARK: 底部摘要

    private var summaryFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            if let package = store.activePackage {
                Text("当前包：\(package.sourceFolderName)")
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
                    .lineLimit(1)
                Text("导入于 \(MSFormat.minute(package.importedAt))")
                    .font(.caption2)
                    .foregroundStyle(MSToken.text2)
            } else {
                Text("尚未导入备份包")
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
