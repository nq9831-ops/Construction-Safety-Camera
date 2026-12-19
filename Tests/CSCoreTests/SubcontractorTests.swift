import XCTest
import SwiftData
@testable import CSCore

@MainActor
final class SubcontractorTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    private func makeProject(_ name: String = "厦沙高速") -> Project {
        let project = Project(name: name)
        context.insert(project)
        return project
    }

    private func makeSubcontractor(
        _ name: String = "××劳务",
        in project: Project,
        workerCount: Int = 0
    ) -> Subcontractor {
        let subcontractor = Subcontractor(
            name: name,
            managerName: "赵队长",
            phone: "13800000000",
            workerCount: workerCount,
            qualification: "模板脚手架专业承包不分等级"
        )
        subcontractor.project = project
        context.insert(subcontractor)
        return subcontractor
    }

    /// 增删改查：字段齐备落库取回，状态默认在册。
    func testCRUDAndDefaultStatus() throws {
        let project = makeProject()
        let subcontractor = makeSubcontractor(in: project, workerCount: 120)
        let officer = SubcontractorOfficer(name: "钱安全", phone: "13900000000", isCertified: true)
        context.insert(officer)
        officer.subcontractor = subcontractor
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Subcontractor>()).first)
        XCTAssertEqual(fetched.name, "××劳务")
        XCTAssertEqual(fetched.managerName, "赵队长")
        XCTAssertEqual(fetched.phone, "13800000000")
        XCTAssertEqual(fetched.workerCount, 120)
        XCTAssertEqual(fetched.qualification, "模板脚手架专业承包不分等级")
        XCTAssertEqual(fetched.status, .onRecord, "默认在册")
        XCTAssertEqual(fetched.officers.count, 1)
        XCTAssertEqual(fetched.certifiedOfficerCount, 1)

        // 改状态：清退后名录保留
        fetched.status = .discharged
        try context.save()
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<Subcontractor>()).first?.status,
            .discharged,
            "清退是状态而非删除：历史隐患台账还要能追溯责任单位"
        )
    }

    /// 状态枚举的 raw 值是库内契约，不可漂移。
    func testStatusRawValues() {
        XCTAssertEqual(SubcontractorStatus.onRecord.rawValue, "on_record")
        XCTAssertEqual(SubcontractorStatus.discharged.rawValue, "discharged")
        XCTAssertEqual(Set(SubcontractorStatus.allCases.map(\.rawValue)).count,
                       SubcontractorStatus.allCases.count, "raw 值不得撞车")
    }

    /// 删除工程 → 分包商级联删除 → 安全员名录随分包商级联删除。
    func testDeletingProjectCascadesSubcontractorsAndOfficers() throws {
        let project = makeProject()
        let subcontractor = makeSubcontractor(in: project)
        subcontractor.officers = [
            SubcontractorOfficer(name: "钱安全", isCertified: true),
            SubcontractorOfficer(name: "孙安全", isCertified: false),
        ]
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Subcontractor>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SubcontractorOfficer>()), 2)

        context.delete(project)
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Subcontractor>()), 0, "分包商随工程级联删除")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SubcontractorOfficer>()), 0, "安全员名录随分包商级联删除")
    }

    /// 分包商删除时，其名下作为受检单位的隐患单据必须存活、指针置空（.nullify）。
    func testDeletingSubcontractorKeepsHazardsAlive() throws {
        let project = makeProject()
        let subcontractor = makeSubcontractor(in: project)
        try context.save()

        let hazard = Hazard(
            projectId: project.id,
            number: "安字第 261219-01 号",
            subcontractor: subcontractor,
            content: "临边防护缺失"
        )
        context.insert(hazard)
        try context.save()

        context.delete(subcontractor)
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Hazard>()), 1, "隐患单据不随分包商删除")
        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Hazard>()).first)
        XCTAssertNil(fetched.subcontractor, "受检单位指针置空，单据内容不丢")
        XCTAssertEqual(fetched.content, "临边防护缺失")
    }

    /// 专职安全员配比口径（建质规〔2025〕3号）：<50 人 1 名；50–200 人 2 名；
    /// ≥200 人 ≥3 名且 ≥ 总数 1%（向上取整）。0 人 = 未知，不判。
    func testRequiredOfficerCountByWorkerCount() {
        XCTAssertNil(SubcontractorStaffing.requiredOfficerCount(workerCount: 0), "人数未知不配比")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 10), 1)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 49), 1)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 50), 2)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 199), 2)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 200), 3)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 250), 3)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 299), 3)
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 300), 3, "300 人的 1% 恰为 3")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 301), 4, "1% 非整向上取整")
        XCTAssertEqual(SubcontractorStaffing.requiredOfficerCount(workerCount: 500), 5)
    }

    /// 配比达标判定：未知人数返回 nil（无法判定），其余按应配数比持证数。
    func testComplianceJudgement() {
        XCTAssertNil(SubcontractorStaffing.isCompliant(certifiedCount: 0, workerCount: 0))
        XCTAssertTrue(SubcontractorStaffing.isCompliant(certifiedCount: 1, workerCount: 30) ?? false)
        XCTAssertFalse(SubcontractorStaffing.isCompliant(certifiedCount: 0, workerCount: 30) ?? false)
        XCTAssertFalse(
            SubcontractorStaffing.isCompliant(certifiedCount: 2, workerCount: 500) ?? false,
            "500 人应配 5 名（≥3 且 ≥1%），2 名不达标"
        )
        XCTAssertTrue(SubcontractorStaffing.isCompliant(certifiedCount: 5, workerCount: 500) ?? false)
    }

    /// workerCount 的「0 = 未知」语义必须在实体默认值上就成立。
    func testWorkerCountDefaultsToUnknownZero() {
        let subcontractor = Subcontractor(name: "新分包")
        XCTAssertEqual(subcontractor.workerCount, 0, "默认未知，不编造人数")
    }
}
