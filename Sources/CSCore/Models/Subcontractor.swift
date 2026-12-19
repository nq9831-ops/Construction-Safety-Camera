import Foundation
import SwiftData

/// 分包商状态：在册（仍在履约）/ 清退（已退场，名录保留供历史台账追溯）。
public enum SubcontractorStatus: String, CaseIterable, Sendable {
    case onRecord = "on_record"
    case discharged = "discharged"
}

/// 分包商名下的专职安全员。
///
/// 子实体而非内嵌 JSON：名录要按「是否持证」统计、随分包商级联删除，
/// SwiftData 关系天然给这两件事兜底。
@Model
public final class SubcontractorOfficer {
    @Attribute(.unique) public var id: String
    public var name: String
    public var phone: String?
    /// 是否持证（专职安全员证书）。未核验前如实存 `false`，不替人打勾。
    public var isCertified: Bool = false

    public var subcontractor: Subcontractor?

    public init(
        id: String = UUID().uuidString,
        name: String,
        phone: String? = nil,
        isCertified: Bool = false
    ) {
        self.id = id
        self.name = name
        self.phone = phone
        self.isCertified = isCertified
    }
}

/// 分包商。挂在 `Project` 下（工程删除即级联删除），供隐患派单、
/// 分包考核（批次 D）与专职安全员配比合规检查使用。
@Model
public final class Subcontractor {
    @Attribute(.unique) public var id: String
    public var name: String

    /// 负责人姓名。
    public var managerName: String?
    /// 负责人/资料电话。
    public var phone: String?

    /// 施工人数。驱动分包专职安全员配比合规检查（建质规〔2025〕3号：
    /// <50 人 1 名、50–200 人 2 名、≥200 人 ≥3 名且 ≥ 施工人员总数 1%）。
    /// **0 = 未知**：人数没摸清时如实存 0，不编造，合规检查对 0 按未知豁免。
    public var workerCount: Int = 0

    /// 资质（如「模板脚手架专业承包不分等级」）。
    public var qualification: String?

    /// 在册/清退。清退不删除：历史隐患台账还要能追溯到当时的责任单位。
    public var statusRaw: String = SubcontractorStatus.onRecord.rawValue

    public var createdAt: Date = Date.now

    /// 名下专职安全员名录。随分包商级联删除。
    @Relationship(deleteRule: .cascade, inverse: \SubcontractorOfficer.subcontractor)
    public var officers: [SubcontractorOfficer] = []

    /// 名下作为受检单位的隐患单据。反向属性声明在 `Hazard.subcontractor` 侧；
    /// 本侧的删除规则：分包商删除（或随工程级联删除）时**隐患单据存活**、
    /// 其受检单位指针自动置空（.nullify），历史台账不丢单。
    @Relationship(deleteRule: .nullify, inverse: \Hazard.subcontractor)
    public var hazards: [Hazard] = []

    /// 所属工程。
    public var project: Project?

    /// 状态（经 `statusRaw` 解包）。
    public var status: SubcontractorStatus {
        get { SubcontractorStatus(rawValue: statusRaw) ?? .onRecord }
        set { statusRaw = newValue.rawValue }
    }

    /// 持证安全员数。
    public var certifiedOfficerCount: Int {
        officers.filter(\.isCertified).count
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        managerName: String? = nil,
        phone: String? = nil,
        workerCount: Int = 0,
        qualification: String? = nil,
        status: SubcontractorStatus = .onRecord,
        project: Project? = nil
    ) {
        self.id = id
        self.name = name
        self.managerName = managerName
        self.phone = phone
        self.workerCount = workerCount
        self.qualification = qualification
        self.statusRaw = status.rawValue
        self.project = project
    }
}

/// 分包专职安全员配比口径（建质规〔2025〕3号，2026-03-26 起施行）。
///
/// 原文口径：<50 人 1 名；50–200 人 2 名；≥200 人 ≥3 名**且** ≥ 施工人员总数 1%。
/// 纯函数化放 CSCore：App 层考核页（批次 D）与合规计算器（批次 C）共用同一实现，
/// 不许各写一份口径。
public enum SubcontractorStaffing {

    /// 按施工人数给出**至少**应配专职安全员数。
    /// 人数 0 = 未知，返回 `nil`（不配比不判罚，等摸清人数再说）。
    public static func requiredOfficerCount(workerCount: Int) -> Int? {
        guard workerCount > 0 else { return nil }
        if workerCount < 50 { return 1 }
        if workerCount < 200 { return 2 }
        // ≥200：3 名与总数 1% 取大（1% 非整则向上取整，宁紧勿松）。
        let onePercent = Int((Double(workerCount) * 0.01).rounded(.up))
        return max(3, onePercent)
    }

    /// 配比是否达标。人数未知（0）按「无法判定」返回 `nil`，不判罚。
    public static func isCompliant(certifiedCount: Int, workerCount: Int) -> Bool? {
        guard let required = requiredOfficerCount(workerCount: workerCount) else { return nil }
        return certifiedCount >= required
    }
}
