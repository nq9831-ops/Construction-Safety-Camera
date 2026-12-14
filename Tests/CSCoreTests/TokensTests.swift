import XCTest
import CoreGraphics
@testable import CSCore

/// 判据来源：docs/ui-design.md §2（颜色 §2.1、字号 §2.2、间距与圆角 §2.3、触控目标 §2.4）。
/// 断言只许与文档对齐，不许放宽成空断言。
final class TokensTests: XCTestCase {

    private let accuracy = 1e-12

    // MARK: - a) 字号阶梯（§2.2）

    func testTypographyHasSevenSteps() {
        XCTAssertEqual(Typography.allCases.count, 7, "§2.2 只定义 7 档字号")
    }

    func testTypographySizesAreNonDecreasingAndSpanTheDocumentScale() {
        let sizes = Typography.allCases.map { Double($0.size) }

        XCTAssertEqual(sizes, [11, 13, 15, 15, 20, 22, 34], "档位顺序与取值取自 §2.2 表格")
        XCTAssertEqual(sizes.first, 11)
        XCTAssertEqual(sizes.last, 34)

        for (previous, next) in zip(sizes, sizes.dropFirst()) {
            XCTAssertLessThanOrEqual(previous, next, "字号阶梯不得倒挂（\(previous) → \(next)）")
        }
    }

    func testBodyAndBodyStrongShareSizeAndDifferByWeight() {
        XCTAssertEqual(
            Double(Typography.body.size),
            Double(Typography.bodyStrong.size),
            accuracy: accuracy,
            "§2.2：body 与 bodyStrong 同为 15，层级靠字重区分"
        )
        XCTAssertEqual(Typography.body.weight, .regular)
        XCTAssertEqual(Typography.bodyStrong.weight, .semibold)
        XCTAssertGreaterThan(
            Typography.bodyStrong.weight,
            Typography.body.weight,
            "同字号必须靠字重拉开层级"
        )
    }

    func testEveryTypographyStepMatchesDocumentSizeAndWeight() {
        let expected: [Typography: (CGFloat, FontWeight)] = [
            .caption: (11, .regular),
            .footnote: (13, .regular),
            .body: (15, .regular),
            .bodyStrong: (15, .semibold),
            .title3: (20, .semibold),
            .title2: (22, .bold),
            .largeTitle: (34, .bold),
        ]
        XCTAssertEqual(expected.count, Typography.allCases.count)

        for step in Typography.allCases {
            guard let want = expected[step] else {
                XCTFail("\(step.rawValue) 不在 §2.2 的 7 档之内")
                continue
            }
            XCTAssertEqual(Double(step.size), Double(want.0), accuracy: accuracy, "\(step.rawValue) 字号")
            XCTAssertEqual(step.weight, want.1, "\(step.rawValue) 字重")
        }
    }

    // MARK: - b) 间距（§2.3，4pt 栅格）

    func testSpacingStepsSitOnFourPointGridAndIncreaseStrictly() {
        let steps = Spacing.allCases

        XCTAssertEqual(steps.map(\.rawValue), [4, 8, 12, 16, 24, 32], "档位取自 §2.3")

        for step in steps {
            XCTAssertEqual(step.rawValue % 4, 0, "\(step) 必须落在 4pt 栅格上")
            XCTAssertEqual(Double(step.points), Double(step.rawValue), accuracy: accuracy)
        }

        for (previous, next) in zip(steps, steps.dropFirst()) {
            XCTAssertLessThan(previous.rawValue, next.rawValue, "间距档位必须严格递增")
        }
    }

    func testPageInsetIsSixteen() {
        XCTAssertEqual(Double(Spacing.pageInset), 16, accuracy: accuracy, "§2.3：页面左右边距固定 16")
    }

    // MARK: - c) 圆角（§2.3）

    func testCornerRadiusSetMatchesDocument() {
        let radii = Set(CornerRadius.allCases.map(\.rawValue))
        XCTAssertEqual(radii, [6, 10, 16], "§2.3：6 小控件 / 10 卡片 / 16 浮层与大图")
        XCTAssertEqual(CornerRadius.small.rawValue, 6)
        XCTAssertEqual(CornerRadius.card.rawValue, 10)
        XCTAssertEqual(CornerRadius.sheet.rawValue, 16)
    }

    // MARK: - d) 触控目标（§2.4）

    func testTouchTargetMetrics() {
        XCTAssertEqual(Double(Metrics.minimumTouchTarget), 44, accuracy: accuracy, "最小 44 × 44 pt")
        XCTAssertEqual(Double(Metrics.primaryButtonMinHeight), 56, accuracy: accuracy, "主操作按钮点击区不小于 56 高")
    }

    // MARK: - e) 颜色（§2.1）

    func testAllSemanticColorsDefinedInBothAppearancesWithValidComponents() {
        XCTAssertEqual(SemanticColor.allCases.count, 8, "§2.1 定义 8 个语义色")

        for token in SemanticColor.allCases {
            for appearance in Appearance.allCases {
                let color = token.color(in: appearance)
                let componentNames = ["red", "green", "blue", "alpha"]
                let components = [color.red, color.green, color.blue, color.alpha]

                for (name, value) in zip(componentNames, components) {
                    XCTAssertGreaterThanOrEqual(value, 0, "\(token.rawValue)/\(appearance.rawValue) 的 \(name) < 0")
                    XCTAssertLessThanOrEqual(value, 1, "\(token.rawValue)/\(appearance.rawValue) 的 \(name) > 1")
                }

                XCTAssertGreaterThan(color.alpha, 0, "\(token.rawValue)/\(appearance.rawValue) 不得全透明")
            }
        }
    }

    func testTranslucentTokensUseSixtyPercentAlpha() {
        // §2.1 写明 @60% 的两个 token：textSecondary、watermarkBG。
        for appearance in Appearance.allCases {
            XCTAssertEqual(
                SemanticColor.textSecondary.color(in: appearance).alpha,
                0.6,
                accuracy: accuracy,
                "textSecondary/\(appearance.rawValue) 应为 @60%"
            )
            XCTAssertEqual(
                SemanticColor.watermarkBG.color(in: appearance).alpha,
                0.6,
                accuracy: accuracy,
                "watermarkBG/\(appearance.rawValue) 应为 @60%"
            )
        }
    }

    func testOpaqueTokensHaveFullAlpha() {
        // 其余 6 个 token 在 §2.1 表格中不带 @ 百分比，即不透明。
        let opaqueTokens: [SemanticColor] = [.bgBase, .bgSurface, .textPrimary, .accent, .danger, .success]

        for appearance in Appearance.allCases {
            for token in opaqueTokens {
                XCTAssertEqual(
                    token.color(in: appearance).alpha,
                    1,
                    accuracy: accuracy,
                    "\(token.rawValue)/\(appearance.rawValue) 应为不透明"
                )
            }
        }
    }

    func testColorValuesMatchDocumentTable() {
        assertColor(.bgBase, .light, 1, 1, 1, 1)
        assertColor(.bgBase, .dark, 0, 0, 0, 1)

        assertColor(.bgSurface, .light, 242 / 255, 242 / 255, 247 / 255, 1)
        assertColor(.bgSurface, .dark, 28 / 255, 28 / 255, 30 / 255, 1)

        assertColor(.textPrimary, .light, 0, 0, 0, 1)
        assertColor(.textPrimary, .dark, 1, 1, 1, 1)

        assertColor(.textSecondary, .light, 60 / 255, 60 / 255, 67 / 255, 0.6)
        assertColor(.textSecondary, .dark, 235 / 255, 235 / 255, 245 / 255, 0.6)

        assertColor(.accent, .light, 0, 102 / 255, 204 / 255, 1)
        assertColor(.accent, .dark, 10 / 255, 132 / 255, 1, 1)

        assertColor(.danger, .light, 215 / 255, 0, 21 / 255, 1)
        assertColor(.danger, .dark, 1, 69 / 255, 58 / 255, 1)

        assertColor(.success, .light, 36 / 255, 138 / 255, 61 / 255, 1)
        assertColor(.success, .dark, 48 / 255, 209 / 255, 88 / 255, 1)

        assertColor(.watermarkBG, .light, 0, 0, 0, 0.6)
        assertColor(.watermarkBG, .dark, 0, 0, 0, 0.6)
    }

    func testCGColorBridgesRGBAComponents() {
        for token in SemanticColor.allCases {
            let color = token.color(in: .dark)
            let cgColor = color.cgColor

            XCTAssertEqual(Double(cgColor.alpha), color.alpha, accuracy: 1e-9, "\(token.rawValue) 的 CGColor alpha")

            let components = cgColor.components ?? []
            XCTAssertEqual(components.count, 4, "\(token.rawValue) 的 CGColor 应为 4 分量 sRGB")
            guard components.count == 4 else { continue }
            XCTAssertEqual(Double(components[0]), color.red, accuracy: 1e-9, "\(token.rawValue) 的 CGColor 红分量")
            XCTAssertEqual(Double(components[1]), color.green, accuracy: 1e-9, "\(token.rawValue) 的 CGColor 绿分量")
            XCTAssertEqual(Double(components[2]), color.blue, accuracy: 1e-9, "\(token.rawValue) 的 CGColor 蓝分量")
        }
    }

    // MARK: - 辅助

    private func assertColor(
        _ token: SemanticColor,
        _ appearance: Appearance,
        _ red: Double,
        _ green: Double,
        _ blue: Double,
        _ alpha: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let color = token.color(in: appearance)
        let label = "\(token.rawValue)/\(appearance.rawValue)"
        XCTAssertEqual(color.red, red, accuracy: accuracy, "\(label) 红分量", file: file, line: line)
        XCTAssertEqual(color.green, green, accuracy: accuracy, "\(label) 绿分量", file: file, line: line)
        XCTAssertEqual(color.blue, blue, accuracy: accuracy, "\(label) 蓝分量", file: file, line: line)
        XCTAssertEqual(color.alpha, alpha, accuracy: accuracy, "\(label) alpha", file: file, line: line)
    }
}
