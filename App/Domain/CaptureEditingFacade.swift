import Foundation
import SwiftData
import CSCore

/// 台账记录的编辑门面：备注、标签、移动归档。
///
/// 复用 CSCore 既有的 `CaptureEditor`/`CaptureMover`（它们已经保证了「改字段必同时
/// 留审计」），本类型只是把这两样收在一处、补一个 `allTagNames` 查询。
/// `context.save()` 仍由调用方（`AppEnvironment`）负责。
///
/// `@MainActor`：`CaptureEditor`/`CaptureMover` 是主线程隔离的 CSCore 类型。
@MainActor
struct CaptureEditingFacade {
    private let editor = CaptureEditor()
    private let mover = CaptureMover()

    init() {}

    func setNote(_ note: String, for capture: Capture, in context: ModelContext) {
        editor.setNote(note, for: capture, in: context)
    }

    func setTags(_ names: [String], for capture: Capture, in context: ModelContext) {
        editor.setTags(names, for: capture, in: context)
    }

    /// 当前库里的全部标签名（去重排序）。
    func allTagNames(in context: ModelContext) -> [String] {
        let descriptor = FetchDescriptor<Tag>(sortBy: [SortDescriptor(\.name)])
        return (try? context.fetch(descriptor))?.map(\.name) ?? []
    }

    func move(_ list: [Capture], to project: Project?, site: Site?, in context: ModelContext) {
        mover.move(list, to: project, site: site, in: context)
    }
}
