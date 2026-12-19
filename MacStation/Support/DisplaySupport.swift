import CSCore
import Foundation

// MARK: - 九栏目展示

/// 九栏目的展示信息：中文名、图标。
///
/// 与 App 侧 `CategoryDisplay.swift` 同一份文案（那份文件在 App/ 目录，绑定
/// SwiftUI 的 iOS 用法，不能进 macOS target）；id 语义不变——数据库里始终是
/// `BuiltInCategory.rawValue`，这里只负责翻译给人看。
extension BuiltInCategory {
    var msDisplayName: String {
        switch self {
        case .dailyPatrol: "日常巡检"
        case .hazard: "隐患记录"
        case .rectifyBefore: "整改前"
        case .rectifyAfter: "整改后"
        case .preShiftBriefing: "班前教育"
        case .specialEquipment: "特种设备"
        case .edgeOpening: "临边洞口"
        case .fireHotWork: "消防动火"
        case .civilizedConstruction: "文明施工"
        }
    }

    var msSymbolName: String {
        switch self {
        case .dailyPatrol: "checkmark.seal"
        case .hazard: "exclamationmark.triangle.fill"
        case .rectifyBefore: "arrow.uturn.left.circle"
        case .rectifyAfter: "checkmark.circle.fill"
        case .preShiftBriefing: "person.3.fill"
        case .specialEquipment: "gearshape.2.fill"
        case .edgeOpening: "square.dashed"
        case .fireHotWork: "flame.fill"
        case .civilizedConstruction: "leaf.fill"
        }
    }
}

/// 管理台的栏目查询工具。
enum MSCategory {

    /// 九栏目，顺序即展示顺序。
    static let ordered: [BuiltInCategory] = BuiltInCategory.allCases

    /// id → 中文名。未知 id 原样返回，不编造分类。
    static func name(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.msDisplayName ?? id
    }

    /// id → SF Symbol。
    static func symbol(for id: String) -> String {
        BuiltInCategory(rawValue: id)?.msSymbolName ?? "camera.viewfinder"
    }

    /// 是否隐患记录（周报的明细表、台账的归档状态判定都以此为准）。
    static func isHazard(_ id: String) -> Bool {
        id == BuiltInCategory.hazard.rawValue
    }
}

// MARK: - 隐患状态展示

/// 隐患状态机（CSCore `HazardStatus`）的中文名映射。
/// 与 App 侧栏目文案同款约定：数据库里始终是 raw，这里只翻译给人看。
enum MSHazard {

    /// raw → 中文名。未知 raw 原样返回，不编造状态。
    static func statusName(_ raw: String) -> String {
        switch HazardStatus(rawValue: raw) {
        case .open: "未整改"
        case .pendingReview: "待复查"
        case .closed: "已闭环"
        case .overdue: "超期"
        case .major: "重大隐患"
        case nil: raw
        }
    }
}

// MARK: - 时间格式

/// 统一时间格式：`yyyy-MM-dd HH:mm(:ss)`，与烧进水印的时间逐字一致
/// （与 App 侧 `CSFormat` 同源；Verbatim 逐字段拼装，不受系统 locale 影响）。
enum MSFormat {
    static let timestamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    static let minuteTimestamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    static let dayStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// `2026-12-19 10:43:46`
    static func time(_ date: Date) -> String { date.formatted(timestamp) }

    /// `2026-12-19 10:43`
    static func minute(_ date: Date) -> String { date.formatted(minuteTimestamp) }

    /// `2026-12-19`
    static func day(_ date: Date) -> String { date.formatted(dayStyle) }

    /// `00:47`（视频时长）。
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// 文件体积的人话版（导入摘要、验真报告用）。
    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
