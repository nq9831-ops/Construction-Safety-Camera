import XCTest
@testable import CSCore

/// `TimeSync` 偏移存取与换算测试。
final class TimeSyncTests: XCTestCase {
    override func tearDown() {
        TimeSync.resetForTesting()
        super.tearDown()
    }

    func testUncalibratedNowFallsBackToDeviceTime() {
        TimeSync.resetForTesting()
        XCTAssertNil(TimeSync.offset)
        XCTAssertFalse(TimeSync.isCalibrated)
        // 设备时间兜底：与 Date() 差距应在毫秒级。
        let before = Date()
        let now = TimeSync.now()
        let after = Date()
        XCTAssertTrue(now >= before.addingTimeInterval(-1) && now <= after.addingTimeInterval(1))
    }

    func testOffsetShiftsNow() {
        TimeSync.offset = 120
        XCTAssertTrue(TimeSync.isCalibrated)
        let deviceNow = Date()
        let now = TimeSync.now()
        // 可信时间 = 设备 + 120s；断言在 ±1s（代码执行耗时）内。
        XCTAssertEqual(now.timeIntervalSince(deviceNow), 120, accuracy: 1.0)

        TimeSync.offset = -30
        XCTAssertEqual(TimeSync.now().timeIntervalSince(deviceNow), -30, accuracy: 1.0)
    }

    func testStatusTextCoversBothStates() {
        TimeSync.resetForTesting()
        XCTAssertTrue(TimeSync.statusText.contains("未校准"))
        TimeSync.offset = 3.2
        XCTAssertTrue(TimeSync.statusText.contains("已校准"))
        XCTAssertTrue(TimeSync.statusText.contains("快"))
        TimeSync.offset = -2.0
        XCTAssertTrue(TimeSync.statusText.contains("慢"))
    }
}
