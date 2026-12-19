import CSCore
import SwiftUI

/// 导出方式。
enum ExportMode: String, CaseIterable, Identifiable, Sendable {
    case share
    case saveToPhotos
    case zip
    case pdf

    var id: String { rawValue }
}

// MARK: - 导出弹层

/// 导出弹层：分享 / 存相册 / ZIP 项目包 / PDF 报告。
///
/// 四种模式共用同一套「生成 → 就绪 → 分享」流程框架：中间产物全部写入
/// `temporaryDirectory/Export-<UUID>/`。无论正常完成还是中途取消，弹层关闭时
/// 一律清空该目录——导出的临时文件滞留沙盒既占空间，也绕开了「取证文件加密落盘」
/// 的约束，所以清理做在 onDisappear 与取消两个出口上。
struct ExportSheet: View {
    let captures: [Capture]
    var initialMode: ExportMode? = nil

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    // MARK: 状态

    /// 导出各阶段的界面形态。
    private enum Phase { case idle, working, ready }

    @State private var phase: Phase = .idle
    @State private var progress: Double = 0
    @State private var progressText = ""
    /// 就绪的产物文件（存相册模式为空，改用文字小结）。
    @State private var readyURLs: [URL] = []
    @State private var readySummary: String?
    /// 本次导出的临时目录；关闭弹层时整体删除。
    @State private var exportDir: URL?
    @State private var runTask: Task<Void, Never>?
    @State private var failureText: String?
    @State private var showPhotoAuthAlert = false

    private var isWorking: Bool { phase == .working }
    /// M = 全部 photos 数：一条记录可能不止一个媒体文件，逐张累计而不是逐记录 ×1。
    private var fileCount: Int { captures.reduce(0) { $0 + $1.photos.count } }

    // MARK: 界面

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .idle: modeList
                case .working: workingView
                case .ready: readyView
                }
            }
            .navigationTitle("导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") {
                        // 导出完成前取消：停任务、删临时目录，不留半成品在沙盒里。
                        runTask?.cancel()
                        cleanupTemp()
                        dismiss()
                    }
                }
            }
            // 生成中禁止下滑关闭：中途摘走弹层会让人误以为产物还在临时目录里。
            .interactiveDismissDisabled(isWorking)
        }
        .task { if let mode = initialMode { start(mode) } }
        .onDisappear { runTask?.cancel(); cleanupTemp() }
        .alert("导出失败", isPresented: Binding(
            get: { failureText != nil },
            set: { if !$0 { failureText = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failureText ?? "")
        }
        .alert("无法写入相册", isPresented: $showPhotoAuthAlert) {
            Button("打开设置") { openSystemSettings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("相册写入权限被拒绝。请在系统设置中允许本 App 添加照片后重试。")
        }
    }

    // MARK: 模式选择

    private var modeList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("共 \(captures.count) 条记录 · \(fileCount) 个文件")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                    Text("照片导出为水印成图，视频导出为解密后的原始录像")
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                }
                .padding(.top, 4)

                ForEach(ExportMode.allCases) { mode in
                    modeRow(mode)
                }
            }
            .padding(16)
        }
    }

    private func modeRow(_ mode: ExportMode) -> some View {
        Button {
            start(mode)
        } label: {
            HStack(spacing: 12) {
                SettingsIconBlock(color: mode.tint, systemImage: mode.icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                    Text(mode.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.text2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .materialCard()
        }
        .buttonStyle(.pressScale)
    }

    // MARK: 生成中

    private var workingView: some View {
        VStack(spacing: 18) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
            Text(progressText)
                .font(.system(size: 14))
                .foregroundStyle(CSToken.text2)
                .multilineTextAlignment(.center)
            Text("导出完成前无法关闭；取消会清理已生成的临时文件")
                .font(.system(size: 12))
                .foregroundStyle(CSToken.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: 产物就绪

    @ViewBuilder private var readyView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(CSToken.success)
            if let summary = readySummary {
                Text(summary)
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.text)
                    .multilineTextAlignment(.center)
            }
            if !readyURLs.isEmpty {
                Text("已生成 \(readyURLs.count) 个文件")
                    .font(.system(size: 15))
                    .foregroundStyle(CSToken.text)
                // 文件全部就绪才出现 ShareLink：分享出去的必须是完整产物。
                ShareLink(items: readyURLs) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(
                            CSToken.accent,
                            in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                        )
                }
                .buttonStyle(.pressScale)
            }
            Button {
                cleanupTemp()
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CSToken.text)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .materialCard()
            }
            .buttonStyle(.pressScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: 启动与收尾

    @MainActor private func start(_ mode: ExportMode) {
        guard phase != .working else { return }
        guard !captures.isEmpty else {
            failureText = "没有可导出的记录。"
            return
        }
        cleanupTemp()
        readyURLs = []
        readySummary = nil
        progress = 0
        progressText = "正在准备…"
        phase = .working
        // start 由按钮 / onAppear 在主线程调用，Task 继承主 actor，状态修改安全。
        runTask = Task { await run(mode) }
    }

    @MainActor private func run(_ mode: ExportMode) async {
        switch mode {
        case .share: await runShare()
        case .saveToPhotos: await runSaveToPhotos()
        case .zip: await runZip()
        case .pdf: await runPDF()
        }
    }

    /// 统一收尾：产物为空转失败提示，有产物进「就绪」页。
    @MainActor private func finish(urls: [URL], failed: Int, summary: String? = nil) {
        guard !Task.isCancelled else { return }
        progress = 1
        if let summary {
            readySummary = summary
            readyURLs = []
            phase = .ready
        } else if urls.isEmpty {
            failureText = failed > 0
                ? "有 \(failed) 个文件读取失败，没有可导出的内容。"
                : "没有可导出的内容。"
            phase = .idle
        } else {
            readyURLs = urls
            readySummary = failed > 0 ? "有 \(failed) 个文件读取失败，其余已就绪。" : nil
            phase = .ready
        }
    }

    @MainActor private func cleanupTemp() {
        if let dir = exportDir {
            try? FileManager.default.removeItem(at: dir)
            exportDir = nil
        }
    }

    @MainActor private func beginExportDir() -> URL {
        cleanupTemp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        exportDir = dir
        return dir
    }

    @MainActor private func openSystemSettings() {
        // 权限被拒不引导重试是徒劳的，直接把用户送到开关处。
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: 模式一：分享

    @MainActor private func runShare() async {
        let dir = beginExportDir()
        var usedNames = Set<String>()
        var urls: [URL] = []
        var failed = 0
        let total = max(1, fileCount)
        var done = 0

        for capture in captures {
            if Task.isCancelled { return }
            let stamp = Self.fileStamp(for: capture.capturedAt)
            let item = Self.sanitizedName(capture.itemName)
            // 一条记录可能有多张照片（全景+特写 / 整改前后），逐张导出。
            for photo in capture.photos {
                if Task.isCancelled { return }
                progressText = "正在准备文件 \(done + 1) / \(total)"
                progress = Double(done) / Double(total)

                let isVideo = photo.role == .video
                let data = isVideo
                    ? await env.images.videoData(for: photo)
                    : await env.images.jpegData(for: photo, watermarked: true)
                if let data {
                    let name = Self.makeFileName(
                        stamp: stamp, item: item,
                        ext: isVideo ? "mov" : "jpg",
                        used: &usedNames
                    )
                    let url = dir.appendingPathComponent(name)
                    do {
                        try await Self.writeData(data, to: url)
                        urls.append(url)
                    } catch {
                        failed += 1
                    }
                } else {
                    failed += 1
                }
                done += 1
                await Task.yield()
            }
        }
        finish(urls: urls, failed: failed)
    }

    // MARK: 模式二：存相册

    @MainActor private func runSaveToPhotos() async {
        // 先过权限：拒绝时提示并引导去设置，不进入保存循环。
        guard await PhotoLibrarySaver.shared.requestAuthorization() else {
            guard !Task.isCancelled else { return }
            phase = .idle
            showPhotoAuthAlert = true
            return
        }

        let total = max(1, fileCount)
        var saved = 0
        var failed = 0
        var done = 0
        // 视频必须落成实体文件才能写入相册；复用导出临时目录，关闭时一并清理。
        let dir = beginExportDir()

        for capture in captures {
            if Task.isCancelled { return }
            for photo in capture.photos {
                if Task.isCancelled { return }
                progressText = "已保存 \(saved) / \(total)"
                progress = Double(done) / Double(total)
                do {
                    if photo.role == .video {
                        guard let data = await env.images.videoData(for: photo) else {
                            throw PhotoLibrarySaver.SaveError.failed
                        }
                        let url = dir.appendingPathComponent("save-\(photo.id).mov")
                        try await Self.writeData(data, to: url)
                        try await PhotoLibrarySaver.shared.saveVideo(at: url)
                        try? FileManager.default.removeItem(at: url)
                    } else {
                        guard let image = await env.images.fullImage(for: photo, watermarked: true) else {
                            throw PhotoLibrarySaver.SaveError.failed
                        }
                        // 逐张保存而不是一把梭：进度条才能反映真实写入进度。
                        try await PhotoLibrarySaver.shared.save([image])
                    }
                    saved += 1
                } catch {
                    failed += 1
                }
                done += 1
                progress = Double(done) / Double(total)
                await Task.yield()
            }
        }
        let summary = failed == 0
            ? "已保存 \(saved) 张到相册"
            : "成功 \(saved) 张，失败 \(failed) 张"
        finish(urls: [], failed: failed, summary: summary)
    }

    // MARK: 模式三：ZIP 项目包

    @MainActor private func runZip() async {
        var entries: [ZipEntry] = []
        var usedNames = Set<String>()
        var manifestRecords: [[String: Any]] = []
        var failed = 0
        let total = max(1, fileCount)
        var done = 0

        for capture in captures {
            if Task.isCancelled { return }
            let stamp = Self.fileStamp(for: capture.capturedAt)
            let item = Self.sanitizedName(capture.itemName)
            var recordFiles: [String] = []
            for photo in capture.photos {
                if Task.isCancelled { return }
                progressText = "正在读取 \(done + 1) / \(total)"
                progress = Double(done) / Double(total)

                let isVideo = photo.role == .video
                if let data = isVideo
                    ? await env.images.videoData(for: photo)
                    : await env.images.jpegData(for: photo, watermarked: true) {
                    let name = Self.makeFileName(
                        stamp: stamp, item: item,
                        ext: isVideo ? "mov" : "jpg",
                        used: &usedNames
                    )
                    entries.append(ZipEntry(name: name, data: data))
                    recordFiles.append(name)
                } else {
                    failed += 1
                }
                done += 1
                await Task.yield()
            }
            // manifest 只记录落库事实（id / 时间 / 栏目 / 检查项 / 归属 / 哈希），
            // 不掺任何界面状态，电脑端据此核对影像与哈希。
            manifestRecords.append([
                "id": capture.id,
                "capturedAt": CSFormat.timestamp(capture.capturedAt),
                "category": CategoryDisplay.name(for: capture.categoryId),
                "itemName": capture.itemName,
                "site": "\(env.projectName(for: capture))/\(env.siteName(for: capture))",
                "originalHash": capture.photos.first?.originalHash ?? "",
                "files": recordFiles,
            ])
        }

        // 证据链：同步链头并随导出包附带校验说明页（自包含 HTML，不装 App 可验）。
        let chainService = EvidenceChainService(store: env.store)
        let chainState = (try? chainService.sync(in: env.context))
            ?? (try? chainService.loadState(validateChecksum: false))

        var manifest: [String: Any] = [
            "exportedAt": CSFormat.timestamp(TimeSync.now()),
            "count": captures.count,
            "records": manifestRecords,
        ]
        if let chainState {
            manifest["evidenceChain"] = [
                "algorithm": chainState.algorithm,
                "anchor": chainState.anchor,
                "head": chainState.head,
                "count": chainState.totalCount,
                "legacyCount": chainState.legacyCount,
            ] as [String: Any]
        }
        let manifestData: Data
        do {
            manifestData = try JSONSerialization.data(
                withJSONObject: manifest,
                options: [.prettyPrinted, .sortedKeys]
            )
        } catch {
            failureText = "manifest.json 生成失败：\(error.localizedDescription)"
            phase = .idle
            return
        }
        entries.append(ZipEntry(name: "manifest.json", data: manifestData))

        if let chainState {
            let rows = EvidenceVerificationPageBuilder.rows(
                state: chainState,
                captures: env.captures(includeTrashed: true)
            )
            let version = Self.appVersionText()
            let htmlData = EvidenceVerificationPageBuilder.buildHTMLData(
                state: chainState,
                rows: rows,
                options: .init(
                    maxRows: EvidenceVerificationPageBuilder.defaultMaxRows,
                    generatedAt: TimeSync.now(),
                    appVersion: version
                )
            )
            entries.append(ZipEntry(name: EvidenceVerificationPageBuilder.fileName, data: htmlData))
        }

        progressText = "正在打包 ZIP…"
        progress = 0.95
        let zipData = await Self.zipData(entries)
        guard !Task.isCancelled else { return }

        let dir = beginExportDir()
        let url = dir.appendingPathComponent("安全影像_\(Self.fileStamp(for: TimeSync.now())).zip")
        do {
            try await Self.writeData(zipData, to: url)
        } catch {
            failureText = "ZIP 写入失败：\(error.localizedDescription)"
            phase = .idle
            return
        }
        finish(urls: [url], failed: failed)
    }

    // MARK: 模式四：PDF 报告

    @MainActor private func runPDF() async {
        // 封面工程名：全部记录同属一个工程时用工程名，否则用通用标题。
        let projectNames = Set(captures.map { env.projectName(for: $0) }.filter { !$0.isEmpty })
        let coverProject = projectNames.count == 1 ? projectNames.first! : "安全影像巡检记录"

        let dates = captures.map(\.capturedAt)
        let dayStyle = Self.dayStyle
        let dateRange: String
        switch (dates.min(), dates.max()) {
        case let (first?, last?):
            dateRange = first == last
                ? dayStyle.format(first)
                : "\(dayStyle.format(first)) – \(dayStyle.format(last))"
        default:
            dateRange = dayStyle.format(TimeSync.now())
        }

        let photographer = env.profile().inspectorName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 证据链头与存量锚点进 PDF 封面（只读当前摘要；链状态异常时省略不阻断导出）。
        let chainSummary = EvidenceChainService(store: env.store).syncSummary(in: env.context)
        let cover = PDFReportBuilder.CoverInfo(
            projectName: coverProject,
            dateRange: dateRange,
            photographer: photographer.isEmpty ? "未署名" : photographer,
            photoCount: fileCount,
            chainHead: chainSummary?.head,
            chainAnchor: chainSummary?.anchor
        )

        var entries: [ReportEntry] = []
        let total = captures.count
        for (index, capture) in captures.enumerated() {
            if Task.isCancelled { return }
            progressText = "正在解码图片 \(index + 1) / \(total)"
            progress = Double(index) / Double(max(1, total))

            let category = CategoryDisplay.name(for: capture.categoryId)
            let item = capture.itemName
            let title = item.isEmpty ? category : "\(category) · \(item)"

            var image: CGImage?
            var mediaLabel: String?
            if env.isVideo(capture), let photo = capture.photos.first {
                // 视频不做像素级烧录，报告页只标媒体类型与时长，不放图。
                mediaLabel = "视频 · \(CSFormat.duration(photo.durationSeconds ?? 0))"
            } else if let photo = capture.photos.first {
                // 大图逐条解码：一次只解一张，条与条之间让出主线程刷新进度。
                image = await env.images.cgImage(for: photo, watermarked: true)
            }
            entries.append(ReportEntry(
                title: title,
                capturedAt: capture.capturedAt,
                note: capture.note,
                image: image,
                mediaLabel: mediaLabel
            ))
            await Task.yield()
        }

        progressText = "正在生成 PDF…"
        progress = 0.98
        let data = PDFReportBuilder().build(cover: cover, entries: entries)
        guard !Task.isCancelled else { return }
        guard !data.isEmpty else {
            failureText = "PDF 生成失败。"
            phase = .idle
            return
        }

        let dir = beginExportDir()
        let url = dir.appendingPathComponent("安全影像报告_\(Self.fileStamp(for: TimeSync.now())).pdf")
        do {
            try await Self.writeData(data, to: url)
        } catch {
            failureText = "PDF 写入失败：\(error.localizedDescription)"
            phase = .idle
            return
        }
        finish(urls: [url], failed: 0)
    }

    // MARK: 纯值辅助（不碰状态，放后台安全）

    /// ZipWriter 只认 (名称, 字节) 元组数组；包一层 Sendable 结构以便丢后台打包。
    private struct ZipEntry: Sendable {
        let name: String
        let data: Data
    }

    /// 纯值写盘：Data / URL 都是 Sendable；几十 MB 的视频写入丢后台，避免卡主线程。
    private nonisolated static func writeData(_ data: Data, to url: URL) async throws {
        try await Task.detached(priority: .utility) {
            try data.write(to: url, options: .atomic)
        }.value
    }

    /// CRC 全量扫一遍字节，大包可能上千毫秒——丢后台算，主线程只等结果。
    private nonisolated static func zipData(_ entries: [ZipEntry]) async -> Data {
        await Task.detached(priority: .userInitiated) {
            ZipWriter.zip(entries: entries.map { (name: $0.name, data: $0.data) })
        }.value
    }

    /// 「20261215_104346」——文件名不能带冒号，时间分隔符省略。
    private nonisolated static let fileStampStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// 封面拍摄区间用的 `yyyy-MM-dd`。
    private nonisolated static let dayStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    private nonisolated static func fileStamp(for date: Date) -> String {
        date.formatted(fileStampStyle)
    }

    /// 与备份 manifest 同款的版本文案：`0.1.0 (1)`。
    private nonisolated static func appVersionText() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    /// 检查项进文件名前清洗：文件系统禁用字符替换为空格，过长截断。
    private nonisolated static func sanitizedName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(40))
    }

    /// 文件名 = 时间戳[_检查项].扩展名；检查项为空时省略后缀；重名自动加序号。
    private nonisolated static func makeFileName(
        stamp: String, item: String, ext: String, used: inout Set<String>
    ) -> String {
        let base = item.isEmpty ? stamp : "\(stamp)_\(item)"
        var name = "\(base).\(ext)"
        var serial = 2
        while used.contains(name) {
            name = "\(base) (\(serial)).\(ext)"
            serial += 1
        }
        used.insert(name)
        return name
    }
}

// MARK: - 模式文案

private extension ExportMode {
    var title: String {
        switch self {
        case .share: "分享"
        case .saveToPhotos: "存相册"
        case .zip: "ZIP 项目包"
        case .pdf: "PDF 报告"
        }
    }

    var subtitle: String {
        switch self {
        case .share: "生成水印图与视频，调起系统分享"
        case .saveToPhotos: "逐张写入系统相册（仅添加权限）"
        case .zip: "影像 + manifest.json 打包给电脑端"
        case .pdf: "封面 + 逐条成页的巡检报告"
        }
    }

    var icon: String {
        switch self {
        case .share: "square.and.arrow.up"
        case .saveToPhotos: "square.and.arrow.down"
        case .zip: "doc.zipper"
        case .pdf: "doc.richtext"
        }
    }

    var tint: Color {
        switch self {
        case .share: CSToken.accent
        case .saveToPhotos: CSToken.success
        case .zip: CSToken.iconIndigo
        case .pdf: CSToken.orange
        }
    }
}
