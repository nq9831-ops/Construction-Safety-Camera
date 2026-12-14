import XCTest
@testable import CSCore

/// `WatermarkFieldCatalog.sanitized` 的回归测试。
///
/// 这个函数是「用户勾了却静默少一行」的唯一防线：`fieldOrder` 按 label 精确匹配，
/// 只要存进去的 label 与清单不一致（改过文案的旧数据、手改的配置），渲染时那一行
/// 就凭空消失，而且不报错。所以边界必须逐条钉住。
final class WatermarkFieldCatalogTests: XCTestCase {

    /// nil = 从未设置 → 必须原样透传，渲染器据此走「全部字段」的默认路径。
    func testNilPassesThrough() {
        XCTAssertNil(WatermarkFieldCatalog.sanitized(nil))
    }

    /// 空数组 = 用户明确一个都不选 → 不能被「补默认值」救回来。
    func testEmptyStaysEmpty() {
        XCTAssertEqual(WatermarkFieldCatalog.sanitized([]), [])
    }

    /// 顺序必须保持：它是版面顺序，不是集合。
    func testOrderIsPreserved() {
        let input = ["检查项", "时间", "拍摄人"]
        XCTAssertEqual(WatermarkFieldCatalog.sanitized(input), input)
    }

    /// 未知 label（例如改过文案的旧配置）要被剔除，而不是留着一个永远匹配不上的键。
    func testUnknownLabelsAreDropped() {
        let input = ["时间", "已经下线的字段", "工程"]
        XCTAssertEqual(WatermarkFieldCatalog.sanitized(input), ["时间", "工程"])
    }

    /// 重复项只保留第一次——否则同一行会被画两遍。
    func testDuplicatesAreCollapsed() {
        let input = ["时间", "工程", "时间"]
        XCTAssertEqual(WatermarkFieldCatalog.sanitized(input), ["时间", "工程"])
    }

    /// 全部非法 → 空数组（与「一个都不选」语义一致，渲染器会原样返回原图）。
    func testAllInvalidBecomesEmpty() {
        XCTAssertEqual(WatermarkFieldCatalog.sanitized(["甲", "乙"]), [])
    }

    /// 清单里的每个 label 都要能通过校验——防止清单自身与校验逻辑走偏。
    func testCatalogLabelsAreSelfConsistent() {
        XCTAssertEqual(
            WatermarkFieldCatalog.sanitized(WatermarkFieldCatalog.labels),
            WatermarkFieldCatalog.labels
        )
    }
}
