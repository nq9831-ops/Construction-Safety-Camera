import AVFoundation
import CSCore
import UIKit

/// 恢复后的视频缩略图重建。
///
/// 视频首帧必须走 AVFoundation（CSCore 不依赖该框架），所以这一步只能留在 App 层：
/// 解密源片 → 写临时明文 .mov → 取首帧 → 按落库路径写回缩略图缓存。
/// 失败返回 false 不抛错——缩略图缺失只影响列表预览（界面降级占位图），
/// 不该让一次成功的恢复整体报错。
enum VideoThumbBackfiller {

    /// 重建单个视频的缩略图。`task` 来自恢复快照的 PhotoDTO（isVideo == true）。
    static func rebuild(
        task: ThumbnailRebuildTask,
        store: FileStore,
        masterKey: Data,
        thumbRoot: URL
    ) async -> Bool {
        guard task.isVideo, !task.originalPath.isEmpty else { return false }
        do {
            let crypto = try FileCrypto(keyData: masterKey)
            let cipher = try store.read(relPath: task.originalPath)
            let plain = try crypto.decrypt(cipher)

            // 临时明文（.mov 后缀——AVFoundation 靠后缀识别格式），用完即删。
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("restore-thumb-\(task.photoId).mov")
            try plain.write(to: temporary, options: .atomic)
            defer { try? FileManager.default.removeItem(at: temporary) }

            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: temporary))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1024, height: 1024)
            let (image, _) = try await generator.image(at: .zero)
            guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else {
                return false
            }

            let assetPath = task.thumbAssetPath
                ?? (try? ThumbnailRenderer.assetRelPath(forPhotoId: task.photoId, maxEdge: 512))
                ?? ""
            guard !assetPath.isEmpty else { return false }
            let storageRelative = ThumbnailRenderer.storagePath(fromAssetRelPath: assetPath)
            let target = thumbRoot.appendingPathComponent(storageRelative)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jpeg.write(to: target, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
