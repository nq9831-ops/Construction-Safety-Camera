import Foundation
import UserNotifications
import CSCore

/// 隐患超期本地提醒（UNUserNotificationCenter）。
///
/// 排期规则（与状态机口径一致）：
/// - 有时限且未过点的未闭环单（未整改/待复查/重大）在时限到点弹一条本地通知；
/// - 已闭环单撤下提醒（终态不再吵人）；
/// - 已过点的单不排（台账里已是超期红标，无点可排）。
///
/// 本地通知**不需要** Info.plist 权限键；首次排期前静默请求授权，
/// 用户拒绝也不阻断拍摄主流程（台账红标兜底）。
@MainActor
final class HazardReminderScheduler {

    static let shared = HazardReminderScheduler()

    private let center = UNUserNotificationCenter.current()
    /// 已请求过授权则不再重复弹系统弹窗。
    private var authorizationRequested = false

    // MARK: - 排期

    /// 单据变化（发起/流转/改时限）后同步提醒：先撤旧再按需排新。同时顺带同步重大隐患
    /// 验收后 3 日报告提醒（853号令 §17/18，批次C余项）——两种提醒共用同一个同步时机，
    /// 调用方不用在每个改动点分别记两次。
    func syncReminder(for hazard: Hazard) {
        let hazardId = hazard.id
        center.removePendingNotificationRequests(withIdentifiers: [identifier(hazardId)])

        if let deadline = hazard.deadline, deadline > Date.now {
            switch hazard.status {
            case .open, .pendingReview, .major:
                schedule(hazardId: hazardId, deadline: deadline, content: hazard.content)
            case .closed, .overdue:
                break
            }
        }

        syncMajorReportReminder(for: hazard)
    }

    /// 清单同步：启动/进台账时对全部未闭环单调一遍（时限改动、补改后重排）。
    func syncAll(_ hazards: [Hazard]) {
        for hazard in hazards {
            syncReminder(for: hazard)
        }
    }

    func cancelReminder(hazardId: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier(hazardId)])
    }

    /// 重大隐患验收后 3 日报告提醒：曾判定为重大、已验收销号、尚未标记「已报告」才会排上。
    /// 用户点「标记已报告」或单据再次变化（如撤销销号重开）都会经由 `syncReminder` 重新核算，
    /// 不会悬挂一条过期提醒。
    func syncMajorReportReminder(for hazard: Hazard) {
        let id = majorReportIdentifier(hazard.id)
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard let deadline = hazard.majorReportDeadline, deadline > Date.now else { return }
        let request = UNNotificationRequest(
            identifier: id,
            content: Self.majorReportContent(hazardId: hazard.id, deadline: deadline, contentText: hazard.content),
            trigger: calendarTrigger(for: deadline)
        )
        authorizeThen { [center] in
            center.add(request)
        }
    }

    private func schedule(hazardId: String, deadline: Date, content: String) {
        let request = UNNotificationRequest(
            identifier: identifier(hazardId),
            content: Self.content(hazardId: hazardId, deadline: deadline, contentText: content),
            trigger: calendarTrigger(for: deadline)
        )
        authorizeThen { [center] in
            center.add(request)
        }
    }

    private func calendarTrigger(for deadline: Date) -> UNCalendarNotificationTrigger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: deadline)
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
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

    private func identifier(_ hazardId: String) -> String {
        "hazard-overdue-\(hazardId)"
    }

    private func majorReportIdentifier(_ hazardId: String) -> String {
        "hazard-majorreport-\(hazardId)"
    }

    /// 通知文案（纯函数，供测试）。
    nonisolated static func content(hazardId: String, deadline: Date, contentText: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "隐患整改超期"
        let trimmed = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = trimmed.isEmpty ? "编号 \(hazardId)" : trimmed
        content.body = "「\(summary)」已超过整改时限，请复查或标记超期。"
        content.sound = .default
        return content
    }

    /// 重大隐患验收后报告提醒文案（纯函数，供测试）。
    nonisolated static func majorReportContent(
        hazardId: String, deadline: Date, contentText: String
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "重大隐患报告提醒"
        let trimmed = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = trimmed.isEmpty ? "编号 \(hazardId)" : trimmed
        content.body = "「\(summary)」验收销号已满 3 日，请及时报告监管部门并在台账标记已报告。"
        content.sound = .default
        return content
    }
}
