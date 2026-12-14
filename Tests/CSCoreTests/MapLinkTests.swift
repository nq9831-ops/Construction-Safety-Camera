import XCTest
@testable import CSCore

/// 地图链接构造的纯逻辑测试：不触碰 CoreGraphics / 水印 / 设计令牌。
final class MapLinkTests: XCTestCase {

    // MARK: - 正常路径

    func testBuildsMapsSchemeURLLongAndLat() throws {
        let url = try XCTUnwrap(MapLink.url(lat: 31.23, lng: 121.47, label: "2#楼东侧 开挖"))

        XCTAssertEqual(url.scheme, "maps")
        XCTAssertEqual(url.host, nil)
        let absolute = url.absoluteString
        XCTAssertTrue(absolute.hasPrefix("maps://?"), "实际：\(absolute)")
        XCTAssertTrue(absolute.contains("ll=31.23,121.47"), "实际：\(absolute)")
        XCTAssertTrue(absolute.contains("&q="), "实际：\(absolute)")
    }

    func testQueryCarriesExactlyTheExpectedKeys() throws {
        let url = try XCTUnwrap(MapLink.url(lat: -33.9, lng: 151.2, label: "基坑支护"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        XCTAssertEqual(items.map(\.name), ["ll", "q"], "只允许 ll 与 q 两个键")
        XCTAssertEqual(items.first(where: { $0.name == "ll" })?.value, "-33.9,151.2")
        XCTAssertEqual(items.first(where: { $0.name == "q" })?.value, "基坑支护")
    }

    // MARK: - 边界值必须可用

    func testAcceptsCoordinateBoundaries() throws {
        let corners: [(Double, Double)] = [
            (90, 180), (90, -180), (-90, 180), (-90, -180),
            (90, 0), (-90, 0), (0, 180), (0, -180), (0, 0),
        ]
        for (lat, lng) in corners {
            let url = MapLink.url(lat: lat, lng: lng, label: "边界")
            XCTAssertNotNil(url, "边界坐标 (\(lat), \(lng)) 必须返回 URL")
            XCTAssertTrue(url?.absoluteString.contains("ll=\(lat),\(lng)") == true,
                          "边界坐标 (\(lat), \(lng)) 应原样进入 query，实际：\(String(describing: url?.absoluteString))")
        }
    }

    // MARK: - 非法坐标

    func testRejectsOutOfRangeCoordinates() {
        XCTAssertNil(MapLink.url(lat: 90.000_1, lng: 0, label: "纬度越界"))
        XCTAssertNil(MapLink.url(lat: -90.000_1, lng: 0, label: "纬度越界"))
        XCTAssertNil(MapLink.url(lat: 0, lng: 180.000_1, label: "经度越界"))
        XCTAssertNil(MapLink.url(lat: 0, lng: -180.000_1, label: "经度越界"))
        XCTAssertNil(MapLink.url(lat: 95, lng: 200, label: "双越界"))
    }

    func testRejectsNonFiniteCoordinates() {
        XCTAssertNil(MapLink.url(lat: .nan, lng: 0, label: "NaN 纬度"))
        XCTAssertNil(MapLink.url(lat: 0, lng: .nan, label: "NaN 经度"))
        XCTAssertNil(MapLink.url(lat: .infinity, lng: 0, label: "无穷纬度"))
        XCTAssertNil(MapLink.url(lat: -.infinity, lng: 0, label: "负无穷纬度"))
        XCTAssertNil(MapLink.url(lat: 0, lng: .infinity, label: "无穷经度"))
        XCTAssertNil(MapLink.url(lat: .signalingNaN, lng: .signalingNaN, label: "signaling NaN"))
    }

    // MARK: - label 百分号编码

    func testEncodesReservedCharactersInLabel() throws {
        let labels = [
            "2#楼&ll=0,0",          // 试图注入第二个 ll
            "路段&q=覆盖",           // 试图注入第二个 q
            "A+B=C?D/E",            // 全部 query 保留字符
            "围挡 缺失",             // 空格
        ]
        for label in labels {
            let url = try XCTUnwrap(MapLink.url(lat: 30, lng: 120, label: label))
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.map(\.name), ["ll", "q"], "label「\(label)」不得新增 query 键")
            XCTAssertEqual(items.first(where: { $0.name == "q" })?.value, label,
                           "label「\(label)」解码后必须与原文一致")
        }
    }

    func testEncodedLabelHasNoRawReservedCharacters() throws {
        let url = try XCTUnwrap(MapLink.url(lat: 30, lng: 120, label: "2#楼 东侧&A=1"))
        // query 段（`&q=` 之后）不得残留未编码的保留字符
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        let encodedLabel = try XCTUnwrap(query.components(separatedBy: "&q=").last)
        for forbidden in ["#", " ", "&", "=", "?", "+"] {
            XCTAssertFalse(encodedLabel.contains(Character(forbidden)),
                           "`\(forbidden)` 应被编码，实际：\(encodedLabel)")
        }
        XCTAssertTrue(encodedLabel.contains("%23"), "实际：\(encodedLabel)")
        XCTAssertTrue(encodedLabel.contains("%20"), "实际：\(encodedLabel)")
    }

    func testEmptyLabelStillProducesURL() throws {
        let url = try XCTUnwrap(MapLink.url(lat: 30, lng: 120, label: ""))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first(where: { $0.name == "q" })?.value, "")
    }

    // MARK: - ExportFormat 骨架

    func testExportFormatHasExactlyTwoCases() {
        XCTAssertEqual(ExportFormat.allCases, [.image, .pdf])
        XCTAssertEqual(ExportFormat.image.rawValue, "image")
        XCTAssertEqual(ExportFormat.pdf.rawValue, "pdf")
    }
}
