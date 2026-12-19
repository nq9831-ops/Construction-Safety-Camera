import Foundation

/// 合规日历：两部法规的生效节点与倒计时（纯函数）。
///
/// 日期是固定时刻（epoch 常量，+08:00 口径），不随设备时区漂移；
/// 倒计时按「本地日历的 0 点对 0 点」数整天，跨时区可用。
public enum ComplianceCalendar {

    // MARK: - 固定时刻（epoch，含 +08:00 偏移）

    /// 建质规〔2025〕3号 施行日：2026-03-26 00:00（UTC+8）。
    /// 该日起为**现行标准**，废止建质〔2008〕91号。
    public static let staffingRule2025EffectiveDate = Date(timeIntervalSince1970: 1_774_454_400)

    /// 国令第853号《生产安全事故隐患排查治理条例》施行日：2027-01-01 00:00（UTC+8）。
    /// 唯一的未来死线：排查清单化、月检报告存档 ≥3 年等义务自该日起。
    public static let stateOrder853EffectiveDate = Date(timeIntervalSince1970: 1_798_732_800)

    // MARK: - 条目

    public enum MilestoneKind: Sendable, Equatable {
        /// 已生效（现行标准）。
        case inForce
        /// 施行倒计时。
        case countdown
        /// 已施行（倒计时走完，切为现行）。
        case past
    }

    /// 日历卡上的一条。
    public struct Entry: Sendable, Equatable {
        public let title: String
        public let subtitle: String
        public let kind: MilestoneKind
        /// 剩余天数（含当日对当日整天数）。已生效/已施行 → nil。
        public let daysRemaining: Int?

        public init(title: String, subtitle: String, kind: MilestoneKind, daysRemaining: Int?) {
            self.title = title
            self.subtitle = subtitle
            self.kind = kind
            self.daysRemaining = daysRemaining
        }
    }

    /// 给定「今天」的两条合规日历（顺序固定：已生效在前，死线在后）。
    ///
    /// - Parameters:
    ///   - today: 当下时刻。测试传固定日期保证可复现。
    ///   - calendar: 当地历法（决定「今天」的 0 点与日期文本）。
    public static func entries(today: Date, calendar: Calendar) -> [Entry] {
        let daysTo853 = daysUntil(target: stateOrder853EffectiveDate, today: today, calendar: calendar)
        return [
            Entry(
                title: "建质规〔2025〕3号",
                subtitle: "已生效（2026-03-26）·现行标准",
                kind: .inForce,
                daysRemaining: nil
            ),
            Entry(
                title: "国令 853 号",
                subtitle: countdownSubtitle(days: daysTo853),
                kind: countdownKind(days: daysTo853),
                daysRemaining: daysTo853 >= 0 ? daysTo853 : nil
            ),
        ]
    }

    /// 距目标日的剩余整天数（0 点对 0 点；目标日在今天 → 0）。
    public static func daysUntil(target: Date, today: Date, calendar: Calendar) -> Int {
        let from = calendar.startOfDay(for: today)
        let to = calendar.startOfDay(for: target)
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }

    /// 倒计时文案。N > 0：「施行倒计时 N 天（2027-01-01）」；当天：「今日施行」；
    /// 已过：「已施行（2027-01-01）·现行标准」。
    public static func countdownSubtitle(days: Int) -> String {
        if days > 0 { return "施行倒计时 \(days) 天（2027-01-01）" }
        if days == 0 { return "今日施行（2027-01-01）·现行标准" }
        return "已施行（2027-01-01）·现行标准"
    }

    private static func countdownKind(days: Int) -> MilestoneKind {
        if days > 0 { return .countdown }
        if days == 0 { return .countdown }
        return .past
    }
}
