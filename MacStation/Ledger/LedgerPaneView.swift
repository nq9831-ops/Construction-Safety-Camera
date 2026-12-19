import CSCore
import SwiftUI

// MARK: - 台账详情面板

/// 表格 + 多条件筛选工具栏。数据源是激活包的只读库快照。
struct LedgerPaneView: View {
    @EnvironmentObject private var store: PackageLibraryStore
    @Binding var filter: LedgerFilter

    /// 表格排序（由列头点击驱动，`sorted(using:)` 直接消费）。
    @State private var sortOrder: [KeyPathComparator<LedgerRow>] = [
        KeyPathComparator(\LedgerRow.capturedAt, order: .reverse)
    ]
    @State private var selection: LedgerRow.ID?
    @State private var showDatePicker = false

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch store.payloadPhase {
            case .empty:
                emptyLibraryView
            case .loading:
                ProgressView {
                    Text("正在解码库快照…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked:
                lockedView
            case .failed(let message):
                failedView(message)
            case .ready:
                if let payload = store.activePayload {
                    ledgerTable(payload)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            toolbarContent
        }
    }

    // MARK: 表格

    private func ledgerTable(_ payload: LibraryPayload) -> some View {
        let extended = store.activeExtended
        let rows = LedgerQuery.rows(from: payload, filter: filter, extended: extended)
            .sorted(using: sortOrder)
        return VStack(spacing: 0) {
            statusStrip(rows: rows)
            if rows.isEmpty {
                emptyResultView(isFiltering: filter.isFiltering)
            } else {
                Table(rows, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("时间", value: \.capturedAt) { row in
                        Text(MSFormat.time(row.capturedAt))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(MSToken.text)
                    }
                    .width(min: 140, ideal: 150)

                    TableColumn("栏目", value: \.categoryName) { row in
                        HStack(spacing: 5) {
                            Image(systemName: MSCategory.symbol(for: row.categoryID))
                                .foregroundStyle(
                                    MSCategory.isHazard(row.categoryID) ? MSToken.danger : MSToken.accent
                                )
                            Text(row.categoryName)
                                .foregroundStyle(MSToken.text)
                        }
                        .font(.system(size: 12))
                    }
                    .width(min: 76, ideal: 90)

                    TableColumn("检查项", value: \.itemName) { row in
                        Text(row.itemName.isEmpty ? "未填写" : row.itemName)
                            .foregroundStyle(row.itemName.isEmpty ? MSToken.text2 : MSToken.text)
                            .font(.system(size: 12))
                    }
                    .width(min: 120, ideal: 200)

                    // 「隐患」列：包里有隐患关联数据就显「编号 · 状态」，没有就显「—」。
                    // （条件显列的 buildIf 要 macOS 14.4，本 target 钉在 14.0，
                    // 因此常驻列、按数据有无决定内容。）
                    TableColumn("隐患", value: \.hazardText) { row in
                        Text(row.hazardSummary ?? "—")
                            .font(.system(size: 12))
                            .foregroundStyle(row.hazardSummary == nil ? MSToken.text2 : MSToken.text)
                            .lineLimit(1)
                    }
                    .width(min: 96, ideal: 150)

                    TableColumn("工程", value: \.projectName) { row in
                        Text(row.projectName)
                            .font(.system(size: 12))
                            .foregroundStyle(MSToken.text)
                    }
                    .width(min: 100, ideal: 140)

                    TableColumn("地点", value: \.siteName) { row in
                        Text(row.siteName)
                            .font(.system(size: 12))
                            .foregroundStyle(MSToken.text)
                    }
                    .width(min: 90, ideal: 120)

                    TableColumn("备注", value: \.noteText) { row in
                        Text(row.noteText.isEmpty ? "—" : row.noteText)
                            .font(.system(size: 12))
                            .foregroundStyle(row.noteText.isEmpty ? MSToken.text2 : MSToken.text)
                            .lineLimit(2)
                    }
                    .width(min: 100, ideal: 220)

                    TableColumn("归档状态", value: \.archiveRank) { row in
                        archiveBadge(row.archiveState)
                    }
                    .width(min: 72, ideal: 84)
                }
                .contextMenu(forSelectionType: LedgerRow.ID.self) { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        Button("大图预览（原图）") { openPreview(row, variant: .original) }
                        Button("大图预览（水印图）") { openPreview(row, variant: .watermarked) }
                        Divider()
                        Text("时间：\(MSFormat.time(row.capturedAt))")
                            .font(.footnote)
                    }
                } primaryAction: { ids in
                    guard let id = ids.first, let row = rows.first(where: { $0.id == id }) else { return }
                    openPreview(row, variant: .original)
                }
            }
        }
    }

    /// 状态条：当前行数 + 筛选摘要（有筛选时给「清除」入口）。
    @ViewBuilder
    private func statusStrip(rows: [LedgerRow]) -> some View {
        HStack(spacing: 10) {
            if rows.isEmpty {
                Text("无记录")
            } else {
                Text("\(rows.count) 条记录")
            }
            if let interval = filter.dateInterval {
                Text("· \(MSFormat.day(interval.start)) – \(MSFormat.day(interval.end))")
            }
            if filter.isFiltering {
                Button("清除筛选") {
                    filter = .all
                }
                .font(.caption)
                .buttonStyle(.link)
            }
            Spacer()
            if filter.includeTrashed {
                Label("含回收站", systemImage: "trash")
                    .font(.caption)
                    .foregroundStyle(MSToken.amber)
            }
        }
        .font(.caption)
        .foregroundStyle(MSToken.text2)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(MSToken.bg.opacity(0.6))
    }

    private func archiveBadge(_ state: LedgerRow.ArchiveState) -> some View {
        let color: Color = {
            switch state {
            case .archived: MSToken.success
            case .pending: MSToken.amber
            case .trashed: MSToken.danger
            }
        }()
        return Text(state.rawValue)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // 栏目筛选
        ToolbarItemGroup {
            Menu {
                Button("全部栏目") { filter.categoryID = nil }
                Divider()
                ForEach(MSCategory.ordered, id: \.rawValue) { category in
                    Button {
                        filter.categoryID = category.rawValue
                    } label: {
                        Label(category.msDisplayName, systemImage: category.msSymbolName)
                    }
                }
            } label: {
                Label(
                    filter.categoryID.flatMap { MSCategory.name(for: $0) } ?? "栏目",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }

            // 日期范围
            Button {
                showDatePicker = true
            } label: {
                Label(dateRangeLabel, systemImage: "calendar")
            }
            .popover(isPresented: $showDatePicker, arrowEdge: .bottom) {
                DateRangePopover(filter: $filter)
            }

            // 关键词
            TextField("搜索检查项 / 工程 / 地点 / 备注", text: $filter.keyword)
                .frame(width: 200)

            // 筛选开关
            Menu {
                Toggle("包含回收站", isOn: $filter.includeTrashed)
                Toggle("只看隐患记录", isOn: $filter.hazardOnly)
                Divider()
                Button("清除全部筛选") { filter = .all }
            } label: {
                Label("筛选", systemImage: "slider.horizontal.3")
            }
        }

        // 工具入口
        ToolbarItemGroup {
            Button {
                openWindow(id: "verify-station")
            } label: {
                Label("验真站", systemImage: "checkmark.seal")
            }
            .help("拖入照片/视频，与当前库比对验真")

            Button {
                openWindow(id: "report-factory")
            } label: {
                Label("报告工厂", systemImage: "doc.text.below.magazine")
            }
            .help("生成《安全工作周报》PDF")

            Button {
                MSPanel.pickBackupFolder { url in store.beginImport(from: url) }
            } label: {
                Label("导入备份包", systemImage: "square.and.arrow.down")
            }
        }
    }

    private var dateRangeLabel: String {
        guard let interval = filter.dateInterval else { return "全部日期" }
        return "\(MSFormat.day(interval.start)) ~ \(MSFormat.day(interval.end))"
    }

    // MARK: 空态与异常态

    /// 没有任何备份包：给导入入口。
    private var emptyLibraryView: some View {
        VStack(spacing: 16) {
            Image(systemName: "shippingbox")
                .font(.system(size: 48))
                .foregroundStyle(MSToken.text2)
            VStack(spacing: 6) {
                Text("尚未导入备份包")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(MSToken.text)
                Text("导入 .cscbackup 备份包后，这里就是只读台账。备份包是一个内含 manifest.json、library.enc 与照片密文的文件夹。")
                    .font(.callout)
                    .foregroundStyle(MSToken.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button {
                MSPanel.pickBackupFolder { url in store.beginImport(from: url) }
            } label: {
                Label("导入备份包…", systemImage: "square.and.arrow.down.on.square")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
        }
        .padding(40)
    }

    /// 有包但筛选后无记录。
    private func emptyResultView(isFiltering: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: isFiltering ? "line.3.horizontal.decrease.circle" : "tray")
                .font(.system(size: 40))
                .foregroundStyle(MSToken.text2)
            Text(isFiltering ? "没有符合筛选条件的记录" : "备份包里没有可见记录")
                .font(.headline)
                .foregroundStyle(MSToken.text)
            if isFiltering {
                Button("清除筛选") { filter = .all }
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 钥匙串里没有主密钥（罕见）：请用户输密码重新解锁。
    private var lockedView: some View {
        UnlockPanelView()
            .frame(maxWidth: 380)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(MSToken.amber)
            Text("库快照加载失败")
                .font(.headline)
                .foregroundStyle(MSToken.text)
            Text(message)
                .font(.callout)
                .foregroundStyle(MSToken.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("重试") { store.reloadActivePayload() }
                .buttonStyle(.bordered)
        }
        .padding(40)
    }

    // MARK: 预览

    private func openPreview(_ row: LedgerRow, variant: PhotoPreviewContext.Variant) {
        guard let photo = pickPhoto(of: row, for: variant) else { return }
        guard let packageID = store.activePackageID else { return }
        openWindow(
            id: "photo-preview",
            value: PhotoPreviewContext(
                packageID: packageID,
                captureID: row.captureID,
                photoID: photo.id,
                variantRaw: variant.rawValue
            )
        )
    }

    /// 该变体优先取对应角色的照片：原图看首选照片，水印图看同样首选。
    private func pickPhoto(of row: LedgerRow, for variant: PhotoPreviewContext.Variant) -> PhotoDTO? {
        let photos = row.photos.filter { !$0.isVideo }
        if photos.isEmpty { return row.photos.first }
        return photos.first
    }
}

// MARK: - 日期范围弹层

/// 日期范围选择：快捷区间 + 精确两端。
struct DateRangePopover: View {
    @Binding var filter: LedgerFilter
    @Environment(\.dismiss) private var dismiss

    @State private var startDate = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
    @State private var endDate = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("日期范围")
                .font(.headline)
                .foregroundStyle(MSToken.text)

            HStack {
                DatePicker("从", selection: $startDate, displayedComponents: [.date])
                DatePicker("到", selection: $endDate, in: startDate..., displayedComponents: [.date])
            }

            HStack(spacing: 8) {
                presetButton("最近 7 天", days: -7)
                presetButton("最近 30 天", days: -30)
                presetButton("最近 90 天", days: -90)
            }

            HStack {
                Button("清除") {
                    filter.dateInterval = nil
                    dismiss()
                }
                Spacer()
                Button("应用") {
                    let calendar = Calendar.current
                    let start = calendar.startOfDay(for: startDate)
                    let end = (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDate)) ?? endDate)
                    filter.dateInterval = DateInterval(start: start, end: end)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func presetButton(_ title: String, days: Int) -> some View {
        Button(title) {
            let calendar = Calendar.current
            startDate = calendar.date(byAdding: .day, value: days, to: .now) ?? .now
            endDate = .now
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

// MARK: - 解锁面板

/// 钥匙串缺主密钥时的密码解锁界面。
struct UnlockPanelView: View {
    @EnvironmentObject private var store: PackageLibraryStore
    @State private var password = ""

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield")
                .font(.system(size: 40))
                .foregroundStyle(MSToken.accent)
            Text("此备份包需要解锁")
                .font(.headline)
                .foregroundStyle(MSToken.text)
            Text("管理台在本机钥匙串保存每个备份包的主密钥；该条目缺失时（如清理过钥匙串），需重新输入备份密码解锁。")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
                .multilineTextAlignment(.center)

            if case .failed(let message) = store.payloadPhase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(MSToken.danger)
                    .multilineTextAlignment(.center)
            }

            SecureField("备份密码", text: $password)
                .onSubmit(submit)

            Button("解锁") { submit() }
                .buttonStyle(.borderedProminent)
                .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(24)
        .msMaterialCard()
    }

    private func submit() {
        store.unlockActive(password: password)
        password = ""
    }
}
