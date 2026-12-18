import XCTest
@testable import CSCore

/// 增量计划的纯函数分支：空目录、部分缺失、变更文件。
final class BackupPlannerTests: XCTestCase {

    private func entry(_ path: String, _ sha: String, bytes: Int = 100) -> BackupFileEntry {
        BackupFileEntry(path: path, byteCount: bytes, sha256: sha)
    }

    // MARK: 上传（备份方向）

    /// 远端是空目录（清单为 nil）：全部上传。
    func testUploadPlanWithEmptyRemoteUploadsEverything() {
        let local = [
            entry("Photos/original/a.enc", "aa"),
            entry("Videos/b.enc", "bb"),
        ]
        let plan = BackupPlanner.planUpload(local: local, remote: nil)
        XCTAssertEqual(plan.filesToUpload.map(\.path), ["Photos/original/a.enc", "Videos/b.enc"])
        XCTAssertEqual(plan.unchangedCount, 0)
        XCTAssertEqual(plan.totalByteCount, 200)
    }

    /// 远端已有且哈希一致 → 跳过；只传缺失的部分。
    func testUploadPlanSkipsUnchangedFiles() {
        let local = [
            entry("Photos/original/a.enc", "aa"),
            entry("Photos/original/b.enc", "bb"),
            entry("Videos/c.enc", "cc"),
        ]
        let remote = BackupManifest(
            createdAt: .now, deviceName: "旧手机", appVersion: "0.1.0",
            recordCount: 3,
            files: [
                entry("Photos/original/a.enc", "aa"),
                entry("Photos/original/b.enc", "bb"),
            ]
        )
        let plan = BackupPlanner.planUpload(local: local, remote: remote)
        XCTAssertEqual(plan.filesToUpload.map(\.path), ["Videos/c.enc"])
        XCTAssertEqual(plan.unchangedCount, 2)
    }

    /// 远端有同名文件但哈希不同（内容变了）→ 重新上传。
    func testUploadPlanUploadsChangedFile() {
        let local = [entry("Photos/original/a.enc", "new-sha")]
        let remote = BackupManifest(
            createdAt: .now, deviceName: "旧手机", appVersion: "0.1.0",
            recordCount: 1,
            files: [entry("Photos/original/a.enc", "old-sha")]
        )
        let plan = BackupPlanner.planUpload(local: local, remote: remote)
        XCTAssertEqual(plan.filesToUpload.count, 1, "变更文件应重新上传")
        XCTAssertEqual(plan.unchangedCount, 0)
    }

    // MARK: 恢复方向

    /// 恢复计划：本机缺失或内容不同 → 下载；本机一致 → 跳过。
    func testRestorePlanDownloadsMissingAndChangedOnly() {
        let manifest = BackupManifest(
            createdAt: .now, deviceName: "旧手机", appVersion: "0.1.0",
            recordCount: 3,
            files: [
                entry("Photos/original/a.enc", "aa"),      // 本机已有且一致
                entry("Photos/original/b.enc", "bb"),      // 本机缺失
                entry("Photos/original/c.enc", "cc"),      // 本机有但内容不同
            ]
        )
        let local = [
            entry("Photos/original/a.enc", "aa"),
            entry("Photos/original/c.enc", "different"),
        ]
        let plan = BackupPlanner.planRestore(manifest: manifest, local: local)
        XCTAssertEqual(plan.filesToDownload.map(\.path), ["Photos/original/b.enc", "Photos/original/c.enc"])
        XCTAssertEqual(plan.alreadyPresentCount, 1)
        XCTAssertEqual(plan.totalByteCount, 200)
    }

    /// 本机是空沙盒：全量下载。
    func testRestorePlanWithEmptyLocalDownloadsEverything() {
        let manifest = BackupManifest(
            createdAt: .now, deviceName: "旧手机", appVersion: "0.1.0",
            recordCount: 1,
            files: [entry("Videos/v.enc", "vv", bytes: 5_000)]
        )
        let plan = BackupPlanner.planRestore(manifest: manifest, local: [])
        XCTAssertEqual(plan.filesToDownload.count, 1)
        XCTAssertEqual(plan.totalByteCount, 5_000)
    }
}
