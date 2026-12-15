import XCTest
@testable import CSCore

/// `MapLink.tileXY`（Slippy map 瓦片号）换算测试。
final class MapTileTests: XCTestCase {

    func testKnownPoints() {
        // 原点：lat 0 / lng 0 在任何 zoom 都是瓦片 (n/2, n/2)。z=0 → (0,0)。
        let origin = MapLink.tileXY(lat: 0, lng: 0, zoom: 0)
        XCTAssertEqual(origin?.x, 0)
        XCTAssertEqual(origin?.y, 0)
        // 巴黎 (48.8566, 2.3522) 在 z=2 是 (2,1)——OSM 文档引用过的经典例子。
        let paris = MapLink.tileXY(lat: 48.8566, lng: 2.3522, zoom: 2)
        XCTAssertEqual(paris?.x, 2)
        XCTAssertEqual(paris?.y, 1)
        // 南半球与西半球：悉尼 (−33.87, 151.21) z=2 → x=3, y=2。
        let sydney = MapLink.tileXY(lat: -33.87, lng: 151.21, zoom: 2)
        XCTAssertEqual(sydney?.x, 3)
        XCTAssertEqual(sydney?.y, 2)
    }

    func testRejectsInvalidCoordinates() {
        XCTAssertNil(MapLink.tileXY(lat: .nan, lng: 0, zoom: 16))
        XCTAssertNil(MapLink.tileXY(lat: 0, lng: .infinity, zoom: 16))
        XCTAssertNil(MapLink.tileXY(lat: 91, lng: 0, zoom: 16))
        XCTAssertNil(MapLink.tileXY(lat: 0, lng: 181, zoom: 16))
        XCTAssertNil(MapLink.tileXY(lat: 0, lng: 0, zoom: -1))
        XCTAssertNil(MapLink.tileXY(lat: 0, lng: 0, zoom: 20))
        // 纬度超出墨卡托范围（>85.05°）按非法处理。
        XCTAssertNil(MapLink.tileXY(lat: 89, lng: 0, zoom: 16))
        XCTAssertNil(MapLink.tileXY(lat: -89, lng: 0, zoom: 16))
    }

    func testResultsStayInRange() {
        for zoom in 0...19 {
            let n = Int(pow(2.0, Double(zoom)))
            for (lat, lng) in [(85.0, 179.0), (-85.0, -179.0), (0.0, 0.0)] {
                guard let (x, y) = MapLink.tileXY(lat: lat, lng: lng, zoom: zoom) else {
                    continue
                }
                XCTAssertTrue(x >= 0 && x < n, "x=\(x) 出界 zoom=\(zoom)")
                XCTAssertTrue(y >= 0 && y < n, "y=\(y) 出界 zoom=\(zoom)")
            }
        }
    }
}
