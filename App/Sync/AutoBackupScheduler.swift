import BackgroundTasks
import CSCore
import UIKit

/// 后台自动增量备份调度器（`BGProcessingTask`）。
///
/// 职责边界：只负责向系统注册 / 提交 / 取消后台任务，并在系统回调时驱动
/// `CloudBackupStore` 复用现有自动备份编排；「该不该调度 / 该不该执行」的判定
/// 全部在 CSCore 的 `AutoBackupPolicy`（纯逻辑，`swift test` 可测）。
///
/// 系统在设备充电、锁屏且资源允许时回调；每次回调只跑一轮增量备份，
/// 结束后立即重排下一轮。App 启动与前后台切换时也会刷新调度。
@MainActor
final class AutoBackupScheduler {

    static let shared = AutoBackupScheduler()

    /// 系统当前交给本 App 的后台任务句柄。
    private var activeTask: BGProcessingTask?
    /// 正在跑的后台备份 Task（过期时取消它，取消会沿结构化并发传进备份编排）。
    private var runningTask: Task<Void, Never>?
    /// 当前任务是否已调用过 `setTaskCompleted`（防止过期回调与正常收尾重复调用）。
    private var activeTaskFinished = false

    private init() {}

    // MARK: - 注册

    /// 注册后台任务处理器。必须在 App 启动完成前（`didFinishLaunching`）调用一次。
    func register() {
        // 读取电池状态前需开启监控（仅主线程、幂等）。
        UIDevice.current.isBatteryMonitoringEnabled = true
        let identifier = AutoBackupPolicy.taskIdentifier
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                self?.handle(processing)
            }
        }
    }

    // MARK: - 调度 / 取消

    /// 按当前状态重排（或取消）下一轮后台备份。
    /// App 启动、场景切换、自动备份开关 / 连接状态 / 密码变化、每轮备份结束后调用。
    func refreshSchedule() {
        let store = CloudBackupStore.shared
        guard AutoBackupPolicy.shouldSchedule(
            autoBackupEnabled: store.autoBackupEnabled,
            isConnected: store.isConnected,
            hasBackupPassword: store.hasBackupPassword
        ) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: AutoBackupPolicy.taskIdentifier)
            return
        }

        let request = BGProcessingTaskRequest(identifier: AutoBackupPolicy.taskIdentifier)
        request.requiresExternalPower = AutoBackupPolicy.requiresExternalPower
        // 备份目标是本地 / 文件 App 文件夹，不要求网络。
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = AutoBackupPolicy.earliestBeginDate(after: Date())
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 模拟器或系统限制（未授权 / 配额）下提交失败：不影响前台手动备份。
            // 不写 lastError——那是备份结果，不是调度结果；仅调试日志可见。
            #if DEBUG
            print("[AutoBackup] 后台备份调度失败：\(error.localizedDescription)")
            #endif
        }
    }

    // MARK: - 系统回调

    private func handle(_ task: BGProcessingTask) {
        // 极端情况下上一轮还没收尾：先把旧任务按失败结掉，避免句柄泄漏。
        if let activeTask, !activeTaskFinished {
            activeTask.setTaskCompleted(success: false)
            runningTask?.cancel()
        }
        activeTask = task
        activeTaskFinished = false

        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.expire(task)
            }
        }

        // 系统回调时条件可能已变化（用户关了开关 / 拔了电源），执行前复核。
        let store = CloudBackupStore.shared
        let allowed = AutoBackupPolicy.shouldRun(
            autoBackupEnabled: store.autoBackupEnabled,
            isConnected: store.isConnected,
            hasBackupPassword: store.hasBackupPassword,
            isOnExternalPower: Self.isOnExternalPower,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        guard allowed else {
            finish(task, success: false)
            return
        }

        runningTask = Task { @MainActor [weak self] in
            let success = await store.performBackgroundBackup()
            self?.finish(task, success: success)
        }
    }

    /// 系统即将回收后台执行时间：取消备份并如实按未完成收尾，随后重排下一轮。
    private func expire(_ task: BGProcessingTask) {
        guard activeTask === task, !activeTaskFinished else { return }
        activeTaskFinished = true
        activeTask = nil
        runningTask?.cancel()
        runningTask = nil
        task.setTaskCompleted(success: false)
        refreshSchedule()
    }

    /// 正常收尾：回报系统并安排下一轮。
    private func finish(_ task: BGProcessingTask, success: Bool) {
        guard activeTask === task, !activeTaskFinished else { return }
        activeTaskFinished = true
        activeTask = nil
        runningTask = nil
        task.setTaskCompleted(success: success)
        refreshSchedule()
    }

    private static var isOnExternalPower: Bool {
        let state = UIDevice.current.batteryState
        return state == .charging || state == .full
    }
}
