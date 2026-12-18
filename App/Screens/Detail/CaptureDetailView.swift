import CSCore
import SwiftUI
import UIKit

/// 详情查看器：黑底全屏呈现，横向分页浏览记录，底部常驻信息面板与工具栏。
///
/// 结构：背景黑（随下拉进度降不透明度）→ 分页 ScrollView（每页一条记录）→
/// 顶部「‹ 图库 / 计数胶囊」浮层 → 底部 safeAreaInset 挂信息面板与工具栏。
/// 下拉关闭时整页（含面板工具栏）一起跟手，背景露出底下的图库——与系统相册的手感一致。
struct CaptureDetailView: View {
    let captures: [Capture]
    let startIndex: Int

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var displayCaptures: [Capture] = []
    @State private var pageID: String?
    @State private var zoomedIDs: Set<String> = []
    @State private var pullOffset: CGFloat = 0
    @State private var showOriginal = false
    @State private var panelExpanded = false
    @State private var panelDrag: CGFloat = 0
    @State private var showEditSheet = false
    @State private var showFullInfo = false
    @State private var showDeleteConfirm = false
    @State private var alertMessage: String?
    @State private var toast: String?
    @State private var mediaVersion = 0
    @State private var shareFileURL: URL?
    @State private var inspectorName = ""

    init(captures: [Capture], startIndex: Int) {
        self.captures = captures
        self.startIndex = startIndex
        let start = captures.indices.contains(startIndex) ? startIndex : 0
        _displayCaptures = State(initialValue: captures)
        _pageID = State(initialValue: captures.indices.contains(start) ? captures[start].id : nil)
    }

    // MARK: - 派生状态

    private var currentIndex: Int {
        displayCaptures.firstIndex(where: { $0.id == pageID })
            ?? min(startIndex, max(displayCaptures.count - 1, 0))
    }

    private var currentCapture: Capture? {
        displayCaptures.indices.contains(currentIndex) ? displayCaptures[currentIndex] : nil
    }

    /// 只看当前页的放大态：其它页的残留记录不影响分页开关。
    private var currentZoomed: Bool {
        guard let pageID else { return false }
        return zoomedIDs.contains(pageID)
    }

    private var currentIsVideo: Bool {
        guard let capture = currentCapture else { return false }
        return env.isVideo(capture)
    }

    /// dismissProgress 0…1：300pt 拉满，背景黑色不透明度同步降低（规格⑤）。
    private var dismissProgress: CGFloat { min(max(pullOffset / 300, 0), 1) }

    /// 展开的审计区最大高度；紧凑态面板只有六行信息。
    private var auditMaxHeight: CGFloat { 190 }

    /// 把手拖动时的实时增量：上拉为正，展开审计记录（对齐设计稿手势表「往上拖展开审计记录」）。
    private var auditVisibleHeight: CGFloat {
        let extra = (panelExpanded ? auditMaxHeight : 0) + panelDrag
        return max(0, min(extra, auditMaxHeight))
    }

    // MARK: - 布局

    var body: some View {
        ZStack(alignment: .top) {
            // 背景独立于内容：下拉时降不透明度，露出 fullScreenCover 底下的图库
            Color.black.opacity(1 - dismissProgress).ignoresSafeArea()
            if displayCaptures.isEmpty {
                emptyState
            } else {
                viewer
            }
        }
        .presentationBackground(.clear)
        .overlay(alignment: .bottom) { toastOverlay }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .sheet(isPresented: $showEditSheet) {
            if let capture = currentCapture {
                CaptureEditSheet(capture: capture)
            }
        }
        .sheet(isPresented: $showFullInfo) {
            if let capture = currentCapture {
                FullInfoSheet(capture: capture)
            }
        }
        .confirmationDialog("移入最近删除，30 天内可恢复", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deleteCurrent() }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: showEditSheet) { oldValue, newValue in
            // 编辑可能重烧了水印：递增版本号让当前页强制重新解码（缓存已在保存时清空）
            if oldValue, !newValue { mediaVersion += 1 }
        }
        .task(id: "share-\(currentCapture?.id ?? "none")-\(mediaVersion)") {
            await prepareShareFile()
        }
        .task {
            // Capture 不落拍摄人（水印烧录时才取），这里用当前档案名展示
            inspectorName = env.profile().inspectorName
        }
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
        }
        .onDisappear {
            // 离开详情：临时明文分享文件立刻清理
            if let url = shareFileURL {
                try? FileManager.default.removeItem(at: url)
                shareFileURL = nil
            }
        }
    }

    /// 分页 + 顶栏 + 底部面板的整组内容：下拉关闭时作为一个整体跟手平移。
    private var viewer: some View {
        ZStack(alignment: .top) {
            pagingScrollView
            topBar
        }
        .safeAreaInset(edge: .bottom) { bottomChrome }
        .offset(y: pullOffset)
    }

    // MARK: - 分页（需求 1）

    private var pagingScrollView: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(displayCaptures) { capture in
                    mediaPage(for: capture)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $pageID)
        // 放大态禁用分页：单指留给平移（规格③），1× 恢复后交给外层翻页（规格④）
        .scrollDisabled(currentZoomed)
        // 下拉关闭（规格⑤）必须挂在分页容器上，不能挂在页面内容上：
        // 页面里的 DragGesture 会抢在分页滚动之前接管每一次单指拖动，横向滑动就永远翻不了页。
        // 挂在容器上与滚动并行识别，只响应「竖直向下」，横向照常交给分页。
        // 先于底部面板（`viewer` 里的 safeAreaInset）挂载，拖信息面板不会带动整页。
        .simultaneousGesture(
            pullDownDismissGesture(isActive: !currentZoomed, onChange: pullChanged, onEnd: pullEnded)
        )
        .scrollIndicators(.hidden)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private func mediaPage(for capture: Capture) -> some View {
        if env.isVideo(capture), let photo = capture.photos.first {
            VideoPageView(
                loader: env.images,
                photo: photo,
                burnPending: env.pendingVideoBurnIds.contains(photo.id)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let photo = capture.photos.first {
            ZoomableImageView(
                loader: env.images,
                photo: photo,
                watermarked: !showOriginal,
                mediaVersion: mediaVersion,
                onZoomChanged: { zoomed in
                    if zoomed {
                        zoomedIDs.insert(capture.id)
                    } else {
                        zoomedIDs.remove(capture.id)
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // 记录没有媒体文件（导入中断等异常）：保底占位。下拉关闭由分页容器统一处理。
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 34))
                    .foregroundStyle(CSToken.text2)
                Text("该记录没有可显示的影像")
                    .font(.system(size: 13))
                    .foregroundStyle(CSToken.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 下拉关闭（规格⑤）

    private func pullChanged(_ value: CGFloat) {
        if value == 0 {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { pullOffset = 0 }
        } else {
            pullOffset = value
        }
    }

    private func pullEnded(_ value: CGFloat, isFast: Bool) {
        if value > 140 || isFast {
            dismiss()
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { pullOffset = 0 }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                    Text("图库")
                        .font(.system(size: 15))
                }
                .foregroundStyle(CSToken.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)
            .accessibilityIdentifier("detail.close")

            Spacer()

            Text("\(currentIndex + 1) / \(displayCaptures.count)")
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityIdentifier("detail.counter")
        }
        .padding(.horizontal, 14)
    }

    // MARK: - 底部：信息面板 + 工具栏（需求 5 / 6）

    private var bottomChrome: some View {
        VStack(spacing: 0) {
            infoPanel
            toolbar
        }
    }

    private var infoPanel: some View {
        VStack(spacing: 0) {
            handle
            if let capture = currentCapture {
                infoRows(capture)
                if auditVisibleHeight > 1 {
                    auditSection(capture)
                        .frame(height: auditVisibleHeight)
                }
            }
        }
        .background(panelBackground)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: panelExpanded)
    }

    private var panelBackground: some View {
        UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5)
            }
    }

    /// 38×5 把手 + 右上「信息」按钮；整条区域可拖动调整面板高度。
    private var handle: some View {
        ZStack {
            Capsule()
                .fill(Color(hex: 0x787880).opacity(0.55))
                .frame(width: 38, height: 5)
            HStack {
                Spacer()
                Button {
                    showFullInfo = true
                } label: {
                    Text("信息")
                        .font(.system(size: 13))
                        .foregroundStyle(CSToken.accent)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 30)
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("detail.info")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .accessibilityIdentifier("detail.infoPanel")
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in panelDrag = -value.translation.height }
                .onEnded { value in
                    let delta = -value.translation.height
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        if delta > 36 {
                            panelExpanded = true
                        } else if delta < -36 {
                            panelExpanded = false
                        }
                        panelDrag = 0
                    }
                }
        )
    }

    private func infoRows(_ capture: Capture) -> some View {
        VStack(spacing: 0) {
            infoRow("栏目") {
                Text(CategoryDisplay.name(for: capture.categoryId))
                    .font(.system(size: CSToken.infoRowSize, weight: .bold))
                    .foregroundStyle(CSToken.orange)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            rowDivider
            // 检查项允许为空（现场先拍后补）：原样显示，不做任何 guard
            infoRow("检查项") { rowValue(capture.itemName) }
            rowDivider
            infoRow("位置") { rowValue(locationText(capture)) }
            rowDivider
            infoRow("工程 · 地点") { rowValue("\(projectLabel(capture)) · \(siteLabel(capture))") }
            rowDivider
            infoRow("时间") { rowValue(CSFormat.timestamp(capture.capturedAt)) }
            rowDivider
            infoRow("拍摄人 · 天气") {
                rowValue("\(inspectorName.isEmpty ? "未署名" : inspectorName) · \(capture.weatherText ?? "未记录")")
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private func infoRow(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: CSToken.infoRowSize))
                .foregroundStyle(CSToken.text2)
            Spacer(minLength: 12)
            value()
        }
        .padding(.vertical, 8)
    }

    private func rowValue(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CSToken.infoRowSize, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var rowDivider: some View {
        Rectangle().fill(CSToken.separator).frame(height: 0.5)
    }

    private func locationText(_ capture: Capture) -> String {
        if let address = capture.addressCache, !address.isEmpty { return address }
        // 与水印层同一口径：0,0 = 定位不可用，绝不编造坐标
        if capture.lat == 0, capture.lng == 0 { return "定位不可用" }
        var text = String(format: "%.6f, %.6f", capture.lat, capture.lng)
        if let accuracy = capture.locationAccuracy {
            text += String(format: " ±%.0fm", accuracy)
        }
        return text
    }

    private func projectLabel(_ capture: Capture) -> String {
        let name = env.projectName(for: capture)
        return name.isEmpty ? "未命名工程" : name
    }

    private func siteLabel(_ capture: Capture) -> String {
        let name = env.siteName(for: capture)
        return name.isEmpty ? "未选择地点" : name
    }

    /// 审计记录（面板上拉展开时的追加区），按时间倒序。
    private func auditSection(_ capture: Capture) -> some View {
        let logs = capture.auditLogs.sorted { $0.at > $1.at }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("审计记录")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CSToken.text2)
                if logs.isEmpty {
                    Text("暂无审计记录")
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                }
                ForEach(logs) { log in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(auditActionName(log.action))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(CSFormat.minute(log.at))
                                .font(.system(size: 11)).monospacedDigit()
                                .foregroundStyle(CSToken.text2)
                        }
                        if let field = log.field, !field.isEmpty {
                            Text("\(field)：\(log.fromValue ?? "空") → \(log.toValue ?? "空")")
                                .font(.system(size: 11))
                                .foregroundStyle(CSToken.text2)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 6)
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

    // MARK: - 工具栏（需求 6）

    private var toolbar: some View {
        HStack(spacing: 0) {
            shareButton
            toolbarButton("square.and.arrow.down", id: "detail.save", label: "存相册") {
                saveToPhotos()
            }
            toolbarButton("square.and.pencil", id: "detail.edit", label: "编辑") {
                showEditSheet = true
            }
            toolbarButton(
                "arrow.triangle.2.circlepath",
                id: "detail.toggleOriginal",
                label: showOriginal ? "查看水印图" : "查看原图"
            ) {
                showOriginal.toggle()
            }
            .opacity(currentIsVideo ? 0.35 : 1)
            .disabled(currentIsVideo) // 视频没有水印变体，切换无意义
            toolbarButton("trash", id: "detail.delete", label: "删除", color: CSToken.danger) {
                showDeleteConfirm = true
            }
            if let capture = currentCapture, !capture.isArchived {
                // 待归档记录：就地归档
                toolbarButton("archivebox", id: "detail.archive", label: "归档", color: CSToken.amber) {
                    env.archive([capture])
                    showToast("已归档")
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private func toolbarButton(
        _ systemImage: String,
        id: String,
        label: String,
        color: Color = Color(hex: 0xDFE5EA),
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 22))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(id)
        .accessibilityLabel(label)
    }

    /// 分享：水印图 JPEG / 解密后的临时 .mov 写临时文件后交给 ShareLink。
    @ViewBuilder
    private var shareButton: some View {
        if let url = shareFileURL, let capture = currentCapture {
            ShareLink(item: url, preview: SharePreview("安全影像 · \(CSFormat.minute(capture.capturedAt))")) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(hex: 0xDFE5EA))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressScale)
            .accessibilityIdentifier("detail.share")
            .accessibilityLabel("分享")
        } else {
            // 临时文件还在解密 / 落盘：先占住等宽位，避免图标跳动
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 22))
                .foregroundStyle(Color(hex: 0xDFE5EA).opacity(0.35))
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("detail.share")
        }
    }

    /// 当前页的分享临时文件：换页 / 重烧即重建，离开详情即清理。
    private func prepareShareFile() async {
        if let old = shareFileURL {
            try? FileManager.default.removeItem(at: old)
            shareFileURL = nil
        }
        guard let capture = currentCapture, let photo = capture.photos.first else { return }
        let video = env.isVideo(capture)
        // 图片分享水印成品：流出 App 的画面必须与台账一致
        let data: Data? = video
            ? await env.images.videoData(for: photo)
            : await env.images.jpegData(for: photo, watermarked: true)
        guard !Task.isCancelled, let data, !data.isEmpty else { return }
        let stamp = CSFormat.timestamp(capture.capturedAt)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cscamera-share-\(capture.id.prefix(8))-\(stamp).\(video ? "mov" : "jpg")")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        guard !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        shareFileURL = url
    }

    // MARK: - 存相册（需求 6）

    private func saveToPhotos() {
        guard let capture = currentCapture else { return }
        Task {
            // 只申请「仅添加」权限；被拒如实弹提示
            guard await PhotoLibrarySaver.shared.requestAuthorization() else {
                alertMessage = "未获得相册写入权限，无法保存"
                return
            }
            do {
                if env.isVideo(capture) {
                    // 视频：先解密成临时 .mov，系统相册只认文件 URL
                    guard let photo = capture.photos.first,
                          let data = await env.images.videoData(for: photo) else {
                        alertMessage = "视频解密失败，无法保存"
                        return
                    }
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("cscamera-save-\(capture.id).mov")
                    try data.write(to: url, options: .atomic)
                    defer { try? FileManager.default.removeItem(at: url) }
                    try await PhotoLibrarySaver.shared.saveVideo(at: url)
                } else if let photo = capture.photos.first,
                          let data = await env.images.jpegData(for: photo, watermarked: true),
                          let image = UIImage(data: data) {
                    // 存相册用带水印的成品，保证流出的画面与台账一致
                    try await PhotoLibrarySaver.shared.save([image])
                } else {
                    alertMessage = "没有可保存的影像"
                    return
                }
                showToast("已保存到相册")
            } catch {
                alertMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 删除（需求 6）

    private func deleteCurrent() {
        guard let capture = currentCapture else { return }
        let removedIndex = currentIndex
        env.trash([capture])
        displayCaptures.removeAll { $0.id == capture.id }
        // 删掉的是最后一条（或已删空）时收起详情页
        if displayCaptures.isEmpty || removedIndex >= displayCaptures.count {
            dismiss()
            return
        }
        // 其余情况停在同一序号，下一条自动补位（scrollPosition 以 id 驱动）
        pageID = displayCaptures[removedIndex].id
    }

    // MARK: - 杂项

    private func showToast(_ message: String) {
        withAnimation(.easeIn(duration: 0.2)) { toast = message }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(Color(hex: 0x2C2C2E).opacity(0.96)))
                .padding(.bottom, 118)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40))
                .foregroundStyle(CSToken.text2)
            Text("没有可显示的记录")
                .font(.system(size: 15))
                .foregroundStyle(CSToken.text2)
            Button {
                dismiss()
            } label: {
                Text("返回图库")
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.accent)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 12)
            }
            .buttonStyle(.pressScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
