import Foundation

/// 从一条 `Capture` 还原出烧录水印所需的字段。
///
/// 只给「批量重烧水印」用：原图完整保留（`Photos/original/*.enc`），
/// `WatermarkRenderer.render` 又是纯函数，所以存量照片可以重新合成一遍。
///
/// **这条路径必须诚实**：重烧用的是**当前**的拍摄人名与当前的时间格式，
/// 与最初烧进去的那一版可能不同；它不会改写任何快照字段，但像素会变。
/// 调用方必须在 `AuditLog` 里记下「重烧过」，否则「水印即事实」这条就破了。
public enum CaptureFieldBuilder {

    /// 组装字段。
    ///
    /// - Parameters:
    ///   - capture: 源记录，只读快照字段（永不改写的那些）。
    ///   - inspectorName: 当前拍摄人名。为空时降级为「未填写拍摄人」。
    ///   - fieldOrder: 用户选定的字段与顺序；`nil` 表示全部按默认顺序。
    ///   - categoryName: 栏目 id 到显示名的映射。默认原样返回——
    ///     中文名属于本地化表现，由 App 层注入（见 `CategoryPicker` 的扩展）。
    public static func fields(
        for capture: Capture,
        inspectorName: String,
        fieldOrder: [String]?,
        categoryName: (String) -> String = { $0 }
    ) -> [WatermarkField] {
        let all = allFields(for: capture, inspectorName: inspectorName, categoryName: categoryName)
        guard let fieldOrder else { return all }

        let byLabel = Dictionary(all.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        return fieldOrder.compactMap { byLabel[$0] }
    }

    /// 全部字段（未筛选、未排序）。
    static func allFields(
        for capture: Capture,
        inspectorName: String,
        categoryName: (String) -> String = { $0 }
    ) -> [WatermarkField] {
        let trimmedInspector = inspectorName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = (capture.addressCache ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return [
            WatermarkField(
                label: "时间",
                value: capture.capturedAt.formatted(
                    Date.VerbatimFormatStyle(
                        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                        timeZone: .current,
                        calendar: Calendar(identifier: .gregorian)
                    )
                )
            ),
            WatermarkField(
                label: "工程",
                value: capture.projectNameSnapshot.isEmpty ? "未命名工程" : capture.projectNameSnapshot
            ),
            WatermarkField(
                label: "地点",
                value: capture.siteNameSnapshot.isEmpty ? "未选择地点" : capture.siteNameSnapshot
            ),
            WatermarkField(label: "位置", value: locationText(for: capture, address: trimmedAddress)),
            WatermarkField(
                label: "栏目",
                value: categoryName(capture.categoryId)
            ),
            WatermarkField(label: "检查项", value: capture.itemName),
            WatermarkField(
                label: "拍摄人",
                value: trimmedInspector.isEmpty ? "未填写拍摄人" : trimmedInspector
            ),
            WatermarkField(label: "海拔", value: Self.altitudeText(capture.altitude)),
            WatermarkField(label: "方位角", value: Self.headingText(capture.heading)),
            WatermarkField(label: "天气", value: capture.weatherText ?? ""),
        ]
    }

    // MARK: - 新字段的格式化（两处产生点共用）

    /// 海拔文案。`nil` → 空串（水印层会过滤掉空值，达到「没数据就不显示」）。
    public static func altitudeText(_ meters: Double?) -> String {
        guard let meters, meters.isFinite else { return "" }
        return String(format: "%.0f 米", meters)
    }

    /// 方位角文案：度数 + 八方位。`nil` → 空串。
    ///
    /// 只留度数不好读（「137°」是什么方向？），只留方位又丢精度，
    /// 所以两个都给，取证时既能看到朝向也能复算。
    public static func headingText(_ degrees: Double?) -> String {
        guard let degrees, degrees.isFinite else { return "" }
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        let names = ["北", "东北", "东", "东南", "南", "西南", "西", "西北"]
        // 每个方位覆盖 45°，加 22.5° 偏移后取整即为最近方位。
        let index = Int(((normalized + 22.5) / 45).rounded(.down)) % 8
        return String(format: "%@ %.0f°", names[index], normalized)
    }

    /// 位置文案：地址优先，其次坐标，最后如实说明拿不到。
    ///
    /// `0,0` 是「没有定位」的占位值，不是真实拍摄点——烧成 `0.00000, 0.00000`
    /// 会让取证人以为那就是现场坐标。
    static func locationText(for capture: Capture, address: String) -> String {
        if !address.isEmpty { return address }
        let hasCoordinate = abs(capture.lat) > 0.0001 || abs(capture.lng) > 0.0001
        if hasCoordinate {
            // 定位精度（米）是「位置可信度」的一部分：同样一组坐标，±5m 与 ±50m
            // 的取证价值不同。精度只在坐标分支给出（地址本身就是模糊描述）；
            // 未记录时如实只给坐标，不编造。
            if let a = capture.locationAccuracy, a.isFinite, a > 0 {
                return String(format: "%.5f, %.5f ±%.0fm", capture.lat, capture.lng, a)
            }
            return String(format: "%.5f, %.5f", capture.lat, capture.lng)
        }
        return "定位不可用"
    }
}
