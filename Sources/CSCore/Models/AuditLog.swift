import Foundation
import SwiftData

/// 归档变更动作。
public enum AuditAction: String, CaseIterable, Sendable {
    /// 移动归档（换工程或地点）
    case move
    /// 编辑元数据（地址修正、备注、标签）
    case edit
    /// 删除
    case delete
    /// 归档状态变更（待归档 ↔ 已归档）
    case archive
}

/// 归档变更留痕。
///
/// 存在理由：水印烧进像素后不可改，而台账归属可改。若不记录变更，
/// 就会出现「照片上写着工地 A、台账归在工地 B」而无人知道何时为何改过。
@Model
public final class AuditLog {
    @Attribute(.unique) public var id: String
    public var actionRaw: String
    public var field: String?
    public var fromValue: String?
    public var toValue: String?
    public var at: Date

    public var capture: Capture?

    public var action: AuditAction {
        get { AuditAction(rawValue: actionRaw) ?? .edit }
        set { actionRaw = newValue.rawValue }
    }

    public init(
        id: String = UUID().uuidString,
        action: AuditAction,
        field: String? = nil,
        fromValue: String? = nil,
        toValue: String? = nil,
        at: Date = .now
    ) {
        self.id = id
        self.actionRaw = action.rawValue
        self.field = field
        self.fromValue = fromValue
        self.toValue = toValue
        self.at = at
    }
}
