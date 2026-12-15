import XCTest
@testable import CSCore

/// 「批量重烧水印」的字段组装测试。
///
/// 重烧必须在**像素层**重建水印，而渲染器只吃 `[WatermarkField]`——
/// 它不知道台账。所以字段怎么从 `Capture` 还原，是这条链路唯一的判断点：
/// 还原错了，重烧出来的图与台账就对不上，而且不可逆。
final class CaptureFieldBuilderTests: XCTestCase {

    /// 栏目 id → 中文名。真实映射由 App 层注入（`BuiltInCategory.displayName`），
    /// `CSCore` 不持有本地化文案，这里用最小替身验证「注入被用上了」。
    private let categoryName: (String) -> String = { raw in
        raw == BuiltInCategory.hazard.rawValue ? "隐患记录" : raw
    }

    private func makeCapture(
        itemName: String = "临边防护缺失",
        categoryId: String = BuiltInCategory.hazard.rawValue,
        projectName: String = "工地A",
        siteName: String = "2#楼东侧",
        lat: Double = 31.23,
        lng: Double = 121.47,
        address: String? = "上海市浦东新区"
    ) -> Capture {
        Capture(
            categoryId: categoryId,
            itemName: itemName,
            projectNameSnapshot: projectName,
            siteNameSnapshot: siteName,
            capturedAt: Date(timeIntervalSince1970: 1_765_000_000),
            lat: lat,
            lng: lng,
            addressCache: address
        )
    }

    private func build(
        _ capture: Capture,
        inspector: String = "张三",
        order: [String]? = nil
    ) -> [WatermarkField] {
        CaptureFieldBuilder.fields(
            for: capture,
            inspectorName: inspector,
            fieldOrder: order,
            categoryName: categoryName
        )
    }

    private func values(_ fields: [WatermarkField]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.label, $0.value) })
    }

    func testAllFieldsAreRebuiltFromCapture() {
        let map = values(build(makeCapture()))

        XCTAssertEqual(map["工程"], "工地A")
        XCTAssertEqual(map["地点"], "2#楼东侧")
        XCTAssertEqual(map["栏目"], "隐患记录", "落库是 rawValue，烧进图里的必须是显示名")
        XCTAssertEqual(map["检查项"], "临边防护缺失")
        XCTAssertEqual(map["拍摄人"], "张三")
        XCTAssertEqual(map["位置"], "上海市浦东新区", "有地址就用地址")
        XCTAssertNotNil(map["时间"])
    }

    /// 拍摄人为空时不能烧出一行「」——用降级文案，与原图一致。
    func testBlankInspectorFallsBackToPlaceholder() {
        let map = values(build(makeCapture(), inspector: "  "))
        XCTAssertEqual(map["拍摄人"], "未填写拍摄人")
    }

    /// 坐标 0,0 是「没有定位」的占位值，不能烧成 `0.00000, 0.00000`。
    func testMissingLocationDoesNotBurnZeroCoordinates() {
        let capture = makeCapture(lat: 0, lng: 0, address: nil)
        let map = values(build(capture))
        XCTAssertEqual(map["位置"], "定位不可用")
        XCTAssertFalse((map["位置"] ?? "").contains("0.00000"))
    }

    /// 有坐标没地址时显示坐标，保留 5 位小数（与拍摄时一致）。
    func testCoordinatesUsedWhenAddressMissing() {
        let capture = makeCapture(lat: 31.23456, lng: 121.47001, address: nil)
        let map = values(build(capture))
        XCTAssertEqual(map["位置"], "31.23456, 121.47001")
    }

    /// 用户选过字段时，只重建他选的那些、并保持他的顺序。
    func testFieldOrderIsRespected() {
        let fields = build(makeCapture(), order: ["时间", "检查项"])
        XCTAssertEqual(fields.map(\.label), ["时间", "检查项"])
    }

    /// 未知 label 被忽略，且不产生空行。
    func testUnknownKeysAreIgnored() {
        let fields = build(makeCapture(), order: ["不存在的字段", "工程"])
        XCTAssertEqual(fields.map(\.label), ["工程"])
    }

    // MARK: - 新增字段（海拔 / 方位角 / 天气）

    /// 没有数据时这三个字段必须产出空值——水印层会把空值过滤掉，
    /// 这样「断网/没有罗盘」的表现就是那一行不存在，而不是「未获取」。
    func testNewFieldsAreEmptyWhenDataMissing() {
        let map = values(build(makeCapture()))
        XCTAssertEqual(map["海拔"], "")
        XCTAssertEqual(map["方位角"], "")
        XCTAssertEqual(map["天气"], "")
    }

    func testAltitudeTextFormatting() {
        XCTAssertEqual(CaptureFieldBuilder.altitudeText(1234.4), "1234 米")
        XCTAssertEqual(CaptureFieldBuilder.altitudeText(nil), "")
        XCTAssertEqual(CaptureFieldBuilder.altitudeText(.nan), "")
    }

    /// 方位角是「八方位 + 度数」，0° 必须归到「北」而不是「东北」。
    func testHeadingTextFormatting() {
        XCTAssertEqual(CaptureFieldBuilder.headingText(0), "北 0°")
        XCTAssertEqual(CaptureFieldBuilder.headingText(90), "东 90°")
        XCTAssertEqual(CaptureFieldBuilder.headingText(180), "南 180°")
        XCTAssertEqual(CaptureFieldBuilder.headingText(270), "西 270°")
        // 越界值要归一化，不能崩也不能返回空。
        XCTAssertEqual(CaptureFieldBuilder.headingText(450), "东 90°")
        XCTAssertEqual(CaptureFieldBuilder.headingText(nil), "")
    }
}
