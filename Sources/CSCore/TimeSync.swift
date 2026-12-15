import Foundation

/// 可信时间：设备时钟 + 校准偏移。
///
/// 防篡改的取证语义：改手机时钟不该改水印时间（竞品 Xeplin 的核心卖点）。
/// 校准由 App 层 `TimeSyncService` 完成（HTTP `Date` 响应头，多源取中位），
/// 本层只存偏移与换算——不碰网络，`swift test` 可完整覆盖。
///
/// 未校准时 `now()` 如实退回设备时间：水印照烧，只是少了「可信」加持；
/// 不做「没校准就拒绝拍照」——现场永远以拍到为先。
public enum TimeSync {
    /// 偏移存 UserDefaults 而不是 SwiftData：`masterKey()` 同款理由——
    /// 后台任务与扩展里拿不到 `ModelContext`。
    private static let offsetKey = "cscamera.timesync.offsetSeconds"

    /// 设备时钟相对可信时间的偏移（秒）＝ 可信 − 设备。`nil` = 未校准。
    public static var offset: TimeInterval? {
        get { UserDefaults.standard.object(forKey: offsetKey) as? Double }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: offsetKey)
            } else {
                UserDefaults.standard.removeObject(forKey: offsetKey)
            }
        }
    }

    /// 拍摄时间戳入口。已校准 = 设备时间 + 偏移；未校准 = 设备时间。
    public static func now() -> Date {
        Date().addingTimeInterval(offset ?? 0)
    }

    public static var isCalibrated: Bool { offset != nil }

    /// 设置页状态行文案。
    public static var statusText: String {
        guard let offset else { return "未校准（使用设备时间）" }
        let direction = offset >= 0 ? "快" : "慢"
        return String(format: "已校准（设备比可信时间%@ %.1f 秒）", direction, abs(offset))
    }

    /// 清零（测试用）。
    public static func resetForTesting() {
        offset = nil
    }
}
