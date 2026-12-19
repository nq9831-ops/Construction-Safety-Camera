import CSCore
import SwiftData
import SwiftUI
import UIKit

/// 图库 / 台账：专职安全员的记录工作台。
///
/// 自上而下：分段分组（日期 / 工程 / 栏目）→ 统计三卡 → 待归档提示条 →
/// 九栏目 chips → 记录网格。双指捏合在「全部 / 月 / 年」三级汇总之间切换
/// （对齐系统图库手感）；多选态提供分享 / 存相册 / ZIP / 移动 / 删除的批量栏。
struct LedgerView: View {
    // MARK: - 内部类型

    /// 分组分段：日期 / 工程 / 栏目。
    private enum Segment: Hashable {
        case date, project, category
    }

    /// 捏合缩放级别：全部（展开）→ 月 → 年，逐级汇总。
    private enum ZoomLevel {
        case all, month, year
    }

    /// 本页会呈现的弹层，集中管理避免一排零散的 Bool。
    private enum LedgerSheet: Int, Identifiable {
        case trash, verify, pdf, rebake
        case share, save, zip, move
        case hazardLedger, monthlyReport

        var id: Int { rawValue }

        /// 这些弹层以「已选」记录为操作对象，关闭即操作收尾，应退出多选。
        static func exitsSelection(_ sheet: Self) -> Bool {
            switch sheet {
            case .share, .save, .zip, .move: true
            case .trash, .verify, .pdf, .rebake, .hazardLedger, .monthlyReport: false
            }
        }
    }

    // MARK: - 数据

    @EnvironmentObject private var env: AppEnvironment
    /// 与 `env.captures()` 同口径：不含回收站、按拍摄时间倒序。
    /// 用 @Query 让 trash / archive 等写操作落库后界面自动刷新。
    @Query(
        filter: #Predicate<Capture> { $0.deletedAt == nil },
        sort: [SortDescriptor(\Capture.capturedAt, order: .reverse)]
    ) private var captures: [Capture]

    /// 栏目（按实体 sortOrder）：栏目可配置后，分组与 chips 以库内实体为准，
    /// 不再读内置 enum（enum 仅在库空时兜底，见 `CategoryDisplay.entries(from:)`）。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]

    // MARK: - 界面状态

    @State private var segment: Segment = .date
    @State private var selectedCategory: String?
    @State private var pendingOnly = false
    @State private var zoom: ZoomLevel = .all
    /// 汇总卡点选后的年 / 月下钻过滤条件（nil = 不下钻）。
    @State private var drillYear: Int?
    @State private var drillMonth: Int?
    @State private var isMultiSelect = false
    @State private var selectedIds: Set<String> = []
    @State private var sheet: LedgerSheet?
    @State private var confirmDelete = false
    @State private var detail: LedgerDetailPayload?
    @StateObject private var thumbs = LedgerThumbCache()

    /// 网格三列、间距 2pt（月 / 年汇总卡共用）。
    private let gridColumns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    // MARK: - 派生数据

    /// 当前筛选结果：年 / 月下钻 → 栏目 chip → 只看待归档。
    /// 右上菜单的导出 / 重烧、统计卡、详情页滑动的列表都以此为唯一口径。
    private var filtered: [Capture] {
        var list = drillFiltered
        if let category = selectedCategory {
            list = list.filter { $0.categoryId == category }
        }
        if pendingOnly {
            list = list.filter { !$0.isArchived }
        }
        return list
    }

    /// 只受年 / 月下钻影响的基数（chips 数量、汇总卡用）。
    private var drillFiltered: [Capture] {
        let calendar = Calendar.current
        var list = captures
        if let year = drillYear {
            list = list.filter { calendar.component(.year, from: $0.capturedAt) == year }
            if let month = drillMonth {
                list = list.filter { calendar.component(.month, from: $0.capturedAt) == month }
            }
        }
        return list
    }

    private var pendingCount: Int { filtered.lazy.filter { !$0.isArchived }.count }
    private var todayCount: Int { filtered.filter { Calendar.current.isDateInToday($0.capturedAt) }.count }
    private var hazardCount: Int { filtered.filter { CategoryDisplay.isHazard($0.categoryId) }.count }

    /// chips 数量角标只受年 / 月下钻影响：若跟着栏目筛选走，选中某栏目后
    /// 其它 chips 全部归零，「还有多少」的参考意义就没了。
    private var chipCounts: [String: Int] {
        Dictionary(grouping: drillFiltered, by: { $0.categoryId }).mapValues(\.count)
    }

    private var selectedCaptures: [Capture] { filtered.filter { selectedIds.contains($0.id) } }

    private var allSelected: Bool {
        !filtered.isEmpty && selectedIds.count >= filtered.count
    }

    /// 「全部」级的分组网格。
    private var groups: [LedgerGroup] {
        switch segment {
        case .date:
            let calendar = Calendar.current
            return Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.capturedAt) }
                .sorted { $0.key > $1.key }
                .map { day, items in
                    LedgerGroup(id: String(day.timeIntervalSince1970), title: Self.dayHeader(day, count: items.count), captures: items)
                }
        case .project:
            // 工程名取当前归档名、缺失退回快照（与 env.projectName(for:) 同语义）。
            // 逐条 fetch 太贵，先建 id → 名字典再分组。
            let names = Dictionary(uniqueKeysWithValues: env.projects().map { ($0.id, $0.name) })
            return Dictionary(grouping: filtered) { capture -> String in
                let snapshot = capture.projectNameSnapshot
                return names[capture.projectId ?? ""] ?? (snapshot.isEmpty ? "未命名工程" : snapshot)
            }
            .sorted { ($0.value.first?.capturedAt ?? .distantPast) > ($1.value.first?.capturedAt ?? .distantPast) }
            .map { name, items in LedgerGroup(id: name, title: name, captures: items) }
        case .category:
            // 栏目按实体 sortOrder 出组；库外 id（如已删自定义栏目）排在最后（按组内最新时间）。
            let byCategory = Dictionary(grouping: filtered, by: { $0.categoryId })
            var result: [LedgerGroup] = CategoryDisplay.entries(from: categoryRows).compactMap { entry in
                guard let items = byCategory[entry.id] else { return nil }
                return LedgerGroup(id: entry.id, title: entry.name, captures: items)
            }
            let known = Set(categoryRows.map(\.id))
            let unknown = byCategory
                .filter { !known.contains($0.key) }
                .sorted { ($0.value.first?.capturedAt ?? .distantPast) > ($1.value.first?.capturedAt ?? .distantPast) }
                .map { id, items in LedgerGroup(id: id, title: CategoryDisplay.name(for: id), captures: items) }
            result.append(contentsOf: unknown)
            return result
        }
    }

    /// 月 / 年汇总级的卡片组。
    private var summaries: [LedgerSummary] {
        let calendar = Calendar.current
        switch zoom {
        case .all:
            return []
        case .month:
            return Dictionary(grouping: filtered) { capture -> Date in
                calendar.date(from: calendar.dateComponents([.year, .month], from: capture.capturedAt)) ?? .distantPast
            }
            .sorted { $0.key > $1.key }
            .compactMap { monthStart, items in
                let comps = calendar.dateComponents([.year, .month], from: monthStart)
                guard let year = comps.year, let month = comps.month else { return nil }
                return LedgerSummary(
                    id: "\(year)-\(month)",
                    title: "\(year)年\(month)月",
                    count: items.count,
                    cover: items[0],
                    year: year,
                    month: month
                )
            }
        case .year:
            return Dictionary(grouping: filtered) { calendar.component(.year, from: $0.capturedAt) }
                .sorted { $0.key > $1.key }
                .map { year, items in
                    LedgerSummary(id: "\(year)", title: "\(year)年", count: items.count, cover: items[0], year: year, month: nil)
                }
        }
    }

    /// 日期分组头：今天 / 昨天用中文，其余只写日期。
    private static func dayHeader(_ day: Date, count: Int) -> String {
        let date = CSFormat.monthDay(day)
        if Calendar.current.isDateInToday(day) { return "今天 · \(date)（\(count) 张）" }
        if Calendar.current.isDateInYesterday(day) { return "昨天 · \(date)（\(count) 张）" }
        return "\(date)（\(count) 张）"
    }

    // MARK: - 视图

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Group {
                    if captures.isEmpty {
                        emptyLibrary
                    } else {
                        content
                    }
                }
            }
            .background(CSToken.bg)
            // 标题与右上角按钮画在页面顶部一行（见 header），系统导航栏整条藏掉。
            .toolbar(.hidden, for: .navigationBar)
            // 多选时藏标签栏给批量栏让位；退出用 .automatic（不要 .visible，真机曾整页空白）。
            .toolbar(isMultiSelect ? Visibility.hidden : Visibility.automatic, for: .tabBar)
            .safeAreaInset(edge: .bottom) {
                if isMultiSelect { batchBar }
            }
            .sheet(item: $sheet) { present($0) }
            .onChange(of: sheet) { old, new in
                if let old, new == nil, LedgerSheet.exitsSelection(old) {
                    exitSelection()
                }
            }
            .confirmationDialog("删除所选记录", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除 \(selectedIds.count) 条", role: .destructive) {
                    env.trash(selectedCaptures)
                    exitSelection()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("移入最近删除，30 天内可恢复")
            }
            .fullScreenCover(item: $detail) { payload in
                CaptureDetailView(captures: payload.captures, startIndex: payload.startIndex)
                    // 详情查看器（黑场 + 毛玻璃面板 + 白字）钉住深色，浅色主题下不变。
                    .preferredColorScheme(.dark)
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isMultiSelect {
                    selectAllRow
                } else {
                    LedgerBackupHealthBanner()
                    segmentPicker
                    statCards
                    pendingBar
                    chipsRow
                    drillChipRow
                }
                mainArea
            }
            .padding(.top, 6)
            .padding(.bottom, 16)
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView("还没有照片", systemImage: "camera", description: Text("打开相机拍下第一张巡检记录"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 标题栏

    /// 页面顶行：渐变大标题 + 「选择」+「⋯」。
    ///
    /// 系统导航栏画不出渐变标题；把标题放进导航栏 leading 位的话，iOS 26 会把它
    /// 折进左上角的「⋯」更多菜单（标题整条不见）。所以这一行直接画在内容里。
    private var header: some View {
        HStack(spacing: 10) {
            titleItem
            Spacer(minLength: 8)
            selectionButton
            if !isMultiSelect { overflowMenu }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var titleItem: some View {
        if isMultiSelect {
            Text("已选 \(selectedIds.count) 条")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(CSToken.text)
        } else {
            Text("图库")
                .font(.system(size: CSToken.largeTitleSize, weight: .bold))
                .gradientText(CSToken.largeTitleGradient)
        }
    }

    private var selectionButton: some View {
        Button {
            if isMultiSelect {
                exitSelection()
            } else {
                enterSelection(startingWith: nil)
            }
        } label: {
            Text(isMultiSelect ? "取消" : "选择")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(CSToken.accent)
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier(isMultiSelect ? "ledger.batch.cancel" : "ledger.select")
    }

    private var overflowMenu: some View {
        Menu {
            Button { sheet = .hazardLedger } label: { Label("隐患台账", systemImage: "exclamationmark.triangle") }
            Button { sheet = .monthlyReport } label: { Label("月检报告", systemImage: "doc.badge.clock") }
            Divider()
            Button { sheet = .trash } label: { Label("最近删除", systemImage: "trash") }
            Button { sheet = .verify } label: { Label("扫码校验", systemImage: "qrcode.viewfinder") }
            Button { sheet = .pdf } label: { Label("导出 PDF 项目包", systemImage: "doc.richtext") }
            Button { sheet = .rebake } label: { Label("重烧水印", systemImage: "paintbrush") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(CSToken.accent)
        }
        .accessibilityIdentifier("ledger.menu")
    }

    // MARK: 筛选区

    private var segmentPicker: some View {
        Picker("分组方式", selection: $segment) {
            Text("日期").tag(Segment.date).accessibilityIdentifier("ledger.segment.date")
            Text("工程").tag(Segment.project).accessibilityIdentifier("ledger.segment.project")
            Text("栏目").tag(Segment.category).accessibilityIdentifier("ledger.segment.category")
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
    }

    private var statCards: some View {
        HStack(spacing: 10) {
            statCard("今日", id: "ledger.stat.today") {
                Text("\(todayCount)")
                    .font(.system(size: 19, weight: .bold))
                    .gradientText(CSToken.ledgerStatNumberGradient)
            }
            statCard("待归档", id: "ledger.stat.pending") {
                Text("\(pendingCount)")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(CSToken.amber)
            }
            statCard("隐患", id: "ledger.stat.hazard") {
                Text("\(hazardCount)")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(CSToken.danger)
            }
        }
        .padding(.horizontal, 16)
    }

    private func statCard(_ title: String, id: String, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(CSToken.text2)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.vertical, 10)
        .statCardStyle()
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(id)
    }

    /// 待归档提示条：点击切换「只看待归档」；过滤中描边加粗。
    @ViewBuilder private var pendingBar: some View {
        if pendingCount > 0 {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { pendingOnly.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.amber)
                    (Text("\(pendingCount) 张待归档").fontWeight(.semibold).foregroundStyle(CSToken.text)
                        + Text(" · 拍了还没确认").foregroundStyle(CSToken.text.opacity(0.85)))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Text("去归档 ›")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(CSToken.amber)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    CSToken.pendingBarFill,
                    in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                        .strokeBorder(CSToken.pendingBarBorder, lineWidth: pendingOnly ? 2 : 1)
                )
            }
            .buttonStyle(.pressScale)
            .accessibilityIdentifier("ledger.pending")
            .padding(.horizontal, 16)
        }
    }

    /// 九栏目 chips：常驻横向滚动，单选。
    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                CSTagChip(title: "全部", isSelected: selectedCategory == nil) {
                    withAnimation { selectedCategory = nil }
                }
                .accessibilityIdentifier("ledger.chip.all")
                ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                    CSTagChip(
                        title: entry.name,
                        isSelected: selectedCategory == entry.id,
                        count: chipCounts[entry.id] ?? 0
                    ) {
                        withAnimation { selectedCategory = entry.id }
                    }
                    .accessibilityIdentifier("ledger.chip.\(entry.id)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    /// 年 / 月下钻过滤的撤销入口。
    @ViewBuilder private var drillChipRow: some View {
        if let year = drillYear {
            HStack(spacing: 8) {
                Button {
                    withAnimation { drillYear = nil; drillMonth = nil }
                } label: {
                    HStack(spacing: 6) {
                        Text(drillLabel(year: year, month: drillMonth))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CSToken.text)
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(CSToken.text2)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 9)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(CSToken.glassStroke, lineWidth: 1))
                }
                .buttonStyle(.pressScale)
                Spacer()
            }
            .padding(.horizontal, 16)
        }
    }

    private func drillLabel(year: Int, month: Int?) -> String {
        if let month { "\(year)年\(month)月" } else { "\(year)年" }
    }

    /// 多选态的「全选 / 取消全选」chip（设计稿放在标题下方）。
    private var selectAllRow: some View {
        HStack {
            Button {
                selectedIds = allSelected ? [] : Set(filtered.map(\.id))
            } label: {
                Text(allSelected ? "取消全选" : "全选")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(CSToken.glassStroke, lineWidth: 1))
            }
            .buttonStyle(.pressScale)
            .disabled(filtered.isEmpty)
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    // MARK: 网格

    @ViewBuilder private var mainArea: some View {
        if filtered.isEmpty {
            ContentUnavailableView {
                Label("没有符合条件的记录", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("试试清除筛选或切换分组")
            } actions: {
                Button("清除筛选") { clearFilters() }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, minHeight: 420)
        } else {
            switch zoom {
            case .all: groupedGrid
            case .month, .year: summaryGrid
            }
        }
    }

    private var groupedGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 2) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.captures) { capture in
                        cell(for: capture)
                    }
                } header: {
                    Text(group.title)
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 2)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                }
            }
        }
        .gesture(magnifyGesture)
    }

    private func cell(for capture: Capture) -> some View {
        LedgerGridCell(
            capture: capture,
            images: env.images,
            thumbs: thumbs,
            isMultiSelect: isMultiSelect,
            isSelected: selectedIds.contains(capture.id),
            isVideo: env.isVideo(capture)
        )
        .contentShape(Rectangle())
        .onTapGesture { handleCellTap(capture) }
        .onLongPressGesture(minimumDuration: 0.45) {
            enterSelection(startingWith: capture)
        }
    }

    private var summaryGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 2) {
            ForEach(summaries) { summary in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        drillYear = summary.year
                        drillMonth = summary.month
                        zoom = .all
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        summaryCover(summary)
                            .overlay(alignment: .topTrailing) {
                                Text("\(summary.count) 张")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.45), in: Capsule())
                                    .padding(4)
                            }
                        Text(summary.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CSToken.text)
                            .lineLimit(1)
                    }
                    .padding(2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 8)
        .gesture(magnifyGesture)
    }

    @ViewBuilder private func summaryCover(_ summary: LedgerSummary) -> some View {
        Group {
            if let photo = summary.cover.photos.first, let image = thumbs.image(for: photo, loader: env.images) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(CSToken.panel2)
            }
        }
        .squareThumbnail()
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: 批量栏

    private var batchBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(CSToken.separator)
                .frame(height: 1)
            HStack(spacing: 0) {
                batchItem("分享", icon: "square.and.arrow.up", tint: CSToken.text, id: "ledger.batch.share") { sheet = .share }
                batchItem("存相册", icon: "arrow.down.to.line", tint: CSToken.text, id: "ledger.batch.save") { sheet = .save }
                batchItem("ZIP", icon: "shippingbox", tint: CSToken.text, id: "ledger.batch.zip") { sheet = .zip }
                batchItem("移动", icon: "folder", tint: CSToken.text, id: "ledger.batch.move") { sheet = .move }
                batchItem("删除", icon: "trash", tint: CSToken.danger, id: "ledger.batch.delete") { confirmDelete = true }
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
        .background {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .bottom)
        }
        .disabled(selectedIds.isEmpty)
    }

    private func batchItem(_ title: String, icon: String, tint: Color, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.system(size: 10))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier(id)
    }

    // MARK: - 弹层

    @ViewBuilder private func present(_ sheet: LedgerSheet) -> some View {
        switch sheet {
        case .trash: TrashView()
        case .verify: VerifyView()
        case .pdf: ExportSheet(captures: filtered, initialMode: .pdf)
        case .rebake: RebakeSheet(captures: filtered)
        case .share: ExportSheet(captures: selectedCaptures, initialMode: .share)
        case .save: ExportSheet(captures: selectedCaptures, initialMode: .saveToPhotos)
        case .zip: ExportSheet(captures: selectedCaptures, initialMode: .zip)
        case .move: MoveSheet(captures: selectedCaptures)
        case .hazardLedger: HazardListView()
        case .monthlyReport: MonthlyReportSheet()
        }
    }

    // MARK: - 交互

    private func handleCellTap(_ capture: Capture) {
        if isMultiSelect {
            if selectedIds.contains(capture.id) {
                selectedIds.remove(capture.id)
            } else {
                selectedIds.insert(capture.id)
            }
        } else if let payload = LedgerDetailPayload.of(filtered, capture: capture) {
            detail = payload
        }
    }

    private func enterSelection(startingWith capture: Capture?) {
        withAnimation {
            isMultiSelect = true
            // 多选只在「全部」级网格上操作，从汇总态进入先展开回来。
            zoom = .all
        }
        if let capture {
            selectedIds.insert(capture.id)
        }
    }

    private func exitSelection() {
        withAnimation {
            isMultiSelect = false
            selectedIds = []
        }
    }

    private func clearFilters() {
        withAnimation {
            selectedCategory = nil
            pendingOnly = false
            drillYear = nil
            drillMonth = nil
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onEnded { value in
                handleMagnification(value.magnification)
            }
    }

    /// 手势结束时判定一次：>1.2 放大进入上一级汇总，<0.85 缩小回到下一级。
    private func handleMagnification(_ magnification: CGFloat) {
        guard !isMultiSelect else { return }
        let target: ZoomLevel?
        switch zoom {
        case .all:
            target = magnification > 1.2 ? .month : nil
        case .month:
            if magnification > 1.2 {
                target = .year
            } else if magnification < 0.85 {
                target = .all
            } else {
                target = nil
            }
        case .year:
            target = magnification < 0.85 ? .month : nil
        }
        guard let target else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            zoom = target
            // 换汇总级别时清掉旧的年 / 月下钻，汇总始终覆盖当前筛选的全部记录。
            drillYear = nil
            drillMonth = nil
        }
    }
}

// MARK: - 网格单格

/// 缩略图 + 时间角标；隐患 / 待归档 / 视频 / 勾选圈按需叠加。
private struct LedgerGridCell: View {
    let capture: Capture
    let images: ImageLoader
    let thumbs: LedgerThumbCache
    let isMultiSelect: Bool
    let isSelected: Bool
    let isVideo: Bool

    var body: some View {
        thumbnail
            .squareThumbnail()
            .ledgerOverlay(alignment: .bottomTrailing, if: true) { timeBadge }
            .ledgerOverlay(alignment: .bottomLeading, if: isVideo) { videoBadge }
            .ledgerOverlay(alignment: .topLeading, if: showHazard) { hazardBadge }
            .ledgerOverlay(alignment: .topTrailing, if: showPendingDot) { pendingDot }
            .ledgerOverlay(alignment: .topLeading, if: isMultiSelect) { checkCircle }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("ledger.cell.\(capture.id)")
    }

    private var showHazard: Bool { !isMultiSelect && CategoryDisplay.isHazard(capture.categoryId) }
    private var showPendingDot: Bool { !isMultiSelect && !capture.isArchived }

    /// 只读明文缩略图（同步），拿不到显示灰底占位；滚动全程不解密原图。
    @ViewBuilder private var thumbnail: some View {
        if let photo = capture.photos.first, let image = thumbs.image(for: photo, loader: images) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(CSToken.panel2)
        }
    }

    private var timeBadge: some View {
        Text(CSFormat.clock(capture.capturedAt))
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.85), radius: 2)
            .padding(5)
    }

    private var videoBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "play.fill")
                .font(.system(size: 8.5, weight: .bold))
            Text(CSFormat.duration(capture.photos.first?.durationSeconds ?? 0))
                .font(.system(size: 9.5, weight: .medium))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.85), radius: 2)
        .padding(5)
    }

    private var hazardBadge: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(CSToken.yellow)
            .shadow(color: .black.opacity(0.7), radius: 1.5)
            .padding(5)
    }

    private var pendingDot: some View {
        Circle()
            .fill(CSToken.orange)
            .frame(width: 7, height: 7)
            .padding(6)
    }

    /// 多选勾选圈：systemBlue 实心 ✓ 是 iOS 的选择语义。
    private var checkCircle: some View {
        ZStack {
            if isSelected {
                Circle().fill(Color(uiColor: .systemBlue))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(.black.opacity(0.35))
                Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
            }
        }
        .frame(width: 20, height: 20)
        .padding(6)
    }
}
