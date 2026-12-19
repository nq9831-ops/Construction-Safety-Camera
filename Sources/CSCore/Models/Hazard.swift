import Foundation
import SwiftData

/// 隐患状态机。
///
/// 主线：`open`（未整改）→ `pendingReview`（待复查）→ `closed`（已闭环）。
/// 旁路：超时限判 `overdue`（可补改后重新申请复查）；任一未闭环状态经
/// 判定可升 `major`（重大隐患，须配套治理方案五要素）。
/// `closed` 是终态：销号归档后不允许再改——改历史闭环等于改证据。
public enum HazardStatus: String, CaseIterable, Sendable {
    /// 未整改（通知单已签发）。
    case open
    /// 整改完成，待复查。
    case pendingReview = "pending_review"
    /// 复查合格，闭环销号。终态。
    case closed
    /// 超过整改时限。可补改后申请复查。
    case overdue
    /// 重大隐患（治理方案按五要素建档，见 853 号令 §17）。
    case major
}

/// 隐患状态流转的纯函数裁决。不碰库、不碰时钟：调用方传入状态与当下，
/// 返回值可预测、可穷举测试。
public enum HazardStateMachine {

    /// 全部合法流转。键=起点，值=允许去的终点集合。
    public static let transitions: [HazardStatus: Set<HazardStatus>] = [
        .open: [.pendingReview, .overdue, .major],
        .pendingReview: [.closed, .open, .overdue, .major],
        .overdue: [.pendingReview, .major],
        .major: [.pendingReview],
        // 终态：闭环后任何再流转都不合法（含 closed → closed 的重复销号）。
        .closed: [],
    ]

    /// 给出某状态的全部合法去向。
    public static func allowedTransitions(from: HazardStatus) -> Set<HazardStatus> {
        transitions[from] ?? []
    }

    /// 是否允许从 `from` 流转到 `to`。
    public static func canTransition(from: HazardStatus, to: HazardStatus) -> Bool {
        allowedTransitions(from: from).contains(to)
    }

    /// 当前是否已超整改时限（开窗判断，不改库：提醒/预警用，真正的状态
    /// 迁移 `open|pendingReview → overdue` 由复查/归档动作显式执行）。
    /// 无时限（`nil`）不判超期。
    public static func isOverdue(deadline: Date?, now: Date) -> Bool {
        guard let deadline else { return false }
        return now > deadline
    }
}

/// 通知单编号生成：`安字第 261219-01 号`（前缀 + 空格 + 六位日序 + 流水 + 「号」）。
///
/// 刻意做成纯函数：编号由「当日已有编号集合 + 日期 + 前缀」唯一决定，
/// 同一天重复调用在集合不变时结果相同——可复现、可离线、可测试。
/// 流水号当日从 01 起逐日重排，跨日自然换新日期令牌；同日超过 99 单不截位，
/// 用实际位数保证 100 号与前 99 号不撞。
public enum HazardNumberGenerator {

    /// 生成下一个编号。
    ///
    /// - Parameters:
    ///   - existing: 库里已有的编号全量（含其他日期、其他工程的），生成器自行按当日过滤。
    ///   - date: 签发时刻。
    ///   - prefix: 编号前缀，默认「安字第」。工程可在 Project.noticePrefix 配置。
    ///   - calendar: 日期换算历法。测试传固定时区保证可复现。
    public static func next(
        existing: [String],
        date: Date,
        prefix: String = "安字第",
        calendar: Calendar = .current
    ) -> String {
        let token = dateToken(for: date, calendar: calendar)
        let todaySequences = existing.compactMap { parse($0) }
            .filter { $0.dateToken == token }
            .map(\.sequence)
        let nextSequence = (todaySequences.max() ?? 0) + 1
        return formatted(prefix: prefix, dateToken: token, sequence: nextSequence)
    }

    /// 编号串接。公开给测试与将来「通知单号补录」对齐用。
    public static func formatted(prefix: String, dateToken: String, sequence: Int) -> String {
        let digits = max(2, String(sequence).count)
        return "\(prefix) \(dateToken)-\(String(sequence).leftPad(to: digits)) 号"
    }

    /// 解析编号中的日期令牌与流水号；不合形制返回 `nil`。
    public static func parse(_ number: String) -> (dateToken: String, sequence: Int)? {
        // 形制：…<前缀><空格><六位日序>-<流水>…号。前缀可配置，故只认尾部形制。
        let pattern = try? NSRegularExpression(pattern: "(\\d{6})-(\\d+)")
        guard let pattern else { return nil }
        let range = NSRange(number.startIndex..., in: number)
        guard let match = pattern.firstMatch(in: number, range: range),
              match.numberOfRanges >= 3,
              let tokenRange = Range(match.range(at: 1), in: number),
              let seqRange = Range(match.range(at: 2), in: number)
        else { return nil }
        return (String(number[tokenRange]), Int(number[seqRange]) ?? 0)
    }

    /// 六位日期令牌：YYMMDD（如 261219 = 2026-12-19）。
    private static func dateToken(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let year = (c.year ?? 0) % 100
        return String(format: "%02d%02d%02d", year, c.month ?? 0, c.day ?? 0)
    }
}

private extension String {
    func leftPad(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}

/// 一条安全隐患：通知单签发 → 整改 → 复查闭环的完整业务对象。
///
/// 与 `Capture` 的关系是「证据引用」而非归档归属：隐患删除不带走照片，
/// 照片删除也不动隐患——证据的生命周期独立于业务单据。
@Model
public final class Hazard {
    @Attribute(.unique) public var id: String

    /// 所属工程（索引语义，与 `Capture.projectId` 同款）。
    public var projectId: String?

    /// 自动编号，如「安字第 261219-01 号」。生成规则见 `HazardNumberGenerator`。
    public var number: String

    /// 受检单位（责任分包商）。`nil` = 未指派（个体作业、总包自查等）。
    /// 分包商清退删除后指针自动置空（规则声明在 `Subcontractor.hazards` 侧），
    /// 隐患单据本身必须存活。
    public var subcontractor: Subcontractor?

    /// 隐患内容正文。
    public var content: String
    /// 部位（分部位记载，如「2#楼东侧 12 层临边」）。
    public var location: String?

    /// 整改建议。
    public var rectificationAdvice: String?

    /// 整改时限（「限于 ×年×月×日前」）。`nil` = 未限定。
    public var deadline: Date?

    /// 签发人（专职安全员/安全总监）。
    public var issuedBy: String?

    /// 状态落库存 raw。默认未整改。
    public var statusRaw: String = HazardStatus.open.rawValue

    /// 通知单号。自动编号即通知单编号时与 `number` 同值；补录的历史单据可不同。
    public var noticeNumber: String?

    public var createdAt: Date = Date.now

    // MARK: 整改回复（批次 B：阶段一二由安全员代记，阶段三分包自报）

    /// 整改回复正文（回复单 = 引用通知单编号 + 逐条完成情况 + 签字，代记口径）。
    public var rectificationReply: String?

    /// 逐条整改完成情况。落 JSON `[String]` 存 `Data`：轻量迁移对新增可选字段
    /// 最稳妥，也方便将来带「完成/未完成」结构化标记升级。
    public var replyItemsRaw: Data?

    /// 复查结论（复查销号或复查不合格退回时记录，如「复查合格，销号」/
    /// 「复查不合格：栏杆高度仍不足，退回整改」）。
    public var reviewResult: String?

    /// 复查时间。`nil` = 未复查。
    public var reviewedAt: Date?

    // MARK: 重大隐患治理方案五要素（853 号令 §17：措施/责任/资金/时限/应急预案）
    // 可选组：判定为重大后才要求补齐；`Hazard.hasMajorFiveElements` 校验齐备性。

    /// 治理措施。
    public var majorMeasures: String?
    /// 责任人/责任单位。
    public var majorResponsibility: String?
    /// 资金安排。
    public var majorFunds: String?
    /// 治理方案时限（与整改时限 `deadline` 分列：前者是方案口径，后者是通知单口径）。
    public var majorPlanDeadline: Date?
    /// 应急预案。
    public var majorEmergencyPlan: String?

    // MARK: 整改前后证据
    //
    // 反向关系属性声明在 Capture 侧（`Capture.hazardBefore` / `Capture.hazardAfter`
    // 各自带 `inverse: \Hazard.beforeCaptures` / `\Hazard.afterCaptures`）。两侧同时
    // 声明 `inverse:` 会让 SwiftData 宏循环展开（编译期 circular reference），所以
    // 这里保持普通属性——与 `Photo.capture` ↔ `Capture.photos` 同款。
    // 删除规则双向都是 .nullify：删隐患不带走证据照片，删照片也不动隐患单据。

    /// 整改前现状照片。
    public var beforeCaptures: [Capture] = []

    /// 整改后复核照片。
    public var afterCaptures: [Capture] = []

    /// 曾判定为重大。一旦置为 true 永不回退——即使隐患单后续流转到「待复查」「已关闭」，
    /// 倒查统计（180日内3次同类重大隐患）与「验收后3日内报告」都需要在关闭后仍能识别
    /// 它曾是重大隐患。由 `status` 的 setter 在置为 `.major` 时自动置位，调用方不需要
    /// 单独维护——这样无论哪条代码路径把状态改成 `.major`，这个标记都不会被漏掉。
    public var wasEverMajor: Bool = false

    /// 判定为重大隐患时，勾中的判定表条目 id 集合（`MajorHazardCriterion.id`）——留痕用，
    /// 不是定性依据的强绑定：判定表条目本身可能事后被编辑或删除，这里只记录「当时勾了哪些」。
    public var majorCriteriaCheckedRaw: Data?

    /// 经 `majorCriteriaCheckedRaw` 解包的勾选条目 id 列表；坏 JSON 如实当没有。
    public var majorCriteriaChecked: [String] {
        get {
            guard let raw = majorCriteriaCheckedRaw else { return [] }
            return (try? JSONDecoder().decode([String].self, from: raw)) ?? []
        }
        set { majorCriteriaCheckedRaw = (try? JSONEncoder().encode(newValue)) ?? nil }
    }

    /// 挂牌督办标记（853号令 §17，批次C余项）。纯人工标记，不挂任何自动化约束——
    /// 打不打、什么时候摘，完全由人决定；程序不因为这个字段限制任何其他操作。
    public var isPlacardSupervised: Bool = false

    /// 验收后向监管部门报告的留痕时间。`nil` = 尚未报告；点击标记后写入，不自动判定。
    public var majorReportedAt: Date?

    /// 验收后3日内报告监管部门的截止时间（853号令 §17/18，批次C余项）。
    ///
    /// 只在「曾判定为重大」且已验收销号（`.closed`）时才有意义——复查不合格退回整改
    /// 的情形不算「验收通过」，不计入这个时限。截止时间从 `reviewedAt`（销号那一刻）
    /// 起算，和用户确认的口径一致。
    public var majorReportDeadline: Date? {
        guard wasEverMajor, status == .closed, let reviewedAt else { return nil }
        return reviewedAt.addingTimeInterval(3 * 24 * 60 * 60)
    }

    /// 是否已超过报告时限且仍未标记已报告（开窗判断，不改库，调用方按需展示提醒）。
    public func isMajorReportOverdue(now: Date) -> Bool {
        guard majorReportedAt == nil, let deadline = majorReportDeadline else { return false }
        return now > deadline
    }

    /// 状态（经 `statusRaw` 解包）。
    public var status: HazardStatus {
        get { HazardStatus(rawValue: statusRaw) ?? .open }
        set {
            statusRaw = newValue.rawValue
            if newValue == .major { wasEverMajor = true }
        }
    }

    /// 重大隐患治理方案五要素是否齐备（判定 major 后 853 号令 §17 要求补齐）。
    /// 空串与纯空白视同没填，不能糊弄过关。
    public var hasMajorFiveElements: Bool {
        hasText(majorMeasures)
            && hasText(majorResponsibility)
            && hasText(majorFunds)
            && majorPlanDeadline != nil
            && hasText(majorEmergencyPlan)
    }

    /// 逐条整改完成情况（经 `replyItemsRaw` 解包；坏 JSON 如实当没有）。
    public var replyItems: [String] {
        get {
            guard let raw = replyItemsRaw else { return [] }
            return (try? JSONDecoder().decode([String].self, from: raw)) ?? []
        }
        set {
            replyItemsRaw = (try? JSONEncoder().encode(newValue)) ?? nil
        }
    }

    /// 当前是否已超整改时限（开窗判断，不改库）。
    public func isOverdue(now: Date) -> Bool {
        HazardStateMachine.isOverdue(deadline: deadline, now: now)
    }

    private func hasText(_ value: String?) -> Bool {
        !(value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public init(
        id: String = UUID().uuidString,
        projectId: String? = nil,
        number: String,
        subcontractor: Subcontractor? = nil,
        content: String,
        location: String? = nil,
        rectificationAdvice: String? = nil,
        deadline: Date? = nil,
        issuedBy: String? = nil,
        status: HazardStatus = .open,
        noticeNumber: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.projectId = projectId
        self.number = number
        self.subcontractor = subcontractor
        self.content = content
        self.location = location
        self.rectificationAdvice = rectificationAdvice
        self.deadline = deadline
        self.issuedBy = issuedBy
        self.statusRaw = status.rawValue
        if status == .major { self.wasEverMajor = true }
        self.noticeNumber = noticeNumber
        self.createdAt = createdAt
    }
}
