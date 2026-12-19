import Foundation
import SwiftData

/// 界面主题偏好。
///
/// 存的是用户显式选择；"跟随系统"表示不干预系统外观，
/// 由根视图把它翻译成 `preferredColorScheme(nil)`。
public enum ThemeMode: String, CaseIterable, Sendable {
    /// 跟随系统外观。
    case system
    /// 强制浅色。
    case light
    /// 强制深色。
    case dark

    /// 设置页展示名。
    public var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

/// 用户配置（单例）。
///
/// **不存 `projectName`**：PRD §4.3 原设计是"项目名称来自用户配置的单值字段"，
/// 但 `docs/architecture.md` 第 4.1 节已把它修正为 `Project` / `Site` 独立实体
/// （单值字符串无法承载"多工程"与"照片可在工程间移动"）。这里只保留
/// `defaultProjectId` 作为拍摄时的默认选中项，工程名一律引用 `Project` 实体，
/// 避免同一事实存两份而互相漂移。
@Model
public final class UserProfile {
    /// 固定单例标识。整个库只应存在一条。
    public static let singletonId = "user-profile-singleton"

    @Attribute(.unique) public var id: String
    public var inspectorName: String
    public var faceIdEnabled: Bool
    /// 拍摄时默认选中的工程。为 nil 表示未设置，拍摄前必须选定。
    public var defaultProjectId: String?

    /// 水印字段的选择与顺序（按 `WatermarkFieldCatalog.labels` 里的 label）。
    ///
    /// `nil` = 全部字段按默认顺序（老用户的存量行为不变）；空数组 = 一个都不画。
    /// 存成数组而不是 Set：顺序就是版面顺序，丢了这个信息就再也排不回去。
    public var watermarkFieldKeys: [String]?

    /// 水印样式的 JSON 快照（字号倍数、文字颜色、底衬透明度、位置、自定义文案）。
    ///
    /// 存 JSON 而不是逐项加列：一次加四项配置，逐列会让 `UserProfile` 的列数
    /// 随需求线性膨胀，且每次加列都要过一遍 SwiftData 迁移；一段 JSON 以后
    /// 加字段不用动 schema。代价是坏数据要靠 `WatermarkStyle.decoded(from:)` 兜底。
    ///
    /// `nil` = 从未调过样式，全部默认（存量用户行为不变）。
    public var watermarkStyleJSON: String?

    /// 拍摄前是否必须填写「检查项」。
    ///
    /// 默认 `false`：现场常常「先拍下来再补说明」，把快门卡在必填项上会错过时机。
    /// 打开后快门在检查项为空时禁用（`CameraScreen.canCapture` 读这个值）。
    public var itemNameRequired: Bool = false

    /// 是否在水印里显示天气。
    ///
    /// 默认 `false`：这是本项目唯一的联网功能，不能默认打开。
    /// 打开后断网时该字段自动隐藏（不走占位文案）。
    public var weatherEnabled: Bool = false

    /// 是否在水印上叠加定位小地图（联网拉 OSM 瓦片）。默认关：全项目第二个联网项。
    /// 拉不到时水印自动没有地图（与天气同一降级纪律）。
    public var mapTileEnabled: Bool = false

    /// 快拍模式：跳过确认页，快门直接归档。
    /// 现场连拍时逐张确认太慢；快拍后在台账批量补录栏目与检查项。
    public var quickCaptureEnabled: Bool = false

    /// 录制 4K 视频。默认关：4K 码率大、发热快，且不是所有机型都支持
    /// （`CameraSession.setVideoQuality` 会在设备拒绝时保持当前档）。
    public var video4KEnabled: Bool = false

    /// 录像静音（不收现场声音）。默认关。
    public var micMuted: Bool = false

    /// 是否开启 iCloud 同步（密文 + 密钥）。
    ///
    /// 默认 `false`。**这是本项目唯一会削弱现有安全边界的开关**：
    /// 开启后主密钥改用 `kSecAttrSynchronizable` 存进 iCloud 钥匙串，
    /// 换机能继续解密旧照片（用户明确选择）。
    /// 关闭时必须把密钥迁回 `ThisDeviceOnly`（`KeychainKeyStore.migrate`）。
    public var icloudSyncEnabled: Bool = false

    /// 界面主题：`ThemeMode` 的原始值（跟随系统 / 浅色 / 深色）。
    ///
    /// 存 String 而不是直接存枚举：SwiftData 对自定义 Raw Representable 枚举的
    /// 持久化就是按 rawValue 走的，显式存字符串让 schema 语义一目了然。
    /// 默认 `"system"`：新用户跟随系统外观（此前 App 恒为深色，改为可选是有意的行为变化）。
    public var themeModeRaw: String = ThemeMode.system.rawValue

    /// 是否已看过首次启动的四页使用引导。默认 `false`：新用户首次启动弹出引导；
    /// 看完或跳过后置 `true`，之后只有设置页「使用引导」能再唤起（只置运行时标志，不回写此列）。
    public var hasSeenOnboarding: Bool = false

    /// 巡查提醒：检查项词条配置了排查频次时，是否按到期本地提醒（见 `InspectionReminderCalculator`）。
    ///
    /// 默认 `false`：和天气/小地图/4K 一样，新能力默认关、用户自己决定要不要。
    /// 打开后由 App 层在冷启动/台账变化时调用调度器扫一遍逾期检查项。
    public var checklistReminderEnabled: Bool = false

    /// 界面主题的便捷读写入口；非法存量值一律按「跟随系统」兜底。
    public var themeMode: ThemeMode {
        get { ThemeMode(rawValue: themeModeRaw) ?? .system }
        set { themeModeRaw = newValue.rawValue }
    }

    public init(
        id: String = UserProfile.singletonId,
        inspectorName: String = "",
        faceIdEnabled: Bool = false,
        defaultProjectId: String? = nil,
        watermarkFieldKeys: [String]? = nil,
        watermarkStyleJSON: String? = nil,
        itemNameRequired: Bool = false,
        weatherEnabled: Bool = false,
        icloudSyncEnabled: Bool = false,
        mapTileEnabled: Bool = false,
        quickCaptureEnabled: Bool = false,
        video4KEnabled: Bool = false,
        micMuted: Bool = false,
        checklistReminderEnabled: Bool = false
    ) {
        self.id = id
        self.inspectorName = inspectorName
        self.faceIdEnabled = faceIdEnabled
        self.defaultProjectId = defaultProjectId
        self.watermarkFieldKeys = watermarkFieldKeys
        self.watermarkStyleJSON = watermarkStyleJSON
        self.itemNameRequired = itemNameRequired
        self.weatherEnabled = weatherEnabled
        self.icloudSyncEnabled = icloudSyncEnabled
        self.mapTileEnabled = mapTileEnabled
        self.quickCaptureEnabled = quickCaptureEnabled
        self.video4KEnabled = video4KEnabled
        self.micMuted = micMuted
        self.checklistReminderEnabled = checklistReminderEnabled
    }
}
