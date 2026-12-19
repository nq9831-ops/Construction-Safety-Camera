import Foundation
import SwiftData
import CSCore

/// 取证记录的查询与生命周期（归档 / 回收站 / 彻底删除）。
///
/// 从 `AppEnvironment` 原样搬出；`archive`/`unarchive`/`deletePermanently` 复用
/// CSCore 既有的 `CaptureArchiver`/`CaptureDeleter`，`trash`/`restore` 的软删除
/// 逻辑是 App 层自己写的审计记录（原实现就没有走 CSCore 的台账类型，照样搬）。
/// `context.save()` 仍由调用方（`AppEnvironment`）负责。
///
/// `@MainActor`：`CaptureArchiver`/`CaptureDeleter` 与 SwiftData 主上下文都是主线程隔离的，
/// 本类型只是它们的门面，隔离级别必须一致（否则编译期就会拦下跨线程调用）。
@MainActor
struct CaptureLibrary {
    private let archiver = CaptureArchiver()
    private let deleter: CaptureDeleter

    init(deleter: CaptureDeleter) {
        self.deleter = deleter
    }

    // MARK: 查询

    /// 全部可见记录（不含回收站），按拍摄时间倒序。
    func captures(includeTrashed: Bool = false, in context: ModelContext) -> [Capture] {
        let sort = [SortDescriptor(\Capture.capturedAt, order: .reverse)]
        let descriptor: FetchDescriptor<Capture>
        if includeTrashed {
            descriptor = FetchDescriptor(sortBy: sort)
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate<Capture> { $0.deletedAt == nil },
                sortBy: sort
            )
        }
        return (try? context.fetch(descriptor)) ?? []
    }

    func capture(id: String, in context: ModelContext) -> Capture? {
        var descriptor = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    /// 回收站里的记录，最近删除的在前。
    func trashedCaptures(in context: ModelContext) -> [Capture] {
        let descriptor = FetchDescriptor<Capture>(
            predicate: #Predicate<Capture> { $0.deletedAt != nil },
            sortBy: [SortDescriptor(\Capture.deletedAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: 归档 / 回收站 / 删除（全部留审计）

    func archive(_ list: [Capture], in context: ModelContext) {
        archiver.archive(list, in: context)
    }

    func unarchive(_ list: [Capture], in context: ModelContext) {
        for capture in list {
            archiver.unarchive(capture, in: context)
        }
    }

    /// 移入回收站（软删除）。落盘文件一个不动，保留期内可恢复。
    func trash(_ list: [Capture], in context: ModelContext) {
        let now = Date.now
        for capture in list where capture.deletedAt == nil {
            capture.deletedAt = now
            let log = AuditLog(action: .delete, field: "deletedAt", fromValue: nil, toValue: "trashed")
            context.insert(log)
            log.capture = capture
        }
    }

    func restore(_ list: [Capture], in context: ModelContext) {
        for capture in list where capture.deletedAt != nil {
            capture.deletedAt = nil
            let log = AuditLog(action: .delete, field: "deletedAt", fromValue: "trashed", toValue: nil)
            context.insert(log)
            log.capture = capture
        }
    }

    /// 彻底删除：先删文件、再删记录（`CaptureDeleter` 的顺序，中途失败不留悬空引用）。
    func deletePermanently(_ list: [Capture], in context: ModelContext) {
        deleter.delete(list, in: context)
    }

    /// 清掉超过保留期的回收站记录。
    func purgeExpiredTrash(in context: ModelContext) {
        let expired = trashedCaptures(in: context).filter { capture in
            guard let deletedAt = capture.deletedAt else { return false }
            return TrashPolicy.isExpired(deletedAt: deletedAt)
        }
        guard !expired.isEmpty else { return }
        deletePermanently(expired, in: context)
    }
}
