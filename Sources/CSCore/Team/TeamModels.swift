import Foundation

/// 团队协作的数据模型（**接口预留，暂不落地存储**）。
///
/// 只做 `Codable` 值类型、**不注册进 SwiftData**：现在没有任何界面会写它们，
/// 贸然加表会多出一次 schema 迁移，也会让 `ModelContainerFactoryTests` 的
/// 11 个实体断言失效。等真正做团队协作时再把这些搬进 SwiftData。
///
/// 先把字段形状定下来，是为了让后续开发（成员管理 / 打卡考勤 / 审批流）
/// 有一个明确的对接面，而不是每次重新发明字段名。

// MARK: - 成员

/// 团队成员。
public struct TeamMember: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// 显示名。
    public var name: String
    /// 角色：如 `safety_officer` / `inspector` / `manager`。
    ///
    /// 用字符串而不是枚举：角色是**组织侧**的概念，后端可以加，
    /// 客户端不该因为枚举不认识就丢弃这条。
    public var role: String
    /// 是否已停用。停用后不出现在打卡与派发列表里。
    public var isActive: Bool
    /// 加入时间。
    public var joinedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        role: String = "inspector",
        isActive: Bool = true,
        joinedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.isActive = isActive
        self.joinedAt = joinedAt
    }
}

// MARK: - 打卡

/// 一条打卡/考勤记录。
public struct AttendanceRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var memberId: String
    /// 打卡时间。
    public var timestamp: Date
    /// 打卡类型：`check_in` / `check_out`。
    public var kind: String
    /// 打卡时的位置（可选）。
    public var lat: Double?
    public var lng: Double?
    /// 备注。
    public var note: String?

    public init(
        id: String = UUID().uuidString,
        memberId: String,
        timestamp: Date = .now,
        kind: String = "check_in",
        lat: Double? = nil,
        lng: Double? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.memberId = memberId
        self.timestamp = timestamp
        self.kind = kind
        self.lat = lat
        self.lng = lng
        self.note = note
    }
}

// MARK: - 审批

/// 审批流中的一个请求。
public struct ApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// 发起人（`TeamMember.id`）。
    public var requesterId: String
    /// 审批对象：目前只约定为「一条取证记录」——`captureId` 或其哈希。
    public var subjectId: String
    /// 审批类型：如 `archive` / `export` / `edit`。
    public var kind: String
    /// 状态：`pending` / `approved` / `rejected`。
    public var status: String
    /// 提交时间。
    public var submittedAt: Date
    /// 处理时间（未处理为 nil）。
    public var decidedAt: Date?
    /// 审批意见。
    public var comment: String?

    public init(
        id: String = UUID().uuidString,
        requesterId: String,
        subjectId: String,
        kind: String = "archive",
        status: String = "pending",
        submittedAt: Date = .now,
        decidedAt: Date? = nil,
        comment: String? = nil
    ) {
        self.id = id
        self.requesterId = requesterId
        self.subjectId = subjectId
        self.kind = kind
        self.status = status
        self.submittedAt = submittedAt
        self.decidedAt = decidedAt
        self.comment = comment
    }
}
