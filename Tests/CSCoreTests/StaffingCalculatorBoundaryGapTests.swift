import XCTest
@testable import CSCore

/// 合规计算器关键档位边界的补缺用例（既有 `StaffingCalculatorTests` 已覆盖主档位，
/// 这里只补未覆盖的进阶档距、分包 1% 上限、四判据组合与空输入不编造）。
final class StaffingCalculatorBoundaryGapTests: XCTestCase {

    // MARK: - 项目专职（面积 / 合同价）进阶档距

    /// 新办法面积档：>5万㎡ 后每 5万㎡ 向上取整加 1，跨多个档距逐一核对。
    func testArea2025MultipleProgressionBands() {
        XCTAssertEqual(StaffingCalculator.officersByArea(0, standard: .rule2025No3), 1, "0㎡ 落在 <1万档")
        XCTAssertEqual(StaffingCalculator.officersByArea(9_999.99, standard: .rule2025No3), 1)
        XCTAssertEqual(StaffingCalculator.officersByArea(10_000.01, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.officersByArea(50_000, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.officersByArea(50_001, standard: .rule2025No3), 4, "超过部分不足 5万按 5万计")
        XCTAssertEqual(StaffingCalculator.officersByArea(100_000, standard: .rule2025No3), 4)
        XCTAssertEqual(StaffingCalculator.officersByArea(100_001, standard: .rule2025No3), 5)
        XCTAssertEqual(StaffingCalculator.officersByArea(150_000, standard: .rule2025No3), 5)
        XCTAssertEqual(StaffingCalculator.officersByArea(150_001, standard: .rule2025No3), 6)
        XCTAssertEqual(StaffingCalculator.officersByArea(200_000, standard: .rule2025No3), 6)
        XCTAssertEqual(StaffingCalculator.officersByArea(200_001, standard: .rule2025No3), 7)
    }

    /// 新办法合同价档：>2亿 后每 2亿 向上取整加 1，跨多个档距逐一核对。
    func testPrice2025MultipleProgressionBands() {
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(0, standard: .rule2025No3), 1)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(49_999_999.99, standard: .rule2025No3), 1)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(50_000_000.01, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(200_000_000, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(200_000_001, standard: .rule2025No3), 4)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_000, standard: .rule2025No3), 4)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_001, standard: .rule2025No3), 5)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(600_000_000, standard: .rule2025No3), 5)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(600_000_001, standard: .rule2025No3), 6)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(800_000_000, standard: .rule2025No3), 6)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(800_000_001, standard: .rule2025No3), 7)
    }

    /// 旧办法两口径在进阶区间保持封顶 3 人（无加配递增）。
    func testLegacy2008CapsAtThree() {
        XCTAssertEqual(StaffingCalculator.officersByArea(150_000, standard: .rule2008No91), 3)
        XCTAssertEqual(StaffingCalculator.officersByArea(999_999, standard: .rule2008No91), 3)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_000, standard: .rule2008No91), 3)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(999_999_999, standard: .rule2008No91), 3)
    }

    // MARK: - 分包专职（1% 上限边界）

    /// 分包档位：<50 人 1 名 / 50–199 人 2 名 / ≥200 人 max(3, 1% 向上取整)。
    func testSubcontractorBracketsAndOnePercentCeiling() {
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 1), 1)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 49), 1)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 50), 2)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 199), 2)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 200), 3, "200 人起进 ≥3 名档")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 201), 3, "1% = 2.01 向上取整 3，与 3 取大")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 299), 3)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 300), 3, "恰好 1% = 3")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 301), 4, "301 人：1% 非整向上取整 4")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 400), 4)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 401), 5)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 1_000), 10)

        // 与合规计算器入口口径一致。
        for count in [1, 49, 50, 199, 200, 201, 300, 301, 1_000] {
            XCTAssertEqual(
                StaffingCalculator.subcontractorOfficers(workerCount: count, standard: .rule2025No3),
                SubcontractorStaffing.requiredOfficerCount(workerCount: count),
                "\(count) 人时计算器与分包配比口径必须一致"
            )
        }
    }

    /// 分包达标判定：未知人数不判罚；恰好达标为 true，差 1 人为 false。
    func testSubcontractorComplianceBoundary() {
        XCTAssertNil(SubcontractorStaffing.isCompliant(certifiedCount: 5, workerCount: 0), "人数未知不判罚")
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 0, workerCount: 1), false)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 1, workerCount: 49), true)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 1, workerCount: 50), false)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 2, workerCount: 199), true)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 2, workerCount: 200), false)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 3, workerCount: 300), true)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 3, workerCount: 301), false)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 4, workerCount: 301), true)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 10, workerCount: 1_000), true)
        XCTAssertEqual(SubcontractorStaffing.isCompliant(certifiedCount: 9, workerCount: 1_000), false)
    }

    // MARK: - 安全总监四判据组合

    /// 四判据任一单独越线即触发；任一恰在界线上不触发。
    func testSafetyDirectorSingleCriterionTriggers() {
        // 仅峰值越线。
        XCTAssertTrue(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 501, buildingAreaSqm: 100_000, contractPriceYuan: 400_000_000,
                tunnelLengthKm: 4, standard: .rule2025No3
            ) ?? false
        )
        // 仅面积越线。
        XCTAssertTrue(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 500, buildingAreaSqm: 100_001, contractPriceYuan: 400_000_000,
                tunnelLengthKm: 4, standard: .rule2025No3
            ) ?? false
        )
        // 仅合同价越线。
        XCTAssertTrue(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 500, buildingAreaSqm: 100_000, contractPriceYuan: 400_000_001,
                tunnelLengthKm: 4, standard: .rule2025No3
            ) ?? false
        )
        // 仅隧道长度越线。
        XCTAssertTrue(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 500, buildingAreaSqm: 100_000, contractPriceYuan: 400_000_000,
                tunnelLengthKm: 4.01, standard: .rule2025No3
            ) ?? false
        )
        // 全部恰在界线：不触发。
        XCTAssertFalse(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 500, buildingAreaSqm: 100_000, contractPriceYuan: 400_000_000,
                tunnelLengthKm: 4, standard: .rule2025No3
            ) ?? true
        )
        // 零值/无数据不触发；旧办法恒 nil（不冒充 false）。
        XCTAssertFalse(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 0, buildingAreaSqm: 0, contractPriceYuan: 0,
                tunnelLengthKm: 0, standard: .rule2025No3
            ) ?? true
        )
        XCTAssertNil(
            StaffingCalculator.safetyDirectorRequired(
                peakWorkers: 501, buildingAreaSqm: 200_000, contractPriceYuan: 800_000_000,
                tunnelLengthKm: 9, standard: .rule2008No91
            )
        )
    }

    // MARK: - 汇总空输入与标准元数据

    /// 空输入不编造：各维度如实 nil，notes 为空；2025 口径安全总监未触发为 false。
    func testAssessEmptyInputDoesNotFabricate() {
        let input = StaffingInput()
        let modern = StaffingCalculator.assess(input, standard: .rule2025No3)
        XCTAssertNil(modern.projectOfficers)
        XCTAssertNil(modern.projectOfficersByArea)
        XCTAssertNil(modern.projectOfficersByContractPrice)
        XCTAssertNil(modern.enterpriseOfficers)
        XCTAssertNil(modern.subcontractorOfficers)
        XCTAssertEqual(modern.safetyDirectorRequired, false)
        XCTAssertEqual(modern.notes, ["未触发安全总监配备线"], "空输入只给未触发说明，不编造任何人数")

        let legacy = StaffingCalculator.assess(input, standard: .rule2008No91)
        XCTAssertNil(legacy.projectOfficers)
        XCTAssertNil(legacy.enterpriseOfficers)
        XCTAssertNil(legacy.subcontractorOfficers)
        XCTAssertNil(legacy.safetyDirectorRequired)
        XCTAssertEqual(legacy.notes, ["旧办法无安全总监职位"], "旧办法如实标无此职位，不编造人数")
    }

    /// 汇总双口径取大在边界档位上同样成立；标准 raw 值与展示名稳定。
    func testAssessTakesMaxAcrossBoundaryBands() {
        let assessment = StaffingCalculator.assess(
            StaffingInput(buildingAreaSqm: 150_001, contractPriceYuan: 200_000_000),
            standard: .rule2025No3
        )
        XCTAssertEqual(assessment.projectOfficersByArea, 6, "150001㎡：3 + ceil(100001/50000) = 6")
        XCTAssertEqual(assessment.projectOfficersByContractPrice, 2)
        XCTAssertEqual(assessment.projectOfficers, 6, "取大")

        let reverse = StaffingCalculator.assess(
            StaffingInput(buildingAreaSqm: 50_000, contractPriceYuan: 400_000_001),
            standard: .rule2025No3
        )
        XCTAssertEqual(reverse.projectOfficersByArea, 2)
        XCTAssertEqual(reverse.projectOfficersByContractPrice, 5)
        XCTAssertEqual(reverse.projectOfficers, 5, "合同价口径更高时按合同价配")

        XCTAssertEqual(StaffingStandard.rule2025No3.rawValue, "2025-3")
        XCTAssertEqual(StaffingStandard.rule2008No91.rawValue, "2008-91")
        XCTAssertEqual(StaffingStandard.rule2025No3.displayName, "建质规〔2025〕3号（现行）")
        XCTAssertEqual(StaffingStandard.rule2008No91.displayName, "建质〔2008〕91号（旧标准）")
    }
}
