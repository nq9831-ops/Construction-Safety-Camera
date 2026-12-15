import Foundation
import SwiftData

/// 归档：把「待归档」的记录正式归入台账。
///
/// 现场常常是「先拍下来、回头再统一确认」——一次巡查几十张，逐张确认太慢。
/// 这个类型只做一件事：把 `isArchived` 置真并留下审计痕迹。
///
/// 为什么收在这里而不是让 App 层直接改字段：与 `CaptureMover` 同一个理由——
/// 改归档状态必须与 `AuditLog` 同时发生，否则事后说不清「这条什么时候被确认的」。
@MainActor
public struct CaptureArchiver {

    public init() {}

    /// 批量归档。返回实际改动的条数（已经是归档态的不计入、不写日志）。
    @discardableResult
    public func archive(_ captures: [Capture], in context: ModelContext) -> Int {
        captures.reduce(0) { $0 + archive($1, in: context) }
    }

    /// 单条归档。
    @discardableResult
    public func archive(_ capture: Capture, in context: ModelContext) -> Int {
        guard !capture.isArchived else { return 0 }
        capture.isArchived = true
        let log = AuditLog(
            action: .archive,
            field: "isArchived",
            fromValue: "false",
            toValue: "true"
        )
        log.capture = capture
        context.insert(log)
        return 1
    }

    /// 退回待归档（误归档的补救路径）。
    @discardableResult
    public func unarchive(_ capture: Capture, in context: ModelContext) -> Int {
        guard capture.isArchived else { return 0 }
        capture.isArchived = false
        let log = AuditLog(
            action: .archive,
            field: "isArchived",
            fromValue: "true",
            toValue: "false"
        )
        log.capture = capture
        context.insert(log)
        return 1
    }
}
