import Foundation
import SwiftData

/// 工程规模档位。判据口径：建质规〔2025〕3号 §21。
///
/// 该条给出**安全总监触发线**（满足其一即应配备）：
/// - 现场施工人员峰值 > 500 人；
/// - 房建工程建筑面积 > 10 万㎡；
/// - 市政（合同价口径）工程造价 > 4 亿元；
/// - 隧道/轨道交通工程长度 > 4km。
///
/// 档位是用户对该工程落在这套判据里的自报归类（App 不替用户算，
/// 批次 C 的合规计算器用同一套判据做精确计算），驱动职责矩阵与文书模板抬头。
/// 存量工程轻量迁移统一落 `small`（= 未设定），不替历史工程下判断。
public enum ProjectScale: String, CaseIterable, Sendable {
    /// 未设定 / 判据以下。
    case small
    /// 中型（触线边缘，职责矩阵标准配备）。
    case medium
    /// 大型（≥安全总监触发线，文书抬头按大项目口径）。
    case large
    /// 超大型（显著高于触发线）。
    case superLarge = "super"
}

/// 工程（项目）。台账的归档维度之一。
///
/// 「水印是快照，台账是索引」：工程名会烧录进照片水印，而 `Capture.projectId`
/// 表达的是**当前归档归属**，两者可以不同——移动照片不改写像素，只改变索引。
@Model
public final class Project {
    @Attribute(.unique) public var id: String
    public var name: String
    public var createdAt: Date

    // MARK: 批次 A 新增配置字段（全部带默认值，保证旧库轻量迁移不炸）

    /// 规模档位（判据见 `ProjectScale` 文档）。存量工程默认 `small` = 未设定。
    public var scaleRaw: String = ProjectScale.small.rawValue

    /// 项目部全称（如「中铁十二局集团×××项目部」，抬头用）。
    /// `nil` = 未填，文书缺省用 `name`。
    public var fullTitle: String?

    /// 通知单编号前缀（默认「安字第」，编号形制见 `HazardNumberGenerator`）。
    public var noticePrefix: String = "安字第"

    /// 项目部安全管理部门名（默认「安质部」；公司级多为「安全质量部」，
    /// 不写死——见迭代总案 §2.3 调研事实）。
    public var departmentName: String = "安质部"

    /// 子公司抬头（如「中铁十二局集团第×工程有限公司」）。`nil` = 未填。
    public var parentCompanyTitle: String?

    /// 规模档位（经 `scaleRaw` 解包；未知 raw 如实退 `small`）。
    public var scale: ProjectScale {
        get { ProjectScale(rawValue: scaleRaw) ?? .small }
        set { scaleRaw = newValue.rawValue }
    }

    @Relationship(deleteRule: .cascade, inverse: \Site.project)
    public var sites: [Site] = []

    /// 名下分包商。工程删除即级联删除（隐患单据上对分包商的引用同时置空，
    /// 单据存活，见 `Hazard.subcontractor`）。
    @Relationship(deleteRule: .cascade, inverse: \Subcontractor.project)
    public var subcontractors: [Subcontractor] = []

    public init(
        id: String = UUID().uuidString,
        name: String,
        createdAt: Date = .now,
        scale: ProjectScale = .small,
        fullTitle: String? = nil,
        noticePrefix: String = "安字第",
        departmentName: String = "安质部",
        parentCompanyTitle: String? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.scaleRaw = scale.rawValue
        self.fullTitle = fullTitle
        self.noticePrefix = noticePrefix
        self.departmentName = departmentName
        self.parentCompanyTitle = parentCompanyTitle
    }
}
