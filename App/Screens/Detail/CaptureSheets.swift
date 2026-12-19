import CSCore
import SwiftData
import SwiftUI
import UIKit

// MARK: - 编辑弹层（需求 7）

/// 编辑弹层：备注 / 栏目 / 检查项 / 标签，并提供「移动到」入口。
///
/// 栏目与检查项一经改动就必须重烧水印——水印已烧进像素，若只改台账索引，
/// 「看照片对台账」和「按台账找照片」两个流程会对不上。重烧前必须清 ImageLoader
/// 的解码缓存：重烧写回同一路径，缓存键不变，不清就会继续显示旧像素。
struct CaptureEditSheet: View {
    let capture: Capture

    @EnvironmentObject private var env: AppEnvironment
    /// 栏目菜单数据源：库内实体按 sortOrder（enum 仅库空时兜底）。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]
    @Environment(\.dismiss) private var dismiss

    @State private var categoryId = ""
    @State private var itemName = ""
    @State private var note = ""
    @State private var tags: [String] = []
    @State private var tagInput = ""
    @State private var showMoveSheet = false
    @State private var rebakeHintVisible = false

    init(capture: Capture) {
        self.capture = capture
        _categoryId = State(initialValue: capture.categoryId)
        _itemName = State(initialValue: capture.itemName)
        _note = State(initialValue: capture.note ?? "")
        _tags = State(initialValue: capture.tags.map(\.name))
    }

    private var categoryChanged: Bool { categoryId != capture.categoryId }
    private var itemChanged: Bool { itemName != capture.itemName }

    /// 建议标签：库里已有、尚未添加的（取前 8 个，避免建议条过长）。
    private var suggestions: [String] {
        let existing = Set(tags)
        return Array(env.allTagNames().filter { !existing.contains($0) }.prefix(8))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    categoryField
                    itemField
                    noteField
                    tagSection
                    moveEntry
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(CSToken.bg)
            .navigationTitle("编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showMoveSheet) {
                MoveSheet(captures: [capture])
                    // 详情弹层链整体按深色设计：嵌套的移动弹层也钉深色。
                    .preferredColorScheme(.dark)
                    .presentationDetents([.large])
            }
            .overlay {
                if rebakeHintVisible {
                    Text("水印已按新的栏目 / 检查项重新生成")
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Capsule().fill(Color(hex: 0x2C2C2E).opacity(0.97)))
                        .transition(.opacity)
                }
            }
        }
        // 详情查看器与其弹层是白字黑场设计：钉住深色，浅色 App 主题下不变。
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
    }

    // MARK: - 字段

    private var categoryField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("栏目")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
            Menu {
                ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                    Button {
                        categoryId = entry.id
                    } label: {
                        Label(entry.name, systemImage: entry.symbolName)
                    }
                }
            } label: {
                HStack {
                    Label(
                        CategoryDisplay.name(for: categoryId, in: categoryRows),
                        systemImage: CategoryDisplay.symbol(for: categoryId)
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(CSToken.orange)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                }
                .padding(12)
                .background(fieldBackground)
            }
        }
    }

    private var itemField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("检查项")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
            TextField("检查项（可留空）", text: $itemName)
                .font(.system(size: 15))
                .padding(12)
                .background(fieldBackground)
        }
    }

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("备注")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
            TextField("补充备注…", text: $note, axis: .vertical)
                .font(.system(size: 15))
                .lineLimit(3...6)
                .padding(12)
                .background(fieldBackground)
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(CSToken.panel)
    }

    // MARK: - 标签

    private var tagSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("标签")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
            if !tags.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 76), spacing: 8)],
                    alignment: .leading, spacing: 8
                ) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 5) {
                            Text(tag)
                                .font(.system(size: 12))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Button {
                                tags.removeAll { $0 == tag }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(CSToken.text2)
                            }
                            .buttonStyle(.pressScale)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(CSToken.panel2, in: Capsule())
                    }
                }
            }
            TextField("输入标签后回车添加", text: $tagInput)
                .font(.system(size: 14))
                .submitLabel(.done)
                .onSubmit(addTag)
                .padding(12)
                .background(fieldBackground)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { name in
                            Button {
                                if !tags.contains(name) { tags.append(name) }
                            } label: {
                                Text("+ \(name)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(CSToken.accent)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(CSToken.panel, in: Capsule())
                            }
                            .buttonStyle(.pressScale)
                        }
                    }
                }
            }
        }
    }

    private func addTag() {
        let name = tagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !tags.contains(name) { tags.append(name) }
        tagInput = ""
    }

    // MARK: - 移动入口

    private var moveEntry: some View {
        Button {
            showMoveSheet = true
        } label: {
            HStack {
                Label("移动到", systemImage: "folder")
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
            }
            .padding(12)
            .background(fieldBackground)
        }
        .buttonStyle(.pressScale)
    }

    // MARK: - 保存

    private func save() {
        env.setNote(note, for: capture)
        env.setTags(tags, for: capture)
        if categoryChanged || itemChanged {
            // 规格要求：直接改记录字段，再重烧水印，使像素与台账一致
            capture.categoryId = categoryId
            capture.itemName = itemName
            // 重烧写回同一路径：不清解码缓存会继续显示旧像素
            env.images.clearCache()
            let rebaked = env.rebake(capture)
            if rebaked {
                // 视频没有水印可重烧（rebake 返回 false），只有照片才提示
                showHintThenDismiss()
                return
            }
        }
        dismiss()
    }

    /// 提示停留 1.2 秒再收起弹层，让用户看到重烧反馈。
    private func showHintThenDismiss() {
        withAnimation(.easeIn(duration: 0.2)) { rebakeHintVisible = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }
}

// MARK: - 移动弹层（需求 8）

/// 移动到：把记录改挂到另一个工程 / 地点。水印快照不动，只改台账索引（写审计）。
struct MoveSheet: View {
    let captures: [Capture]

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProjectID: String?
    @State private var selectedSiteID: String?
    @State private var expandedProjectID: String?

    /// 单条移动时高亮当前位置；批量移动的归属各不相同，不标。
    private var singleCapture: Capture? { captures.count == 1 ? captures.first : nil }

    private var canConfirm: Bool { selectedProjectID != nil || selectedSiteID != nil }

    var body: some View {
        NavigationStack {
            Group {
                if env.projects().isEmpty {
                    ContentUnavailableView(
                        "还没有工程",
                        systemImage: "folder.badge.plus",
                        description: Text("先到「设置 → 工程与地点」新建工程，再回来归档影像")
                    )
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(env.projects()) { project in
                                projectRow(project)
                                if expandedProjectID == project.id {
                                    ForEach(env.sites(of: project.id)) { site in
                                        siteRow(site, project: project)
                                    }
                                }
                            }
                            unarchiveButton
                        }
                        .padding(16)
                    }
                    .background(CSToken.bg)
                }
            }
            .navigationTitle("移动到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认移动") { confirm() }
                        .fontWeight(.semibold)
                        .disabled(!canConfirm)
                }
            }
            .onAppear {
                // 只展开当前位置方便对照，不预选（预选会让「确认移动」误触发出无意义写入）
                if let current = singleCapture?.projectId,
                   env.projects().contains(where: { $0.id == current }) {
                    expandedProjectID = current
                }
            }
        }
        // 本文件属于详情黑场弹层：白字按深色设计，钉住深色（图库批量移动入口同样生效）。
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
    }

    // MARK: - 行

    private func projectRow(_ project: Project) -> some View {
        let siteCount = env.sites(of: project.id).count
        let isSelected = selectedProjectID == project.id
        return Button {
            // 选中工程即展开地点；可只选工程不选地点
            selectedProjectID = project.id
            selectedSiteID = nil
            expandedProjectID = expandedProjectID == project.id ? nil : project.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "building.2")
                    .font(.system(size: 14))
                    .foregroundStyle(CSToken.accent)
                Text(project.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if singleCapture?.projectId == project.id {
                    Text("当前")
                        .font(.system(size: 11))
                        .foregroundStyle(CSToken.text2)
                }
                Spacer(minLength: 8)
                if isSelected, selectedSiteID == nil {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.accent)
                }
                Text("\(siteCount) 个地点")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                Image(systemName: expandedProjectID == project.id ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11))
                    .foregroundStyle(CSToken.text2)
            }
            .padding(12)
            .background(rowBackground(selected: isSelected))
        }
        .buttonStyle(.pressScale)
    }

    private func siteRow(_ site: Site, project: Project) -> some View {
        let isSelected = selectedSiteID == site.id
        return Button {
            selectedProjectID = project.id
            selectedSiteID = site.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(CSToken.text2)
                Text(site.name)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if singleCapture?.siteId == site.id {
                    Text("当前")
                        .font(.system(size: 11))
                        .foregroundStyle(CSToken.text2)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.accent)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(rowBackground(selected: isSelected))
            .padding(.leading, 18)
        }
        .buttonStyle(.pressScale)
    }

    private func rowBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? CSToken.panel2 : CSToken.panel)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? CSToken.accent.opacity(0.6) : .clear, lineWidth: 1)
            )
    }

    /// 底部「不归档到任何工程」：点了即执行（本身就是一次确认）。
    private var unarchiveButton: some View {
        Button {
            env.move(captures, to: nil, site: nil)
            dismiss()
        } label: {
            Label("不归档到任何工程", systemImage: "tray")
                .font(.system(size: 14))
                .foregroundStyle(CSToken.amber)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(CSToken.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .padding(.top, 6)
    }

    private func confirm() {
        let project = selectedProjectID.flatMap { env.project(id: $0) }
        let site = selectedSiteID.flatMap { env.site(id: $0) }
        env.move(captures, to: project, site: site)
        dismiss()
    }
}

// MARK: - 完整信息弹层（需求 9）

/// 完整信息：取证字段全量展示 + 审计记录。长按哈希可复制完整值。
struct FullInfoSheet: View {
    let capture: Capture

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    private var fullHash: String? {
        guard let hash = capture.photos.first?.originalHash, !hash.isEmpty else { return nil }
        return hash
    }

    private var coordinateText: String {
        if capture.lat == 0, capture.lng == 0 { return "定位不可用" }
        return String(format: "%.6f, %.6f", capture.lat, capture.lng)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    fieldRows
                    auditSection
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(CSToken.bg)
            .navigationTitle("完整信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        // 详情查看器的信息弹层：白字黑场设计，钉住深色避免浅色主题下看不清。
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 字段区

    private var fieldRows: some View {
        VStack(spacing: 0) {
            fullRow("栏目", value: CategoryDisplay.name(for: capture.categoryId), valueColor: CSToken.orange, bold: true)
            fullRow("检查项", value: capture.itemName.isEmpty ? "—" : capture.itemName)
            // SHA-256：只展示前 16 位前缀，长按（contextMenu）复制完整值
            HStack(alignment: .firstTextBaseline) {
                Text("SHA-256")
                    .font(.system(size: 13))
                    .foregroundStyle(CSToken.text2)
                Spacer(minLength: 12)
                if let hash = fullHash {
                    Text("\(hash.prefix(16))…")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = hash
                            } label: {
                                Label("复制完整哈希", systemImage: "doc.on.doc")
                            }
                        }
                } else {
                    Text("—")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.vertical, 9)
            dividerLine
            fullRow("地址", value: capture.addressCache ?? "—", wrap: true)
            fullRow("经纬度", value: coordinateText)
            fullRow("海拔", value: capture.altitude.map { String(format: "%.0f m", $0) } ?? "—")
            fullRow("方位角", value: capture.heading.map { String(format: "%.0f°", $0) } ?? "—")
            fullRow("定位精度", value: capture.locationAccuracy.map { String(format: "±%.0f m", $0) } ?? "—")
            fullRow("文件数", value: "\(capture.photos.count) 个")
            fullRow("备注", value: (capture.note?.isEmpty == false) ? capture.note! : "—", wrap: true)
            tagsRow
        }
    }

    @ViewBuilder
    private func fullRow(_ label: String, value: String, valueColor: Color = .white, bold: Bool = false, wrap: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13, weight: bold ? .semibold : .regular))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(wrap ? 4 : 1)
                .minimumScaleFactor(0.7)
        }
        .padding(.vertical, 9)
        dividerLine
    }

    @ViewBuilder
    private var tagsRow: some View {
        HStack(alignment: .top) {
            Text("标签")
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text2)
                .padding(.top, 9)
            Spacer(minLength: 12)
            if capture.tags.isEmpty {
                Text("—")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.vertical, 9)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 70), spacing: 6)],
                    alignment: .trailing, spacing: 6
                ) {
                    ForEach(capture.tags) { tag in
                        Text(tag.name)
                            .font(.system(size: 12))
                            .foregroundStyle(CSToken.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().strokeBorder(CSToken.accent.opacity(0.5), lineWidth: 1))
                    }
                }
                .padding(.vertical, 6)
            }
        }
        dividerLine
    }

    private var dividerLine: some View {
        Rectangle().fill(CSToken.separator).frame(height: 0.5)
    }

    // MARK: - 审计区（按时间倒序）

    private var auditSection: some View {
        let logs = capture.auditLogs.sorted { $0.at > $1.at }
        return VStack(alignment: .leading, spacing: 0) {
            Text("审计记录")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.top, 16)
                .padding(.bottom, 4)
            if logs.isEmpty {
                Text("暂无审计记录")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                    .padding(.vertical, 10)
            } else {
                ForEach(logs) { log in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(auditActionName(log.action))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(CSFormat.timestamp(log.at))
                                .font(.system(size: 11)).monospacedDigit()
                                .foregroundStyle(CSToken.text2)
                        }
                        if let field = log.field, !field.isEmpty {
                            Text("字段 \(field)：\(log.fromValue ?? "空") → \(log.toValue ?? "空")")
                                .font(.system(size: 12))
                                .foregroundStyle(CSToken.text2)
                        }
                    }
                    .padding(.vertical, 7)
                    dividerLine
                }
            }
        }
    }

    private func auditActionName(_ action: AuditAction) -> String {
        switch action {
        case .move: "移动归档"
        case .edit: "编辑元数据"
        case .delete: "删除"
        case .archive: "归档状态"
        }
    }
}
