import AVKit
import CSCore
import SwiftUI

// MARK: - 大图预览窗

/// 台账双击打开的独立窗口：解密原图 / 水印图，视频用系统播放器。
///
/// 解密按需进行（点开才读盘解密），字节只在内存里走一圈，不落明文。
struct PhotoPreviewWindow: View {
    @EnvironmentObject private var store: PackageLibraryStore
    let context: PhotoPreviewContext?

    @StateObject private var model = PhotoPreviewModel()

    var body: some View {
        Group {
            if let context {
                content(context)
            } else {
                placeholder("没有指定要预览的照片")
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private func content(_ context: PhotoPreviewContext) -> some View {
        switch model.phase {
        case .idle, .loading:
            ProgressView { Text("正在解密…") }
                .task { await model.load(context: context, store: store) }
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(MSToken.amber)
                Text(message)
                    .foregroundStyle(MSToken.text2)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await model.load(context: context, store: store) }
                }
                .buttonStyle(.bordered)
            }
            .padding(30)
        case .image(let image):
            imageView(context, image: image)
        case .video(let url):
            videoView(context, url: url)
        }
    }

    // MARK: 图片

    private func imageView(_ context: PhotoPreviewContext, image: NSImage) -> some View {
        VStack(spacing: 0) {
            ZoomableImageBox(image: image)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            infoBar(context)
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("版本", selection: Binding(
                    get: { model.variant },
                    set: { newVariant in
                        var updated = context
                        updated.variant = newVariant
                        Task { await model.switchVariant(to: newVariant, context: updated, store: store) }
                    }
                )) {
                    Text("原图").tag(PhotoPreviewContext.Variant.original)
                    Text("水印图").tag(PhotoPreviewContext.Variant.watermarked)
                }
                .pickerStyle(.segmented)

                Button {
                    export(image: image)
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    // MARK: 视频

    private func videoView(_ context: PhotoPreviewContext, url: URL) -> some View {
        VStack(spacing: 0) {
            AVPlayerBox(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            infoBar(context)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    exportVideo(url: url)
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
            }
        }
        .onDisappear {
            // 临时明文文件看完即删，不留明文痕迹。
            model.cleanupTempFile()
        }
    }

    // MARK: 信息条

    @ViewBuilder
    private func infoBar(_ context: PhotoPreviewContext) -> some View {
        if let info = model.info {
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title)
                    .font(.headline)
                    .foregroundStyle(MSToken.text)
                Text(info.subtitle)
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
                if let note = info.note, !note.isEmpty {
                    Text("备注：\(note)")
                        .font(.caption)
                        .foregroundStyle(MSToken.text2)
                        .lineLimit(2)
                }
                Text("文件哈希（SHA-256）：\(info.hash ?? "未记录")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(MSToken.text2)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 导出

    private func export(image: NSImage) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else {
            return
        }
        guard let url = MSPanel.saveFile(suggestedName: model.suggestedFileName(ext: "jpg")) else { return }
        try? jpeg.write(to: url, options: .atomic)
    }

    private func exportVideo(url: URL) {
        guard let target = MSPanel.saveFile(suggestedName: model.suggestedFileName(ext: "mov")) else { return }
        try? FileManager.default.copyItem(at: url, to: target)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(MSToken.text2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 加载模型

/// 预览窗的解密加载状态机。
@MainActor
final class PhotoPreviewModel: ObservableObject {

    enum Phase {
        case idle
        case loading
        case image(NSImage)
        /// 视频已解密到临时文件（窗口关闭时删除）。
        case video(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    private(set) var variant: PhotoPreviewContext.Variant = .original
    /// 记录信息（信息条）。
    private(set) var info: PreviewInfo?
    private var tempFileURL: URL?

    struct PreviewInfo {
        let title: String
        let subtitle: String
        let note: String?
        let hash: String?
    }

    func load(context: PhotoPreviewContext, store: PackageLibraryStore) async {
        phase = .loading
        variant = context.variant
        do {
            // 1. 从快照里定位照片与记录（只读内存，零 IO）。
            guard let payload = store.activePayload,
                  let photo = payload.photos.first(where: { $0.id == context.photoID }),
                  let capture = payload.captures.first(where: { $0.id == context.captureID }) else {
                phase = .failed("在当前库中找不到这条记录。请确认预览所属的备份包仍是当前激活包。")
                return
            }

            // 2. 主密钥必须可用（导入时已存钥匙串）。
            guard let masterKey = store.activeMasterKey else {
                phase = .failed("主密钥不可用：请在台账侧栏解锁该备份包后再预览。")
                return
            }

            // 3. 组信息条。
            let project = capture.projectId.flatMap { id in
                payload.projects.first { $0.id == id }?.name
            } ?? capture.projectNameSnapshot
            let site = capture.siteId.flatMap { id in
                payload.sites.first { $0.id == id }?.name
            } ?? capture.siteNameSnapshot
            info = PreviewInfo(
                title: "\(MSCategory.name(for: capture.categoryId)) · \(capture.itemName.isEmpty ? "未填写检查项" : capture.itemName)",
                subtitle: "\(MSFormat.time(capture.capturedAt)) · \(project) · \(site)",
                note: capture.note,
                hash: photo.originalHash
            )

            // 4. 解密媒体。
            if photo.isVideo {
                await loadVideo(photo: photo, store: store, packageID: context.packageID, masterKey: masterKey)
                return
            }
            let relPath = context.variant == .watermarked ? photo.watermarkedPath : photo.originalPath
            guard !relPath.isEmpty else {
                phase = .failed(context.variant == .watermarked ? "该记录没有水印图。" : "该记录的原图路径为空，无法解密。")
                return
            }
            let plain = try await Self.decrypt(
                relPath: relPath,
                folder: PackagePaths.packageDirectory(id: context.packageID),
                masterKey: masterKey
            )
            guard let cgImage = ImageDecoder.decode(plain) else {
                phase = .failed("原图解码失败（数据损坏或格式不认识）。")
                return
            }
            phase = .image(NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height)))
        } catch let error as PackageImportError {
            phase = .failed(error.errorDescription ?? "\(error)")
        } catch {
            phase = .failed("解密失败：\(error.localizedDescription)")
        }
    }

    /// 切换原图 / 水印图（重新解密目标变体）。
    func switchVariant(to newVariant: PhotoPreviewContext.Variant, context: PhotoPreviewContext, store: PackageLibraryStore) async {
        guard newVariant != variant else { return }
        var updated = context
        updated.variant = newVariant
        await load(context: updated, store: store)
    }

    /// 视频解密到临时文件交给播放器；关闭窗口时删除（不留明文痕迹）。
    private func loadVideo(
        photo: PhotoDTO,
        store: PackageLibraryStore,
        packageID: String,
        masterKey: Data
    ) async {
        cleanupTempFile()
        guard !photo.originalPath.isEmpty else {
            phase = .failed("该记录的视频文件路径为空，无法播放。")
            return
        }
        do {
            let plain = try await Self.decrypt(
                relPath: photo.originalPath,
                folder: PackagePaths.packageDirectory(id: packageID),
                masterKey: masterKey
            )
            // 视频文件的原始扩展名不进库（落盘统一 .enc），播放器按内容嗅探即可。
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("MacStationPreview-\(UUID().uuidString)")
                .appendingPathExtension("mov")
            try plain.write(to: url, options: .atomic)
            tempFileURL = url
            phase = .video(url)
        } catch {
            phase = .failed("视频解密失败：\(error.localizedDescription)")
        }
    }

    func cleanupTempFile() {
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
    }

    func suggestedFileName(ext: String) -> String {
        let time = MSFormat.day(.now)
        let label = variant == .watermarked ? "水印图" : "原图"
        return "CSC-\(time)-\(label).\(ext)"
    }

    private nonisolated static func decrypt(relPath: String, folder: URL, masterKey: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try PackageIO.readMedia(folder: folder, relPath: relPath, masterKey: masterKey)
        }.value
    }
}

// MARK: - 缩放图片容器

/// 原生 NSScrollView + NSImageView：滚轮/双指缩放、双击放大，桌面手感。
struct ZoomableImageBox: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSScrollView {
        let imageView = NSImageView()
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        let scroll = NSScrollView()
        scroll.documentView = imageView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 10
        scroll.backgroundColor = .windowBackgroundColor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? NSImageView)?.image = image
    }
}

// MARK: - 视频播放容器

/// AVKit 的原生播放器视图（支持全屏、进度条）。
struct AVPlayerBox: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = AVPlayer(url: url)
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
