import Foundation

/// 启动参数开关。全部只在 UI 自动化（XCUITest）下使用，正常启动一律为 false。
enum LaunchFlags {
    /// 是否处在 UI 自动化运行中（任何 `-uitest-` 前缀的启动参数）。
    ///
    /// XCUITest 每次点击前都会等界面「静止」；循环动画（快门呼吸环、录像红点）和
    /// 每秒刷新的水印时间会让界面永远静不下来，自动化就会一直等。所以自动化运行时
    /// 关掉这两类持续变化，界面才可被驱动。
    static let isUITest = CommandLine.arguments.contains { $0.hasPrefix("-uitest-") }

    /// 启动后直接停在哪个标签页（`-uitest-tab=ledger` 等），未指定时是拍照页。
    ///
    /// 用来自动化逐屏截图：没有 UI 自动化通道时（比如手机只连了 Wi-Fi，
    /// XCUITest 起不来），也能用启动参数直接拉起某一页再截图。
    static let initialTab: String? = CommandLine.arguments
        .first { $0.hasPrefix("-uitest-tab=") }
        .map { String($0.dropFirst("-uitest-tab=".count)) }

    /// 跳过首次引导（`-uitest-no-onboarding`）。
    ///
    /// 存量档案升级后 `hasSeenOnboarding` 也是默认 false——引导会盖住全部界面。
    /// UI 自动化要驱动的是标签页，不是引导页，所以自动化运行一律跳过。
    static let skipOnboarding = CommandLine.arguments.contains("-uitest-no-onboarding")
}
