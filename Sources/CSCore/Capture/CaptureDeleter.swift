import Foundation
import SwiftData

/// 删除一条巡检记录及其全部落盘文件。
///
/// 为什么要有这个类型：`FileAsset` 只是路径记录，删库不会删文件。若不显式清理，
/// 照片会变成永远取不回来的孤儿——既占空间，又与「删除记录后原图与水印图同步删除」
/// 的验收条款（PRD §10）直接冲突。
///
/// 顺序刻意是**先删文件、后删记录**：反过来的话，一旦中途失败，数据库里已经没有
/// 记录指向那些文件，它们就彻底无人认领了。文件删除失败不影响记录删除——
/// 宁可留个孤儿文件，也不要留一条指向不存在文件的记录（后者会让详情页打不开）。
@MainActor
public struct CaptureDeleter {
    private let store: FileStore
    private let thumbRootURL: URL

    public init(store: FileStore, thumbRootURL: URL) {
        self.store = store
        self.thumbRootURL = thumbRootURL
    }

    /// 删除记录与它的三份文件（原图 / 水印图 / 缩略图）。
    /// - Returns: 实际尝试删除的文件数（删除失败的不计入成功，但不阻断）。
    @discardableResult
    public func delete(_ capture: Capture, in context: ModelContext) -> Int {
        var removed = 0

        for photo in capture.photos {
            // 加密文件走 FileStore（它管着加密根的相对路径解析）
            for relPath in [photo.originalPath, photo.watermarkedPath] where !relPath.isEmpty {
                if (try? store.delete(relativePath: relPath)) != nil { removed += 1 }
            }

            // 缩略图是明文，落在 Caches 根下，不走 FileStore
            if let thumbPath = photo.thumbPath, !thumbPath.isEmpty {
                let relative = ThumbnailRenderer.storagePath(fromAssetRelPath: thumbPath)
                let url = thumbRootURL.appendingPathComponent(relative)
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.removeItem(at: url)
                    removed += 1
                }
            }
        }

        // 级联：Photo / FileAsset / AuditLog 都随 Capture 删除
        // （关系上已声明 .cascade，见 Models/Capture.swift）
        context.delete(capture)
        return removed
    }

    /// 批量删除。逐条调用 `delete`，任一条失败不影响其余。
    @discardableResult
    public func delete(_ captures: [Capture], in context: ModelContext) -> Int {
        captures.reduce(0) { $0 + delete($1, in: context) }
    }
}
