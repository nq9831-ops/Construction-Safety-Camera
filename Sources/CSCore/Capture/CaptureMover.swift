import Foundation
import SwiftData

/// 归档移动：把记录改挂到另一个工程 / 地点，并留下审计留痕。
///
/// 存在的理由来自建模原则（`architecture.md` §3）：
/// - **快照**（`projectNameSnapshot` / `siteNameSnapshot`）已烧进像素，永不改写；
/// - **索引**（`projectId` / `siteId`）表达当前归档，可以改。
///
/// 所以移动这件事只有两半：改索引、写 `AuditLog`。两者必须同时发生——
/// 只改索引不留痕，事后就说清不清「照片上写着工地 A、台账归在工地 B」是什么时候改的。
/// 把它收在一个类型里，是为了让 App 层没有第二处能绕过留痕直接写 `projectId`。
@MainActor
public struct CaptureMover {

    public init() {}

    /// 批量移动。返回实际写入的审计记录条数（没有变化的记录不产生日志）。
    @discardableResult
    public func move(
        _ captures: [Capture],
        to project: Project?,
        site: Site?,
        in context: ModelContext
    ) -> Int {
        captures.reduce(0) { $0 + move($1, to: project, site: site, in: context) }
    }

    /// 单条移动。
    ///
    /// - Parameters:
    ///   - project: 目标工程。传 `nil` 表示取消归档。
    ///   - site: 目标地点。传 `nil` 表示不指定地点。
    ///
    /// 只给了地点、没给工程时，工程取该地点的上级——否则会出现
    /// 「地点属于工地B、记录却归档在工地A」这种自相矛盾的组合。
    @discardableResult
    public func move(
        _ capture: Capture,
        to project: Project?,
        site: Site?,
        in context: ModelContext
    ) -> Int {
        let resolvedProject = project ?? site?.project
        var written = 0

        if capture.projectId != resolvedProject?.id {
            insertLog(
                capture: capture,
                field: "projectId",
                from: capture.projectId,
                to: resolvedProject?.id,
                in: context
            )
            capture.projectId = resolvedProject?.id
            written += 1
        }

        if capture.siteId != site?.id {
            insertLog(
                capture: capture,
                field: "siteId",
                from: capture.siteId,
                to: site?.id,
                in: context
            )
            capture.siteId = site?.id
            written += 1
        }

        return written
    }

    private func insertLog(
        capture: Capture,
        field: String,
        from: String?,
        to: String?,
        in context: ModelContext
    ) {
        let log = AuditLog(action: .move, field: field, fromValue: from, toValue: to)
        context.insert(log)
        log.capture = capture
    }
}
