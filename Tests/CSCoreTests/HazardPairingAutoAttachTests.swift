import XCTest
import SwiftData
@testable import CSCore

/// 深链补拍后的自动挂接判定（`HazardPairing.canAutoAttach`）。
///
/// 语义：只有「整改后栏目 + 拍摄不早于隐患签发 + 不在回收站 + 未挂到任何隐患」
/// 的影像才允许自动进 `hazard.afterCaptures`——把误挂风险挡在判定层而不是 UI 层。
final class HazardPairingAutoAttachTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    private func makeHazard(createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Hazard {
        Hazard(number: "安字第 241219-01 号", content: "临边防护缺失", createdAt: createdAt)
    }

    private func makeCapture(
        categoryId: String = BuiltInCategory.rectifyAfter.rawValue,
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_003_600)
    ) -> Capture {
        Capture(
            categoryId: categoryId,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08
        )
    }

    /// 整改后栏目、时间在签发之后 → 允许自动挂接。
    func testRectifyAfterCaptureQualifies() {
        XCTAssertTrue(HazardPairing.canAutoAttach(capture: makeCapture(), to: makeHazard()))
    }

    /// 非「整改后」栏目一律不自动挂（整改前/巡检照都不算整改证据）。
    func testNonRectifyAfterCategoryRejected() {
        let capture = makeCapture(categoryId: BuiltInCategory.hazard.rawValue)
        XCTAssertFalse(HazardPairing.canAutoAttach(capture: capture, to: makeHazard()))
    }

    /// 早于隐患签发的拍摄不可能是整改证据。
    func testCaptureEarlierThanIssueRejected() {
        let early = makeCapture(capturedAt: Date(timeIntervalSince1970: 1_600_000_000))
        XCTAssertFalse(HazardPairing.canAutoAttach(capture: early, to: makeHazard()))
    }

    /// 已挂到其他隐患的拍摄不能被抢。
    func testAlreadyAttachedToOtherHazardRejected() {
        let hazard = makeHazard()
        let other = Hazard(number: "安字第 241219-02 号", content: "其它隐患")
        let capture = makeCapture()
        capture.hazardAfter = other
        XCTAssertFalse(HazardPairing.canAutoAttach(capture: capture, to: hazard))
    }

    /// 已挂到本单的再判定为 false（幂等，不重复赋值）。
    func testAlreadyAttachedToSameHazardRejectedAsNoop() {
        let hazard = makeHazard()
        let capture = makeCapture()
        capture.hazardAfter = hazard
        XCTAssertFalse(HazardPairing.canAutoAttach(capture: capture, to: hazard))
    }

    /// 回收站里的拍摄不再自动挂接。
    func testTrashedCaptureRejected() {
        let capture = makeCapture()
        capture.deletedAt = Date()
        XCTAssertFalse(HazardPairing.canAutoAttach(capture: capture, to: makeHazard()))
    }
}
