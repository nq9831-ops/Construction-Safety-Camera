import XCTest
@testable import CSCore

/// 双标准配备计算器：每条档位一个用例，档位边界逐一对照法规原文。
/// 新口径 = 建质规〔2025〕3号（现行，默认）；旧口径 = 建质〔2008〕91号（对比）。
final class StaffingCalculatorTests: XCTestCase {

    // MARK: - 项目专职（面积口径）

    /// 新办法面积档 1：<1万㎡ → 1 人。
    func testArea2025Below1w() {
        XCTAssertEqual(StaffingCalculator.officersByArea(9_999, standard: .rule2025No3), 1)
    }

    /// 新办法面积档 2：1万㎡（含）～5万㎡（含）→ 2 人。
    func testArea2025Between1wAnd5w() {
        XCTAssertEqual(StaffingCalculator.officersByArea(10_000, standard: .rule2025No3), 2, "恰在 1万㎡ 落下一档")
        XCTAssertEqual(StaffingCalculator.officersByArea(50_000, standard: .rule2025No3), 2, "恰在 5万㎡ 仍属 2 人档（原文为「>5万」才进 3 人档）")
    }

    /// 新办法面积档 3：>5万㎡ → 3 人 + 每超过 5万㎡ 加 1（不足 5万 向上取整）。
    func testArea2025Above5wWithProgression() {
        XCTAssertEqual(StaffingCalculator.officersByArea(50_001, standard: .rule2025No3), 4, "刚过 5万㎡ 即进入加配档")
        XCTAssertEqual(StaffingCalculator.officersByArea(100_000, standard: .rule2025No3), 4, "恰好 10万㎡：3 + 1")
        XCTAssertEqual(StaffingCalculator.officersByArea(100_001, standard: .rule2025No3), 5, "10万零 1㎡：第二档加配向上取整")
    }

    /// 旧办法（91号文 第十五条）面积档：≥5万㎡ 即 3 人，**无加配递增**。
    func testArea2008NoProgression() {
        XCTAssertEqual(StaffingCalculator.officersByArea(9_999, standard: .rule2008No91), 1)
        XCTAssertEqual(StaffingCalculator.officersByArea(10_000, standard: .rule2008No91), 2)
        XCTAssertEqual(StaffingCalculator.officersByArea(49_999, standard: .rule2008No91), 2)
        XCTAssertEqual(StaffingCalculator.officersByArea(50_000, standard: .rule2008No91), 3, "旧口径「5万㎡ 及以上」含 5万㎡ 本身")
        XCTAssertEqual(StaffingCalculator.officersByArea(100_000, standard: .rule2008No91), 3, "旧口径无每 5万㎡ +1")
    }

    // MARK: - 项目专职（合同价口径）

    /// 新办法合同价档 1：<5000万 → 1 人。
    func testPrice2025Below5000w() {
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(49_999_999, standard: .rule2025No3), 1)
    }

    /// 新办法合同价档 2：5000万～2亿（含）→ 2 人。
    func testPrice2025Between5000wAnd2yi() {
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(50_000_000, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(200_000_000, standard: .rule2025No3), 2, "恰在 2亿 仍属 2 人档（原文为「>2亿」才进 3 人档）")
    }

    /// 新办法合同价档 3：>2亿 → 3 人 + 每超过 2亿 加 1。
    func testPrice2025Above2yiWithProgression() {
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(200_000_001, standard: .rule2025No3), 4)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_000, standard: .rule2025No3), 4, "恰好 4亿：3 + 1")
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_001, standard: .rule2025No3), 5)
    }

    /// 旧办法（91号文 第十五条）合同价档：1.5亿 及以上即 3 人，无加配递增；
    /// 第三档界线 1.5亿 → 新办法提至 2亿（档距变化的对比点）。
    func testPrice2008NoProgression() {
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(49_999_999, standard: .rule2008No91), 1)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(50_000_000, standard: .rule2008No91), 2)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(149_999_999, standard: .rule2008No91), 2)
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(150_000_000, standard: .rule2008No91), 3, "旧口径 1.5亿 及以上进 3 人档")
        XCTAssertEqual(StaffingCalculator.officersByContractPrice(400_000_000, standard: .rule2008No91), 3, "旧口径无每 2亿 +1")
    }

    /// 双口径同给时取大（宁紧勿松）。
    func testAreaAndPriceTakeMax() {
        let assessment = StaffingCalculator.assess(
            StaffingInput(buildingAreaSqm: 8_000, contractPriceYuan: 80_000_000),
            standard: .rule2025No3
        )
        XCTAssertEqual(assessment.projectOfficersByArea, 1)
        XCTAssertEqual(assessment.projectOfficersByContractPrice, 2)
        XCTAssertEqual(assessment.projectOfficers, 2, "面积给 1、合同价给 2 → 按 2 人配")
    }

    // MARK: - 企业专职

    /// 新办法企业档：特级 ≥6 / 一级 ≥4 / 二级及以下 ≥3。
    func testEnterprise2025Grades() {
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .special, isLaborSubcontractor: false, hasCraneMachinery: false, standard: .rule2025No3), 6)
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .first, isLaborSubcontractor: false, hasCraneMachinery: false, standard: .rule2025No3), 4)
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .secondOrBelow, isLaborSubcontractor: false, hasCraneMachinery: false, standard: .rule2025No3), 3)
    }

    /// 新办法：劳务分包企业 ≥2（资质等级不参与）。
    func testEnterprise2025Labor() {
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .special, isLaborSubcontractor: true, hasCraneMachinery: false, standard: .rule2025No3), 2, "是劳务分包时按劳务档配")
    }

    /// 新办法：有起重机械作业另增 1 名机械类专职安全员。
    func testEnterprise2025CranePlusOne() {
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .special, isLaborSubcontractor: false, hasCraneMachinery: true, standard: .rule2025No3), 7)
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .secondOrBelow, isLaborSubcontractor: false, hasCraneMachinery: true, standard: .rule2025No3), 4)
    }

    /// 旧办法：档位与现行相同，但无起重机械加配。
    func testEnterprise2008NoCraneClause() {
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: .special, isLaborSubcontractor: false, hasCraneMachinery: true, standard: .rule2008No91), 6, "91号文无机械类 +1")
        XCTAssertEqual(StaffingCalculator.enterpriseOfficers(grade: nil, isLaborSubcontractor: true, hasCraneMachinery: false, standard: .rule2008No91), 2)
    }

    /// 资质与劳务都没给 → nil（不编造）。
    func testEnterpriseNilWhenNoInput() {
        XCTAssertNil(StaffingCalculator.enterpriseOfficers(grade: nil, isLaborSubcontractor: false, hasCraneMachinery: true, standard: .rule2025No3))
    }

    // MARK: - 分包专职

    /// 新办法分包档位（委托 SubcontractorStaffing，口径全库一份）：
    /// <50人 1 名 / 50–200人 2 名 / ≥200人 max(3, 1% 向上取整)。
    func testSubcontractor2025Brackets() {
        XCTAssertEqual(StaffingCalculator.subcontractorOfficers(workerCount: 49, standard: .rule2025No3), 1)
        XCTAssertEqual(StaffingCalculator.subcontractorOfficers(workerCount: 50, standard: .rule2025No3), 2)
        XCTAssertEqual(StaffingCalculator.subcontractorOfficers(workerCount: 200, standard: .rule2025No3), 3)
        XCTAssertEqual(StaffingCalculator.subcontractorOfficers(workerCount: 301, standard: .rule2025No3), 4, "1% 非整向上取整")
        XCTAssertEqual(StaffingCalculator.subcontractorOfficers(workerCount: 0, standard: .rule2025No3), nil, "人数未知不配比")
    }

    /// 旧办法无分包按人数配比条款 → nil。
    func testSubcontractor2008HasNoClause() {
        XCTAssertNil(StaffingCalculator.subcontractorOfficers(workerCount: 120, standard: .rule2008No91))
    }

    // MARK: - 安全总监

    /// 新办法触发线四判据（满足其一即应配备，边界含不含按原文「>」处理）。
    func testSafetyDirector2025Triggers() {
        // 现场施工人员峰值 >500 人。
        XCTAssertFalse(StaffingCalculator.safetyDirectorRequired(peakWorkers: 500, buildingAreaSqm: nil, contractPriceYuan: nil, tunnelLengthKm: nil, standard: .rule2025No3) ?? true)
        XCTAssertTrue(StaffingCalculator.safetyDirectorRequired(peakWorkers: 501, buildingAreaSqm: nil, contractPriceYuan: nil, tunnelLengthKm: nil, standard: .rule2025No3) ?? false)
        // 房建建筑面积 >10万㎡。
        XCTAssertFalse(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: 100_000, contractPriceYuan: nil, tunnelLengthKm: nil, standard: .rule2025No3) ?? true)
        XCTAssertTrue(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: 100_001, contractPriceYuan: nil, tunnelLengthKm: nil, standard: .rule2025No3) ?? false)
        // 市政（合同价口径）>4亿。
        XCTAssertFalse(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: nil, contractPriceYuan: 400_000_000, tunnelLengthKm: nil, standard: .rule2025No3) ?? true)
        XCTAssertTrue(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: nil, contractPriceYuan: 400_000_001, tunnelLengthKm: nil, standard: .rule2025No3) ?? false)
        // 隧道/轨道交通 >4km。
        XCTAssertFalse(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: nil, contractPriceYuan: nil, tunnelLengthKm: 4, standard: .rule2025No3) ?? true)
        XCTAssertTrue(StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: nil, contractPriceYuan: nil, tunnelLengthKm: 4.1, standard: .rule2025No3) ?? false)
    }

    /// 全部输入缺省 → 未触发（false 而不是 nil：给过输入才有结论）。
    func testSafetyDirector2025DefaultNotTriggered() {
        XCTAssertEqual(
            StaffingCalculator.safetyDirectorRequired(peakWorkers: nil, buildingAreaSqm: nil, contractPriceYuan: nil, tunnelLengthKm: nil, standard: .rule2025No3),
            false
        )
    }

    /// 旧办法无安全总监职位 → nil（不能冒充 false）。
    func testSafetyDirector2008NotApplicable() {
        XCTAssertNil(
            StaffingCalculator.safetyDirectorRequired(peakWorkers: 900, buildingAreaSqm: 200_000, contractPriceYuan: 800_000_000, tunnelLengthKm: 9, standard: .rule2008No91)
        )
    }

    // MARK: - 汇总结果

    /// 汇总：新办法默认口径出全部维度，notes 带给人看的说明。
    func testAssessment2025Full() {
        let assessment = StaffingCalculator.assess(
            StaffingInput(
                contractorGrade: .first,
                hasCraneMachinery: true,
                buildingAreaSqm: 120_000,
                peakWorkers: 600,
                subcontractorWorkerCount: 150
            ),
            standard: .rule2025No3
        )
        XCTAssertEqual(assessment.projectOfficersByArea, 5, "12万㎡：3 + ceil(7/5) = 3 + 2")
        XCTAssertEqual(assessment.projectOfficers, 5)
        XCTAssertEqual(assessment.enterpriseOfficers, 5, "一级 4 + 机械类 1")
        XCTAssertEqual(assessment.subcontractorOfficers, 2)
        XCTAssertEqual(assessment.safetyDirectorRequired, true, "峰值 600 > 500 触发")
        XCTAssertFalse(assessment.notes.isEmpty, "notes 供 UI 展示依据")
    }

    /// 汇总：旧办法对比口径——分包与安全总监如实标「无此条款」。
    func testAssessment2008Comparison() {
        let assessment = StaffingCalculator.assess(
            StaffingInput(
                contractorGrade: .first,
                hasCraneMachinery: true,
                buildingAreaSqm: 120_000,
                peakWorkers: 600,
                subcontractorWorkerCount: 150
            ),
            standard: .rule2008No91
        )
        XCTAssertEqual(assessment.projectOfficersByArea, 3, "旧口径无递增")
        XCTAssertEqual(assessment.enterpriseOfficers, 4, "无机械类 +1")
        XCTAssertNil(assessment.subcontractorOfficers, "旧办法无分包配比条款")
        XCTAssertNil(assessment.safetyDirectorRequired, "旧办法无安全总监职位")
    }

    /// 展示文本：面积整数不带小数；合同价按亿/万换算。
    func testDisplayTexts() {
        XCTAssertEqual(StaffingCalculator.areaText(12_0000), "120000")
        XCTAssertEqual(StaffingCalculator.areaText(1.5), "1.5")
        XCTAssertEqual(StaffingCalculator.priceText(250_000_000), "2.50亿")
        XCTAssertEqual(StaffingCalculator.priceText(80_000_000), "8000万")
        XCTAssertEqual(StaffingCalculator.priceText(9_000), "9000")
    }
}
