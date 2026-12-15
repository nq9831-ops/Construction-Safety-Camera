import XCTest

@testable import CSCore

/// 内置水印模板的契约。
///
/// 这些断言的意义：模板是「一键填好样式与字段」的纯数据，它必须
/// 真的改到版式上，而不是只改了个名字。
final class WatermarkTemplateTests: XCTestCase {

    func testBuiltInTemplatesAreNotEmptyAndHaveUniqueIds() {
        let templates = WatermarkTemplate.builtIn
        XCTAssertFalse(templates.isEmpty)
        XCTAssertEqual(
            Set(templates.map(\.id)).count,
            templates.count,
            "模板 id 必须唯一，否则选择面板会认错项"
        )
    }

    /// 每个内置模板的字段顺序都必须落在已知 label 里。
    /// 拼错一个字，运行时会被静默过滤掉——用户只会觉得「模板少了一行」。
    func testFieldOrdersOnlyUseKnownLabels() {
        let known = Set(WatermarkFieldCatalog.labels)
        for template in WatermarkTemplate.builtIn {
            guard let order = template.fieldOrder else { continue }
            for label in order {
                XCTAssertTrue(
                    known.contains(label),
                    "模板「\(template.name)」用了未知字段「\(label)」"
                )
            }
        }
    }

    /// 套用模板必须真的改到版式：样式与字段顺序都要落下去。
    func testApplyingTemplateChangesStyleAndFieldOrder() {
        let template = WatermarkTemplate(
            id: "test",
            name: "测试",
            summary: "",
            style: WatermarkStyle(
                fontScale: 1.7,
                textColorHex: "#FFCC00",
                backdropOpacity: 0.9,
                extraLines: ["自定义一行"],
                position: .top
            ),
            fieldOrder: ["时间", "检查项"]
        )

        let applied = template.applied(to: WatermarkLayout())

        XCTAssertEqual(applied.fontScale, 1.7, accuracy: 0.001)
        XCTAssertEqual(applied.textColorHex, "#FFCC00")
        XCTAssertEqual(applied.backdropOpacity, 0.9, accuracy: 0.001)
        XCTAssertEqual(applied.extraLines, ["自定义一行"])
        XCTAssertEqual(applied.position, .top)
        XCTAssertEqual(applied.fieldOrder, ["时间", "检查项"])
    }

    /// `fieldOrder` 为 nil 的模板（标准/取证强化/顶部条）必须把顺序清空，
    /// 让它退回「全字段默认顺序」——而不是保留上一个模板留下的顺序。
    func testNilFieldOrderClearsPreviousOrder() {
        let template = WatermarkTemplate(
            id: "test", name: "测试", summary: "",
            style: WatermarkStyle(), fieldOrder: nil
        )
        let applied = template.applied(to: WatermarkLayout(fieldOrder: ["时间"]))
        XCTAssertNil(applied.fieldOrder)
    }

    func testLookupById() {
        XCTAssertNotNil(WatermarkTemplate.template(id: "standard"))
        XCTAssertNil(WatermarkTemplate.template(id: "不存在的模板"))
    }
}
