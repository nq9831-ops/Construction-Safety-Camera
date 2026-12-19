import Foundation

/// 配备计算依据的法规版本。
///
/// - `rule2025No3`：建质规〔2025〕3号《建筑施工企业、工程项目安全生产管理机构
///   设置及安全生产管理人员配备办法》，2026-03-26 起施行（**现行标准，默认口径**），
///   同日废止建质〔2008〕91号。
/// - `rule2008No91`：建质〔2008〕91号《建筑施工企业安全生产管理机构设置及专职
///   安全生产管理人员配备办法》（旧口径，**仅作对比查询**，已废止）。
public enum StaffingStandard: String, CaseIterable, Sendable {
    /// 建质规〔2025〕3号（现行，默认）。
    case rule2025No3 = "2025-3"
    /// 建质〔2008〕91号（旧口径，对比用）。
    case rule2008No91 = "2008-91"

    /// 计算器结果里给人看的标签。
    public var displayName: String {
        switch self {
        case .rule2025No3: "建质规〔2025〕3号（现行）"
        case .rule2008No91: "建质〔2008〕91号（旧标准）"
        }
    }
}

/// 施工总承包企业资质等级（配备档位的入参）。
public enum ContractorGrade: String, CaseIterable, Sendable {
    /// 特级资质。
    case special = "special"
    /// 一级资质。
    case first = "first"
    /// 二级及以下资质。
    case secondOrBelow = "second_or_below"

    public var displayName: String {
        switch self {
        case .special: "特级"
        case .first: "一级"
        case .secondOrBelow: "二级及以下"
        }
    }
}

/// 配备计算的输入。全部字段可选/带默认：缺什么就按「未提供」处理，
/// 对应维度的应配数如实返回 `nil`，不编造。
public struct StaffingInput: Sendable, Equatable {
    /// 企业资质等级（总承包序列）。`nil` = 不按企业口径算。
    public var contractorGrade: ContractorGrade?
    /// 是否劳务分包企业（是则按劳务档配，`contractorGrade` 不参与）。
    public var isLaborSubcontractor: Bool
    /// 现场有起重机械作业（塔吊/施工升降机/吊装）。新办法要求企业另配 1 名机械类专职安全员。
    public var hasCraneMachinery: Bool
    /// 建筑面积（㎡，房建口径）。
    public var buildingAreaSqm: Double?
    /// 合同价（元，土木/市政/线路管道/设备安装口径）。
    public var contractPriceYuan: Double?
    /// 现场施工人员峰值（人）。
    public var peakWorkers: Int?
    /// 隧道/轨道交通工程长度（km）。
    public var tunnelLengthKm: Double?
    /// 分包商现场施工人数（0 = 未知，不配比）。
    public var subcontractorWorkerCount: Int

    public init(
        contractorGrade: ContractorGrade? = nil,
        isLaborSubcontractor: Bool = false,
        hasCraneMachinery: Bool = false,
        buildingAreaSqm: Double? = nil,
        contractPriceYuan: Double? = nil,
        peakWorkers: Int? = nil,
        tunnelLengthKm: Double? = nil,
        subcontractorWorkerCount: Int = 0
    ) {
        self.contractorGrade = contractorGrade
        self.isLaborSubcontractor = isLaborSubcontractor
        self.hasCraneMachinery = hasCraneMachinery
        self.buildingAreaSqm = buildingAreaSqm
        self.contractPriceYuan = contractPriceYuan
        self.peakWorkers = peakWorkers
        self.tunnelLengthKm = tunnelLengthKm
        self.subcontractorWorkerCount = subcontractorWorkerCount
    }
}

/// 配备计算的一次完整结果：各维度应配数 + 依据说明。
///
/// 「应配数」都是**至少**应配（法规口径为「不少于」）；nil = 输入没给该维度，
/// 不猜。界面把 nil 显示为「未填」，不能显示成 0。
public struct StaffingAssessment: Sendable, Equatable {
    public let standard: StaffingStandard
    /// 项目专职安全员应配数：面积与合同价两口径都有时**取大**（宁紧勿松），
    /// 只给一个就按那一个。两个都没给 → nil。
    public let projectOfficers: Int?
    /// 面积口径的应配数（未给面积 → nil）。
    public let projectOfficersByArea: Int?
    /// 合同价口径的应配数（未给合同价 → nil）。
    public let projectOfficersByContractPrice: Int?
    /// 企业安全机构专职安全员应配数（未给资质/劳务 → nil）。
    public let enterpriseOfficers: Int?
    /// 分包专职安全员应配数。旧办法（91号文）无按人数配比条款 → nil。
    public let subcontractorOfficers: Int?
    /// 是否应配备安全总监。旧办法无安全总监职位 → nil（无法判定）。
    public let safetyDirectorRequired: Bool?
    /// 各维度依据（条文号 + 档位说明），计算器 UI 展示用。
    public let notes: [String]
}

/// 双标准专职安全员配备计算器（纯函数）。
///
/// 新办法默认口径、旧办法对比口径共用同一套输入；档位边界一律「含下不含上」
/// 或按法规原文措辞处理，每处注释标条文号。UI（App 层）只管收输入和画结果，
/// 口径只此一份。
public enum StaffingCalculator {

    // MARK: - 汇总

    public static func assess(
        _ input: StaffingInput,
        standard: StaffingStandard
    ) -> StaffingAssessment {
        let byArea = input.buildingAreaSqm.map { officersByArea($0, standard: standard) }
        let byPrice = input.contractPriceYuan.map { officersByContractPrice($0, standard: standard) }
        // 双口径取大：面积给 1 人、合同价给 2 人时按 2 人配（法规择严不择宽）。
        let project = [byArea, byPrice].compactMap { $0 }.max()

        let enterprise = enterpriseOfficers(
            grade: input.contractorGrade,
            isLaborSubcontractor: input.isLaborSubcontractor,
            hasCraneMachinery: input.hasCraneMachinery,
            standard: standard
        )

        let subcontractor = subcontractorOfficers(
            workerCount: input.subcontractorWorkerCount,
            standard: standard
        )

        let director = safetyDirectorRequired(
            peakWorkers: input.peakWorkers,
            buildingAreaSqm: input.buildingAreaSqm,
            contractPriceYuan: input.contractPriceYuan,
            tunnelLengthKm: input.tunnelLengthKm,
            standard: standard
        )

        return StaffingAssessment(
            standard: standard,
            projectOfficers: project,
            projectOfficersByArea: byArea,
            projectOfficersByContractPrice: byPrice,
            enterpriseOfficers: enterprise,
            subcontractorOfficers: subcontractor,
            safetyDirectorRequired: director,
            notes: notes(for: input, standard: standard)
        )
    }

    // MARK: - 项目专职（面积口径）

    /// 项目专职安全员应配数（按建筑面积）。
    ///
    /// 建质规〔2025〕3号：建筑面积 <1万㎡ 不少于 1 人；1万–5万㎡ 不少于 2 人；
    /// >5万㎡ 不少于 3 人，每增加 5万㎡ 增配 1 人（超过部分不足 5万㎡ 的按 5万㎡
    /// 计，向上取整，宁紧勿松）。
    /// 建质〔2008〕91号 第十五条（旧）：1万㎡ 以下 1 人；1万–5万㎡ 2 人；
    /// 5万㎡ 及以上 3 人（无加配递增；「及以上」含 5万㎡ 本身，与现行口径差一档）。
    public static func officersByArea(_ areaSqm: Double, standard: StaffingStandard) -> Int {
        switch standard {
        case .rule2025No3:
            if areaSqm < 10_000 { return 1 }
            if areaSqm <= 50_000 { return 2 }
            let extra = (areaSqm - 50_000) / 50_000
            return 3 + Int(extra.rounded(.up))
        case .rule2008No91:
            if areaSqm < 10_000 { return 1 }
            if areaSqm < 50_000 { return 2 }
            return 3
        }
    }

    // MARK: - 项目专职（合同价口径）

    /// 项目专职安全员应配数（按合同价，土木/市政/线路管道/设备安装口径）。
    ///
    /// 建质规〔2025〕3号：合同价 <5000万 不少于 1 人；5000万–2亿 不少于 2 人；
    /// >2亿 不少于 3 人，每增加 2亿 增配 1 人（超过部分不足 2亿 的按 2亿 计）。
    /// 建质〔2008〕91号 第十五条（旧）：5000万 以下 1 人；5000万–1.5亿 2 人；
    /// 1.5亿 及以上 3 人（无加配递增；现行办法把第三档界线由 1.5亿 提到 2亿
    /// 并引入每 2亿 +1 的递增档距）。
    public static func officersByContractPrice(_ priceYuan: Double, standard: StaffingStandard) -> Int {
        switch standard {
        case .rule2025No3:
            if priceYuan < 50_000_000 { return 1 }
            if priceYuan <= 200_000_000 { return 2 }
            let extra = (priceYuan - 200_000_000) / 200_000_000
            return 3 + Int(extra.rounded(.up))
        case .rule2008No91:
            if priceYuan < 50_000_000 { return 1 }
            if priceYuan < 150_000_000 { return 2 }
            return 3
        }
    }

    // MARK: - 企业专职

    /// 企业安全生产管理机构专职安全员应配数。
    ///
    /// 两办法相同档位：总承包特级不少于 6 人、一级不少于 4 人、二级及以下不少于 3 人；
    /// 劳务分包企业不少于 2 人（是劳务分包时按劳务档，资质等级不参与）。
    /// 建质规〔2025〕3号新增：有起重机械作业的企业另增配 1 名**机械类**专职安全员；
    /// 91号文无此要求（传 `false` 才与旧口径对齐）。
    public static func enterpriseOfficers(
        grade: ContractorGrade?,
        isLaborSubcontractor: Bool,
        hasCraneMachinery: Bool,
        standard: StaffingStandard
    ) -> Int? {
        guard isLaborSubcontractor || grade != nil else { return nil }
        var count: Int
        if isLaborSubcontractor {
            count = 2
        } else {
            switch grade {
            case .special: count = 6
            case .first: count = 4
            case .secondOrBelow, nil: count = 3
            }
        }
        if hasCraneMachinery, standard == .rule2025No3 {
            count += 1
        }
        return count
    }

    // MARK: - 分包专职

    /// 分包商专职安全员应配数。
    ///
    /// 建质规〔2025〕3号：施工人员 <50人 配 1 名；50–200人 配 2 名；≥200人
    /// 不少于 3 名且不少于施工人员总数 1%（向上取整）——口径实现复用
    /// `SubcontractorStaffing`，全库只有一份。
    /// 91号文（旧）无按人数配比条款 → 返回 nil，对比 UI 显示「旧办法无此条款」。
    public static func subcontractorOfficers(
        workerCount: Int,
        standard: StaffingStandard
    ) -> Int? {
        guard standard == .rule2025No3 else { return nil }
        return SubcontractorStaffing.requiredOfficerCount(workerCount: workerCount)
    }

    // MARK: - 安全总监

    /// 是否应配备安全总监。
    ///
    /// 建质规〔2025〕3号触发线（满足其一即应配备）：
    /// 现场施工人员峰值 >500人 / 房建建筑面积 >10万㎡ / 市政（合同价口径）
    /// >4亿 / 隧道轨道交通工程 >4km。
    /// 91号文（旧）无安全总监职位 → nil（无法判定，不返回 false 冒充结论）。
    public static func safetyDirectorRequired(
        peakWorkers: Int?,
        buildingAreaSqm: Double?,
        contractPriceYuan: Double?,
        tunnelLengthKm: Double?,
        standard: StaffingStandard
    ) -> Bool? {
        guard standard == .rule2025No3 else { return nil }
        if let peakWorkers, peakWorkers > 500 { return true }
        if let buildingAreaSqm, buildingAreaSqm > 100_000 { return true }
        if let contractPriceYuan, contractPriceYuan > 400_000_000 { return true }
        if let tunnelLengthKm, tunnelLengthKm > 4 { return true }
        return false
    }

    // MARK: - 依据说明（UI 展示）

    private static func notes(for input: StaffingInput, standard: StaffingStandard) -> [String] {
        var result: [String] = []
        if let area = input.buildingAreaSqm {
            result.append("面积 \(Self.areaText(area))㎡ → 项目专职 \(officersByArea(area, standard: standard)) 人")
        }
        if let price = input.contractPriceYuan {
            result.append("合同价 \(Self.priceText(price)) 元 → 项目专职 \(officersByContractPrice(price, standard: standard)) 人")
        }
        if let enterprise = enterpriseOfficers(
            grade: input.contractorGrade,
            isLaborSubcontractor: input.isLaborSubcontractor,
            hasCraneMachinery: input.hasCraneMachinery,
            standard: standard
        ) {
            result.append("企业机构 → \(enterprise) 人\(input.hasCraneMachinery && standard == .rule2025No3 ? "（含机械类 +1）" : "")")
        }
        if let subcontractor = subcontractorOfficers(workerCount: input.subcontractorWorkerCount, standard: standard) {
            result.append("分包 \(input.subcontractorWorkerCount) 人 → 专职 \(subcontractor) 名")
        } else if standard == .rule2008No91, input.subcontractorWorkerCount > 0 {
            result.append("旧办法无分包按人数配比条款")
        }
        if let director = safetyDirectorRequired(
            peakWorkers: input.peakWorkers,
            buildingAreaSqm: input.buildingAreaSqm,
            contractPriceYuan: input.contractPriceYuan,
            tunnelLengthKm: input.tunnelLengthKm,
            standard: standard
        ) {
            result.append(director ? "触发安全总监配备线" : "未触发安全总监配备线")
        } else if standard == .rule2008No91 {
            result.append("旧办法无安全总监职位")
        }
        return result
    }

    /// 面积的展示文本：整数不带小数点，小数保留 1 位。
    static func areaText(_ area: Double) -> String {
        area.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(area))
            : String(format: "%.1f", area)
    }

    /// 合同价的展示文本：按亿/万换算（「2.5亿」「8000万」）。
    static func priceText(_ price: Double) -> String {
        if price >= 100_000_000 {
            let yi = price / 100_000_000
            return yi.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(yi))亿" : String(format: "%.2f亿", yi)
        }
        if price >= 10_000 {
            let wan = price / 10_000
            return wan.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(wan))万" : String(format: "%.1f万", wan)
        }
        return String(Int(price))
    }
}
