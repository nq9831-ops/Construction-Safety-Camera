import XCTest

@testable import CSCore

/// 团队接口预留模型的契约：能被实例化、能编码/解码往返。
///
/// 这些测试挡的是「模型写好了但 Codable 合成失败」这种会在以后真接后端时
/// 才炸的问题——现在就把形状钉住。
final class TeamModelsTests: XCTestCase {

    func testTeamMemberRoundTripsThroughJSON() throws {
        let member = TeamMember(name: "张三", role: "safety_officer")
        let data = try JSONEncoder().encode(member)
        let decoded = try JSONDecoder().decode(TeamMember.self, from: data)
        XCTAssertEqual(decoded, member)
    }

    func testAttendanceRecordRoundTripsThroughJSON() throws {
        let record = AttendanceRecord(
            memberId: "m1",
            kind: "check_in",
            lat: 31.23,
            lng: 121.47,
            note: "东门"
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(AttendanceRecord.self, from: data)
        XCTAssertEqual(decoded, record)
    }

    func testApprovalRequestRoundTripsThroughJSON() throws {
        let request = ApprovalRequest(
            requesterId: "m1",
            subjectId: "capture-1",
            kind: "archive",
            comment: "请审"
        )
        let data = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(ApprovalRequest.self, from: data)
        XCTAssertEqual(decoded, request)
        XCTAssertEqual(decoded.status, "pending")
    }
}
