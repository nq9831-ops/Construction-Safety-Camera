import CoreGraphics
import Foundation

/// 恢复完成后待重建缩略图的照片信息（从快照 PhotoDTO 摘出的纯值）。
public struct ThumbnailRebuildTask: Equatable, Sendable {
    public let photoId: String
    /// 原图（或视频源片）的库内相对路径，密文。
    public let originalPath: String
    /// 落库的缩略图相对路径（`Caches/thumbs/…` 形态）；为空则按 photoId 生成。
    public let thumbAssetPath: String?
    /// 视频。视频缩略图由 App 层用 AVFoundation 取首帧重建，这里跳过。
    public let isVideo: Bool

    public init(photoId: String, originalPath: String, thumbAssetPath: String?, isVideo: Bool) {
        self.photoId = photoId
        self.originalPath = originalPath
        self.thumbAssetPath = thumbAssetPath
        self.isVideo = isVideo
    }

    /// 从快照的 PhotoDTO 生成任务列表（视频交给 App 层，这里直接给出标记）。
    public static func tasks(from photos: [PhotoDTO]) -> [ThumbnailRebuildTask] {
        photos.map {
            ThumbnailRebuildTask(
                photoId: $0.id,
                originalPath: $0.originalPath,
                thumbAssetPath: $0.thumbPath,
                isVideo: $0.isVideo
            )
        }
    }
}

/// 恢复后的缩略图重建。
///
/// 缩略图（明文，Caches）不进备份包——恢复后由原图密文现解现建，
/// 与系统回收缓存后按需重建是同一条路径。失败只计成功数，不抛错：
/// 缩略图缺失只影响列表滚动流畅度（界面回落占位图），不该让恢复整体失败。
public enum BackupThumbnailRebuilder {

    /// 重建照片缩略图，返回成功条数。视频任务由 App 层处理，本函数直接跳过。
    ///
    /// - Parameters:
    ///   - tasks: 待重建任务。
    ///   - store: 本机沙盒存取器（根目录与拍摄落盘一致）。
    ///   - crypto: **本机**密钥的加解密器——恢复后的文件已统一为本机密钥加密。
    ///   - thumbRootURL: 明文缩略图缓存根目录（系统的 Caches）。
    @discardableResult
    public static func rebuildPhotoThumbnails(
        _ tasks: [ThumbnailRebuildTask],
        store: FileStore,
        crypto: FileCrypto,
        thumbRootURL: URL
    ) -> Int {
        let renderer = ThumbnailRenderer()
        var rebuilt = 0
        for task in tasks where !task.isVideo {
            guard let cipher = try? store.read(relPath: task.originalPath),
                  let plain = try? crypto.decrypt(cipher),
                  let image = ImageDecoder.decode(plain) else {
                continue
            }
            do {
                let jpeg = try renderer.jpegData(from: image)
                // 落库路径形态是 `Caches/thumbs/<id>@<maxEdge>.jpg`，写缓存前
                // 还原成相对缓存根的路径——前缀知识只归 ThumbnailRenderer 所有。
                let assetPath = task.thumbAssetPath
                    ?? (try? renderer.assetRelPath(forPhotoId: task.photoId)) ?? ""
                guard !assetPath.isEmpty else { continue }
                let storageRelative = ThumbnailRenderer.storagePath(fromAssetRelPath: assetPath)
                let target = thumbRootURL.appendingPathComponent(storageRelative)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try jpeg.write(to: target, options: .atomic)
                rebuilt += 1
            } catch {
                // 单张失败不阻断其余缩略图重建；界面按缺图降级。
                continue
            }
        }
        return rebuilt
    }
}
