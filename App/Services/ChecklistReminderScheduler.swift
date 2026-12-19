import Foundation
import UserNotifications
import CSCore

/// 巡查提醒本地通知（UNUserNotificationCenter）——853号令第15条「按频次提醒巡查」。
///
/// 与 `HazardReminderScheduler` 同一套机制，但语义不同：隐患提醒是「到某个未来时刻弹一条」，
/// 巡查提醒是「某个检查项现在已经逾期/从未排查过，尽快去查」——没有未来触发时刻可算，
/// 所以这里不用 `UNCalendarNotificationTrigger`，改用「立即请求 + 短延时触发」把一批逾期项
/// 合并为一条本地通知（避免每个逾期检查项各发一条把通知中心刷屏）。
///
/// 本地通知**不需要** Info.plist 权限键；首次排期前静默请求授权，用户拒绝也不阻断拍摄主流程
/// （设置页开关兜底：拒绝了，开关依然能打开，只是看不到系统通知）。
@MainActor
final class ChecklistReminderScheduler {

    static let shared = ChecklistReminderScheduler()

    private let center = UNUserNotificationCenter.current()
    /// 已请求过授权则不再重复弹系统弹窗。
    private var authorizationRequested = false

    /// 合并通知用的固定标识符：每次同步直接覆盖上一条，不会越攒越多。
    private static let identifier = "checklist-overdue-digest"

    // MARK: - 排期

    /// 用当前逾期清单整条重排：先撤旧再按需补新（清单为空时只撤不补）。
    func syncAll(_ overdueItems: [InspectionReminderCalculator.OverdueItem]) {
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        guard !overdueItems.isEmpty else { return }

        let request = UNNotificationRequest(
            identifier: Self.identifier,
            content: Self.content(overdueItems: overdueItems),
            // 5 秒后触发而非立即：避免开关刚打开那一刻就弹一条打断操作。
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        )
        authorizeThen { [center] in
            center.add(request)
        }
    }

    /// 设置页关闭开关时调用：撤掉待发的合并提醒。
    func cancelAll() {
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
    }

    private func authorizeThen(_ add: @escaping () -> Void) {
        if authorizationRequested {
            add()
            return
        }
        authorizationRequested = true
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            Task { @MainActor in add() }
        }
    }

    /// 通知文案（纯函数，供测试）：单条列出前 3 个检查项名，超出部分合计计数。
    nonisolated static func content(
        overdueItems: [InspectionReminderCalculator.OverdueItem]
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "巡查提醒"
        let names = overdueItems.prefix(3).map(\.name)
        let joined = names.joined(separator: "、")
        if overdueItems.count > names.count {
            content.body = "\(joined) 等 \(overdueItems.count) 项排查已到期，请尽快巡查。"
        } else {
            content.body = "\(joined) 排查已到期，请尽快巡查。"
        }
        content.sound = .default
        return content
    }
}
