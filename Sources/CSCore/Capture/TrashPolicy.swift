import Foundation

/// 「最近删除」的保留期策略。
///
/// 与系统图库一致：删除先进回收站，保留 30 天后才真正销毁。工地上误删一张取证照的
/// 代价很高（现场往往已经回不去了），所以删除必须有可撤销窗口。
///
/// 策略放在 CSCore 而不是视图层，是为了让「多少天算过期」这条规则能在 macOS 上
/// `swift test` 验证——界面只负责把结果显示出来，不自己算天数。
public enum TrashPolicy {

    /// 保留天数。取系统图库的同值，用户不需要为两个 App 记两套规则。
    public static let retentionDays = 30

    /// 软删除时刻对应的彻底删除截止时刻。
    ///
    /// 用 `Calendar` 而不是 `TimeInterval(86400 * 30)`：夏令时切换的时区里
    /// 「30 个自然日」不等于「30 × 24 小时」。
    public static func purgeDeadline(for deletedAt: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: retentionDays, to: deletedAt) ?? deletedAt
    }

    /// 是否已到彻底删除时刻。
    public static func isExpired(
        deletedAt: Date,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        now >= purgeDeadline(for: deletedAt, calendar: calendar)
    }

    /// 剩余天数，用于界面提示「N 天后永久删除」。已过期返回 0。
    ///
    /// 不足一天按 1 取整：显示「0 天后永久删除」会让用户以为已经过期，
    /// 而实际上记录还在、还能恢复。
    public static func remainingDays(
        deletedAt: Date,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Int {
        let deadline = purgeDeadline(for: deletedAt, calendar: calendar)
        guard now < deadline else { return 0 }
        let seconds = deadline.timeIntervalSince(now)
        return max(1, Int(ceil(seconds / 86_400)))
    }
}
