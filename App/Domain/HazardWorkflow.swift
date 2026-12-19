import Foundation
import SwiftData
import CSCore

/// 隐患发起与状态流转（批次 B 隐患闭环）的纯业务逻辑。
///
/// 从 `AppEnvironment` 原样搬出：查询、发起、状态机校验、提醒调度都在这里；
/// `context.save()` 与失败提示（`lastError`）仍由调用方（`AppEnvironment`）负责——
/// 这样本类型可以脱离 `AppEnvironment` 单独构造、单独测试。
///
/// `@MainActor`：`HazardFlow`、`HazardReminderScheduler` 与 SwiftData 主上下文都是主线程隔离的。
@MainActor
struct HazardWorkflow {
    init() {}

    /// 隐患库（台账用）：未删除归属过滤交给界面，这里按签发时间倒序。
    func hazards(in context: ModelContext) -> [Hazard] {
        let descriptor = FetchDescriptor<Hazard>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        return (try? context.fetch(descriptor)) ?? []
    }

    func hazard(id: String, in context: ModelContext) -> Hazard? {
        var descriptor = FetchDescriptor<Hazard>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    enum IssueError: Error, LocalizedError {
        case underlying(Error)
        var errorDescription: String? {
            switch self {
            case .underlying(let error): "隐患发起失败：\(error.localizedDescription)"
            }
        }
    }

    enum TransitionError: Error, LocalizedError {
        case notAllowed(from: HazardStatus, to: HazardStatus)
        var errorDescription: String? {
            switch self {
            case .notAllowed(let from, let to):
                "不允许的状态流转：\(from.rawValue) → \(to.rawValue)"
            }
        }
    }

    /// 发起隐患（拍摄确认页保存时调用）：`HazardFlow.issue` 的 App 层壳——
    /// 签发人取当前拍摄人、签发时刻取校准后的当下，落库即排超期提醒。
    @discardableResult
    func issue(
        for capture: Capture,
        subcontractor: Subcontractor?,
        content: String? = nil,
        deadline: Date?,
        inspectorName: String,
        in context: ModelContext
    ) throws -> Hazard {
        let inspector = inspectorName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let hazard = try HazardFlow.issue(
                for: capture,
                subcontractor: subcontractor,
                content: content,
                deadline: deadline,
                issuedBy: inspector.isEmpty ? nil : inspector,
                now: TimeSync.now(),
                in: context
            )
            HazardReminderScheduler.shared.syncReminder(for: hazard)
            return hazard
        } catch {
            throw IssueError.underlying(error)
        }
    }

    /// 状态流转（确认页/详情页共用守门人）：状态机裁决通过才落库并同步提醒。
    func transition(_ hazard: Hazard, to status: HazardStatus, reviewResult: String? = nil) throws {
        guard HazardStateMachine.canTransition(from: hazard.status, to: status) else {
            throw TransitionError.notAllowed(from: hazard.status, to: status)
        }
        hazard.status = status
        if status == .closed || status == .open {
            hazard.reviewedAt = TimeSync.now()
            hazard.reviewResult = reviewResult
        }
        HazardReminderScheduler.shared.syncReminder(for: hazard)
    }
}
