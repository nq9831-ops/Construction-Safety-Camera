import XCTest

/// 真机逐屏截图：对照 `docs/design-proposal-v2.html` 七屏验收。
///
/// 用 `-uitest-reset -uitest-seed` 启动，图库里有演示记录可看。
/// 产物取法：
///   xcodebuild test -only-testing:AppUITests/ScreenshotTests -resultBundlePath X.xcresult …
///   xcrun xcresulttool export attachments --path X.xcresult --output-path Y
final class ScreenshotTests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        // 演示数据只在尚不存在时灌入。清空已有数据是破坏性操作，必须显式要求：
        // 调用方设置环境变量 TEST_RUNNER_UITEST_RESET=1 才会带 `-uitest-reset`。
        var arguments = ["-uitest-seed", "-uitest-no-onboarding"]
        if ProcessInfo.processInfo.environment["UITEST_RESET"] == "1" {
            arguments.insert("-uitest-reset", at: 0)
        }
        app.launchArguments = arguments
        app.launch()
        dismissSystemAlerts()
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    // MARK: - 截图

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 真机首次启动会弹相机 / 定位 / 运动权限，逐个点允许（中英文都试）。
    ///
    /// 小屏机型上权限弹窗会叠着出，同一时刻可能有不止一个「允许」按钮，
    /// 所以取第一个匹配，逐个消掉。
    private func dismissSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = ["允许", "Allow", "使用App时允许", "While Using the App", "好", "OK"]
        for _ in 0..<6 {
            var tapped = false
            for label in labels {
                let button = springboard.buttons[label].firstMatch
                if button.waitForExistence(timeout: 1) {
                    button.tap()
                    tapped = true
                }
            }
            if !tapped { break }
        }
    }

    private func tap(_ identifier: String, timeout: TimeInterval = 5) {
        let element = app.buttons[identifier].firstMatch.exists
            ? app.buttons[identifier].firstMatch
            : app.otherElements[identifier].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "找不到 \(identifier)")
        element.tap()
    }

    private func openTab(_ title: String) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "找不到标签 \(title)")
        tab.tap()
    }

    // MARK: - 用例

    /// 七屏主流程：拍照 → 确认 → 图库 → 多选 → 详情 → 相簿 → 搜索 → 设置。
    func testAllScreens() throws {
        // ① 拍照页（竖屏）
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), "拍照页未就绪")
        sleep(3)
        snap("01-camera-portrait")

        // 拍一张 → 确认页
        shutter.tap()
        let save = app.buttons["confirm.save"]
        if save.waitForExistence(timeout: 10) {
            sleep(2)
            snap("03-confirm")
            save.tap()
        } else {
            // 快拍模式或管线异常时跳过确认页，记录一张当前状态即可。
            snap("03-confirm-missing")
        }

        // ⑤ 图库。拍照页按设计隐藏了标签栏，用左上角的「最近一张」入口进图库。
        if app.buttons["camera.openLedger"].waitForExistence(timeout: 5) {
            app.buttons["camera.openLedger"].tap()
        }
        // 等图库页真正出现再截图（切换标签有转场动画）。
        XCTAssertTrue(app.buttons["ledger.select"].waitForExistence(timeout: 10), "图库页未出现")
        sleep(2)
        snap("05-ledger")

        // 多选态
        if app.buttons["ledger.select"].waitForExistence(timeout: 5) {
            tap("ledger.select")
            sleep(1)
            let cell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ledger.cell.'")).firstMatch
            if cell.exists { cell.tap() }
            sleep(1)
            snap("05b-ledger-select")
            if app.buttons["ledger.batch.cancel"].exists { app.buttons["ledger.batch.cancel"].tap() }
        }

        // ⑥ 详情
        let firstCell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ledger.cell.'")).firstMatch
        if firstCell.waitForExistence(timeout: 5) {
            firstCell.tap()
            sleep(3)
            snap("06-detail")
            // 横拖翻页（1× 状态下）
            app.swipeLeft()
            sleep(2)
            snap("06b-detail-next")
            if app.buttons["detail.close"].exists { app.buttons["detail.close"].tap() }
        }

        // 相簿 / 搜索 / 设置
        openTab("相簿")
        sleep(1)
        snap("07-albums")

        openTab("搜索")
        sleep(1)
        snap("08-search")

        openTab("设置")
        sleep(1)
        snap("09-settings")
    }

    /// 横屏拍照页：`-uitest-landscape` 让方向控制器按横持处理（真机无法自动旋转）。
    func testLandscapeCamera() throws {
        app.terminate()
        app.launchArguments = ["-uitest-seed", "-uitest-no-onboarding", "-uitest-landscape"]
        app.launch()
        dismissSystemAlerts()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        sleep(4)
        snap("02-camera-landscape")
    }

    /// 首次运行引导：首次启动出现 → 看完后不再出现 → 设置里可以重放。
    ///
    /// 需要清空数据才能验证「首次」，而清空是破坏性操作，所以只有调用方显式
    /// 设置 `TEST_RUNNER_UITEST_RESET=1` 才执行，否则跳过。
    func testOnboarding() throws {
        guard ProcessInfo.processInfo.environment["UITEST_RESET"] == "1" else {
            throw XCTSkip("需要 TEST_RUNNER_UITEST_RESET=1 才能清空数据验证首次引导")
        }
        app.terminate()
        app.launchArguments = ["-uitest-reset", "-uitest-seed", "-uitest-tab=ledger"]
        app.launch()
        dismissSystemAlerts()

        let next = app.buttons["onboarding.next"].firstMatch
        let finish = app.buttons["onboarding.finish"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), "首次启动应出现使用引导")
        sleep(1)
        snap("10-onboarding")

        // 一页页翻到底。
        var taps = 0
        while next.exists, taps < 8 {
            next.tap()
            taps += 1
            usleep(400_000)
        }
        XCTAssertTrue(finish.waitForExistence(timeout: 5), "翻到最后一页应有「开始使用」")
        snap("10b-onboarding-last")
        finish.tap()
        XCTAssertTrue(next.waitForNonExistence(timeout: 5), "点「开始使用」后引导应消失")
        XCTAssertTrue(app.buttons["ledger.select"].waitForExistence(timeout: 10), "引导结束后应回到图库")

        // 再次启动：不再出现。
        app.terminate()
        app.launchArguments = ["-uitest-seed", "-uitest-tab=ledger"]
        app.launch()
        dismissSystemAlerts()
        XCTAssertTrue(app.buttons["ledger.select"].waitForExistence(timeout: 10), "再次启动应直接进图库")
        XCTAssertFalse(next.exists, "已看过的引导不应再次出现")

        // 设置里的「使用引导」可以重放（在页面最底部的「关于」分组，先滚到底）。
        openTab("设置")
        let replay = app.buttons["settings.onboarding"].firstMatch
        var scrolls = 0
        while !replay.exists, scrolls < 5 {
            app.swipeUp()
            scrolls += 1
        }
        tap("settings.onboarding")
        XCTAssertTrue(next.waitForExistence(timeout: 5), "设置里的「使用引导」应重新打开引导")
        tap("onboarding.skip")
        XCTAssertTrue(next.waitForNonExistence(timeout: 5), "跳过后引导应消失")
        sleep(1)
        snap("10c-onboarding-replay-skipped")
        // 引导是盖在标签页上的：跳过后标签栏应原样回来。
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 5), "跳过引导后应回到原来的标签页")
        XCTAssertTrue(app.tabBars.buttons["设置"].isSelected, "跳过引导后应仍停在设置页")
    }

    /// 详情页翻页回归。
    ///
    /// 回归的是一次真实缺陷：页面内容上的单指拖动手势会抢在分页滚动之前接管每一次
    /// 拖动，结果所有照片都翻不了页。这里逐条守住设计稿的手势规格：
    /// ④ 1× 横滑翻页且计数跟随；③ 放大后横滑不翻页；⑤ 下拉关闭可用；
    /// 外加一条——拖底部信息面板的把手不会带动整页。
    func testDetailPaging() throws {
        app.terminate()
        app.launchArguments = ["-uitest-seed", "-uitest-no-onboarding", "-uitest-tab=ledger"]
        app.launch()
        dismissSystemAlerts()

        let counter = app.staticTexts["detail.counter"].firstMatch
        let image = app.otherElements["detail.image"].firstMatch

        func openDetail() {
            let firstCell = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'ledger.cell.'")).firstMatch
            XCTAssertTrue(firstCell.waitForExistence(timeout: 10), "图库网格未出现")
            firstCell.tap()
            XCTAssertTrue(app.buttons["detail.close"].waitForExistence(timeout: 10), "详情页未出现")
            XCTAssertTrue(counter.waitForExistence(timeout: 5), "详情页没有计数")
            sleep(3)
        }

        /// 在图片区域横向拖动：从一侧拖到另一侧（落在图片内，避开顶栏与底部面板）。
        func horizontalDrag(toLeft: Bool) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: toLeft ? 0.85 : 0.15, dy: 0.30))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: toLeft ? 0.15 : 0.85, dy: 0.30))
            start.press(forDuration: 0.05, thenDragTo: end)
        }

        /// 横滑后等计数变成 `prefix` 开头（如 `"2 /"`）。
        /// 详情页刚弹出时的第一次滑动偶尔会被转场吞掉，所以最多补滑两次再下结论。
        func swipeExpectingPage(prefix: String, toLeft: Bool, file: StaticString = #filePath, line: UInt = #line) {
            for attempt in 0..<3 {
                if attempt.isMultiple(of: 2) {
                    if toLeft { app.swipeLeft() } else { app.swipeRight() }
                } else {
                    horizontalDrag(toLeft: toLeft)
                }
                let expectation = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label BEGINSWITH %@", prefix), object: counter
                )
                if XCTWaiter().wait(for: [expectation], timeout: 3) == .completed { return }
            }
            XCTFail(
                "横滑后计数没有变成「\(prefix)…」，实际是「\(counter.exists ? counter.label : "无")」",
                file: file, line: line
            )
        }

        // ④ 1× 横滑翻页，计数跟随。
        openDetail()
        let parts = counter.label.split(separator: "/")
        XCTAssertEqual(parts.count, 2, "计数格式应为「当前 / 总数」，实际是「\(counter.label)」")
        let total = Int(parts.last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(total, 2, "演示数据至少两条才能验证翻页")
        swipeExpectingPage(prefix: "2 /", toLeft: true)
        snap("06b-detail-next")
        swipeExpectingPage(prefix: "1 /", toLeft: false)

        // 拖信息面板的把手：面板自己的手势，不应带动整页，也不应关闭详情。
        let handle = app.descendants(matching: .any).matching(identifier: "detail.infoPanel").firstMatch
        if handle.waitForExistence(timeout: 5) {
            let origin = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            origin.press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: 60)))
            sleep(2)
            XCTAssertTrue(app.buttons["detail.close"].exists, "拖面板把手不应关闭详情页")
            XCTAssertEqual(counter.label, "1 / \(total)", "拖面板把手不应翻页")
            XCTAssertEqual(image.frame.minY, 0, accuracy: 1, "拖面板把手不应带动整页")
        }

        // ⑤ 下拉关闭。
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        top.press(forDuration: 0.1, thenDragTo: bottom)
        XCTAssertTrue(app.buttons["detail.close"].waitForNonExistence(timeout: 5), "下拉没有关闭详情页")

        // ③ 放大后横滑不翻页；回到 1× 后恢复翻页。
        openDetail()
        image.doubleTap()
        sleep(1)
        app.swipeLeft()
        horizontalDrag(toLeft: true)
        sleep(2)
        XCTAssertEqual(counter.label, "1 / \(total)", "放大后横滑不应翻页")
        image.doubleTap()
        sleep(1)
        swipeExpectingPage(prefix: "2 /", toLeft: true)
    }

    /// 设置页「云备份」分组回归：滚到底可见；点「存储位置」弹出系统文件夹选择器，
    /// 取消后回到设置页。真正连接文件夹是用户在真机上的手动验收项，用例不代替。
    func testCloudBackupSection() throws {
        app.terminate()
        app.launchArguments = ["-uitest-seed", "-uitest-no-onboarding", "-uitest-tab=settings"]
        app.launch()
        dismissSystemAlerts()

        let location = app.buttons["settings.backup.location"].firstMatch
        var scrolls = 0
        while !location.exists, scrolls < 6 {
            app.swipeUp()
            scrolls += 1
        }
        XCTAssertTrue(location.waitForExistence(timeout: 5), "云备份分组未出现（滚动 \(scrolls) 次）")
        sleep(1)
        snap("11-cloud-backup")

        location.tap()
        // 系统文件选择器：中文环境按钮是「取消」，英文是 Cancel；任一出现即算弹出。
        var cancel = app.buttons["取消"].firstMatch.exists
            ? app.buttons["取消"].firstMatch
            : app.buttons["Cancel"].firstMatch
        if !cancel.waitForExistence(timeout: 10) {
            // 未登录 iCloud 的模拟器上选择器可能先弹系统提示，消掉再找一次。
            dismissSystemAlerts()
            cancel = app.buttons["取消"].firstMatch.exists
                ? app.buttons["取消"].firstMatch
                : app.buttons["Cancel"].firstMatch
        }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "点「存储位置」应弹出系统文件夹选择器")
        sleep(1)
        snap("11b-cloud-backup-picker")
        cancel.tap()
        XCTAssertTrue(location.waitForExistence(timeout: 5), "取消选择后应回到设置页")
    }
}
