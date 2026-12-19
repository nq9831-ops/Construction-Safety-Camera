import SwiftUI
import SwiftData
import CSCore

// MARK: - 待确认的拍摄产物

/// 快门时刻冻结的照片 + 草稿。`fullScreenCover(item:)` 需要 Identifiable。
struct PendingPhoto: Identifiable {
    let id = UUID()
    let data: Data
    let draft: CaptureDraft
}

/// 快门时刻冻结的视频文件 + 草稿。文件在临时目录，确认页负责保存或删除。
struct PendingVideo: Identifiable {
    let id = UUID()
    let url: URL
    let duration: TimeInterval
    let draft: CaptureDraft
}

// MARK: - 拍照确认页

/// 拍后确认：大图 = 成图渲染（与最终落盘同一函数），改栏目 / 检查项后重渲。
///
/// 「确认时看到 = 落盘那一版」靠的是这里不复用预览层，而是把用户改完的草稿
/// 重新走一遍 `fields → scaledForImageWidth → WatermarkRenderer.render`。
/// 渲染是纯函数：同样的输入必得同样的像素，确认页才算数。
struct PhotoConfirmView: View {
    let pending: PendingPhoto
    var onFinish: () -> Void

    @EnvironmentObject private var env: AppEnvironment
    /// 栏目菜单数据源：库内实体按 sortOrder（enum 仅库空时兜底）。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]

    @State private var categoryId: String
    @State private var itemName: String
    @State private var isArchived: Bool
    /// 隐患流转（批次 B）：选 hazard/rectify_before 栏目时收集的两项输入。
    @State private var subcontractorId: String?
    @State private var deadline: Date
    @State private var renderedImage: UIImage?
    @State private var renderTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var saveError: String?

    init(pending: PendingPhoto, onFinish: @escaping () -> Void) {
        self.pending = pending
        self.onFinish = onFinish
        _categoryId = State(initialValue: pending.draft.categoryId)
        _itemName = State(initialValue: pending.draft.itemName)
        _isArchived = State(initialValue: pending.draft.isArchived)
        _deadline = State(initialValue: HazardFlow.defaultDeadline(
            from: pending.draft.capturedAt, calendar: .current
        ))
    }

    /// 当前栏目是否进隐患流转（语义钉死在 hazard / rectify_before）。
    private var isHazardFlow: Bool {
        HazardFlowUI.isFlowCategory(categoryId)
    }

    var body: some View {
        VStack(spacing: 0) {
            imagePreview
            editorSection
        }
        .background(CSToken.bg.ignoresSafeArea())
        // 确认页是相机流程的黑场延续：钉住深色，浅色 App 主题下不变。
        .preferredColorScheme(.dark)
        .onAppear {
            activateHazardFlowIfNeeded()
            renderPreview(immediate: true)
        }
        .onChange(of: categoryId) { activateHazardFlowIfNeeded() }
        .onChange(of: categoryId) { renderPreview() }
        .onChange(of: itemName) { renderPreview() }
        .onChange(of: isArchived) { renderPreview() }
        .alert("归档失败", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: 大图预览（成图渲染结果）

    private var imagePreview: some View {
        ZStack {
            if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 12MP 渲染需要几百毫秒，先给占位不让用户对着黑屏发呆
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 编辑区

    private var editorSection: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                categoryMenu
                Spacer(minLength: 8)
                Toggle(isOn: $isArchived) {
                    Text("归档")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .toggleStyle(.switch)
                .tint(CSToken.orange)
                .accessibilityIdentifier("confirm.archiveToggle")
            }
            TextField("检查项（现场填写或拍后补录）", text: $itemName)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .submitLabel(.done)
            if isHazardFlow {
                HazardFlowSection(
                    draft: pending.draft,
                    subcontractorId: $subcontractorId,
                    deadline: $deadline
                )
            }
            HStack(spacing: 12) {
                Button(role: .cancel) {
                    // 重拍 = 丢弃本次照片字节（还没入库，直接返回取景即可）
                    onFinish()
                } label: {
                    Label("重拍", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("confirm.retake")

                Button {
                    save()
                } label: {
                    Label(isArchived ? "确认归档" : "保存待归档", systemImage: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(CSToken.categorySelectedGradient, in: Capsule())
                }
                .buttonStyle(.pressScale)
                .disabled(isSaving)
                .accessibilityIdentifier("confirm.save")
            }
        }
        .padding(16)
        .padding(.bottom, 8)
    }

    private var categoryMenu: some View {
        Menu {
            ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                Button {
                    categoryId = entry.id
                } label: {
                    if entry.id == categoryId {
                        Label(entry.name, systemImage: "checkmark")
                    } else {
                        Text(entry.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: CategoryDisplay.symbol(for: categoryId))
                    .font(.system(size: 12))
                Text(CategoryDisplay.name(for: categoryId, in: categoryRows))
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 38)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    // MARK: 渲染与保存

    /// 用「确认页当前值」重建成图。改栏目 / 检查项后自动触发。
    private func renderPreview(immediate: Bool = false) {
        renderTask?.cancel()
        renderTask = Task {
            if !immediate {
                // 防抖：检查项逐字输入时不能逐帧重渲 12MP 大图
                try? await Task.sleep(for: .milliseconds(450))
            }
            guard !Task.isCancelled else { return }

            let layout = CaptureIngest.layout(for: env.profile(), statusTitle: editedDraft.statusTitle)
            let fields = env.ingest.fields(for: editedDraft, fieldOrder: layout.fieldOrder)
            let data = pending.data
            let cgImage: CGImage? = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let base = ImageDecoder.decode(data) else { return nil }
                let scaled = layout.scaledForImageWidth(CGFloat(base.width))
                return WatermarkRenderer.render(
                    image: base,
                    fields: fields,
                    layout: scaled,
                    qrPayload: "preview",
                    mapTile: nil
                )
            }.value
            guard !Task.isCancelled else { return }
            renderedImage = cgImage.map { UIImage(cgImage: $0) }
        }
    }

    /// 快门冻结的草稿 + 确认页的修改。渲染与入库必须用同一份，否则「所见非所存」。
    private var editedDraft: CaptureDraft {
        var draft = pending.draft
        draft.categoryId = categoryId
        draft.itemName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.isArchived = isArchived
        // 隐患责任分包商随流水线写进 Capture（HazardFlow.issue 会再写一遍，两处一致）。
        draft.subcontractorID = isHazardFlow ? subcontractorId : nil
        return draft
    }

    /// 进入隐患流转时初始化默认值：分包商取该工程的默认（没有就未指派），
    /// 时限重置为拍摄时刻起 3 天。
    private func activateHazardFlowIfNeeded() {
        guard isHazardFlow else { return }
        deadline = HazardFlow.defaultDeadline(from: pending.draft.capturedAt, calendar: .current)
        if let defaultId = env.defaultSubcontractorId(for: pending.draft.projectId),
           env.subcontractor(id: defaultId) != nil {
            subcontractorId = defaultId
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let draft = editedDraft
        let layout = CaptureIngest.layout(for: env.profile(), statusTitle: draft.statusTitle)
        let flowActive = isHazardFlow
        let flowSubcontractorId = subcontractorId
        let flowDeadline = deadline
        let flowContent = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                // 重活在后台执行器上跑：保存期间「保存中」的转圈不卡，界面照常响应。
                let result = try await env.ingest.ingestPhotoInBackground(pending.data, draft: draft, layout: layout, in: env.context)
                // 隐患流转：单据建在 Capture 之后（同库同事务批），编号自动生成。
                if flowActive, let capture = env.capture(id: result.captureId) {
                    env.issueHazard(
                        for: capture,
                        subcontractor: env.subcontractor(id: flowSubcontractorId),
                        content: flowContent,
                        deadline: flowDeadline
                    )
                }
                env.save()
                onFinish()
            } catch {
                saveError = error.localizedDescription
            }
            isSaving = false
        }
    }
}

// MARK: - 视频确认页

/// 录完的视频确认：首帧缩略图 + 时长，栏目 / 检查项可改。
/// 临时视频文件由本页负责删除（保存入库后删、重拍也删），不留明文残留。
struct VideoConfirmView: View {
    let pending: PendingVideo
    var onFinish: () -> Void

    @EnvironmentObject private var env: AppEnvironment
    /// 栏目菜单数据源：库内实体按 sortOrder（enum 仅库空时兜底）。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]

    @State private var categoryId: String
    @State private var itemName: String
    /// 隐患流转（批次 B）：选 hazard/rectify_before 栏目时收集的两项输入。
    @State private var subcontractorId: String?
    @State private var deadline: Date
    @State private var thumbnail: UIImage?
    @State private var isSaving = false
    @State private var saveError: String?

    init(pending: PendingVideo, onFinish: @escaping () -> Void) {
        self.pending = pending
        self.onFinish = onFinish
        _categoryId = State(initialValue: pending.draft.categoryId)
        _itemName = State(initialValue: pending.draft.itemName)
        _deadline = State(initialValue: HazardFlow.defaultDeadline(
            from: pending.draft.capturedAt, calendar: .current
        ))
    }

    /// 当前栏目是否进隐患流转（语义钉死在 hazard / rectify_before）。
    private var isHazardFlow: Bool {
        HazardFlowUI.isFlowCategory(categoryId)
    }

    var body: some View {
        VStack(spacing: 0) {
            videoPreview
            editorSection
        }
        .background(CSToken.bg.ignoresSafeArea())
        // 确认页是相机流程的黑场延续：钉住深色，浅色 App 主题下不变。
        .preferredColorScheme(.dark)
        .task {
            // 首帧缩略图： generators 是异步的，进页面再取
            let data = await CaptureIngest.videoThumbnailJPEG(at: pending.url)
            thumbnail = data.flatMap { UIImage(data: $0) }
        }
        .onAppear { activateHazardFlowIfNeeded() }
        .onChange(of: categoryId) { activateHazardFlowIfNeeded() }
        .alert("归档失败", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private var videoPreview: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomTrailing) {
                        Text(CSFormat.duration(pending.duration))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(10)
                    }
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var editorSection: some View {
        VStack(spacing: 14) {
            HStack {
                categoryMenu
                Spacer(minLength: 8)
            }
            TextField("检查项（现场填写或拍后补录）", text: $itemName)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .submitLabel(.done)
            if isHazardFlow {
                HazardFlowSection(
                    draft: pending.draft,
                    subcontractorId: $subcontractorId,
                    deadline: $deadline
                )
            }
            HStack(spacing: 12) {
                Button(role: .cancel) {
                    // 重拍：丢弃录像——临时文件必须删掉，明文视频不能滞留
                    deleteTempFile()
                    onFinish()
                } label: {
                    Label("重拍", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.pressScale)
                .accessibilityIdentifier("confirm.retake")

                Button {
                    save()
                } label: {
                    Label("确认归档", systemImage: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(CSToken.categorySelectedGradient, in: Capsule())
                }
                .buttonStyle(.pressScale)
                .disabled(isSaving)
                .accessibilityIdentifier("confirm.save")
            }
        }
        .padding(16)
        .padding(.bottom, 8)
    }

    private var categoryMenu: some View {
        Menu {
            ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                Button {
                    categoryId = entry.id
                } label: {
                    if entry.id == categoryId {
                        Label(entry.name, systemImage: "checkmark")
                    } else {
                        Text(entry.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: CategoryDisplay.symbol(for: categoryId))
                    .font(.system(size: 12))
                Text(CategoryDisplay.name(for: categoryId, in: categoryRows))
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 38)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private var editedDraft: CaptureDraft {
        var draft = pending.draft
        draft.categoryId = categoryId
        draft.itemName = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.subcontractorID = isHazardFlow ? subcontractorId : nil
        return draft
    }

    /// 进入隐患流转时初始化默认值（与照片确认页同口径）。
    private func activateHazardFlowIfNeeded() {
        guard isHazardFlow else { return }
        deadline = HazardFlow.defaultDeadline(from: pending.draft.capturedAt, calendar: .current)
        if let defaultId = env.defaultSubcontractorId(for: pending.draft.projectId),
           env.subcontractor(id: defaultId) != nil {
            subcontractorId = defaultId
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let draft = editedDraft
        let flowActive = isHazardFlow
        let flowSubcontractorId = subcontractorId
        let flowDeadline = deadline
        let flowContent = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let result = try await env.ingest.ingestVideo(
                    at: pending.url,
                    duration: pending.duration,
                    draft: draft,
                    in: env.context
                )
                // 隐患流转：视频同样可作整改前证据建单。
                if flowActive, let capture = env.capture(id: result.captureId) {
                    env.issueHazard(
                        for: capture,
                        subcontractor: env.subcontractor(id: flowSubcontractorId),
                        content: flowContent,
                        deadline: flowDeadline
                    )
                }
                env.save()
                // 入库完成（字节已加密落盘）再删明文临时文件
                deleteTempFile()
                // 水印不实时压帧（采集线程卡一帧就是废片）：后台烧录，烧完自动换封面。
                env.startVideoWatermarkBurn(captureId: result.captureId)
                onFinish()
            } catch {
                saveError = error.localizedDescription
            }
            isSaving = false
        }
    }

    private func deleteTempFile() {
        try? FileManager.default.removeItem(at: pending.url)
    }
}
