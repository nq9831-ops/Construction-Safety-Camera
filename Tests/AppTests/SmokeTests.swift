import XCTest
@testable import ConstructionSafetyCamera

/// App 层单元测试的冒烟用例：确认宿主 App 模块可被加载、`@testable` 导入可用。
final class SmokeTests: XCTestCase {
    func testLaunchFlagsOutsideAutomation() {
        XCTAssertFalse(LaunchFlags.isUITest)
        XCTAssertNil(LaunchFlags.initialTab)
    }
}
