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

    /// 单据变化（发起/流转/改时限）后同步提醒：先撤旧再按需排新。
    func syncReminder(for hazard: Hazard) {
        let hazardId = hazard.id
        center.removePendingNotificationRequests(withIdentifiers: [identifier(hazardId)])

        guard let deadline = hazard.deadline else { return }
        guard deadline > Date.now else { return }
        switch hazard.status {
        case .open, .pendingReview, .major:
            schedule(hazardId: hazardId, deadline: deadline, content: hazard.content)
        case .closed, .overdue:
            break
        }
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

    private func schedule(hazardId: String, deadline: Date, content: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: deadline)

        let request = UNNotificationRequest(
            identifier: identifier(hazardId),
            content: Self.content(hazardId: hazardId, deadline: deadline, contentText: content),
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        authorizeThen { [center] in
            center.add(request)
        }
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
}
