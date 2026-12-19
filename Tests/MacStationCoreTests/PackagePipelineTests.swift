import CSCore
import Foundation
@testable import MacStationCore
import XCTest

/// 备份包导入链路的全路径测试：夹具走 CSCore 真实加密 API 造包，
/// 断言走 PackageIO 的同一条代码路径（App 界面也用这一条）。
final class PackagePipelineTests: XCTestCase {

    // MARK: 位置校验

    func testValidateRejectsPlainFolderWithoutManifest() throws {
        let dir = TempDirectory(test: self, name: "empty")
        try FileManager.default.createDirectory(at: dir.url, withIntermediateDirectories: true)
        XCTAssertThrowsError(try PackageIO.validateBackupFolder(dir.url)) { error in
            guard let packageError = error as? PackageImportError else {
                return XCTFail("期望 notABackupPackage，得到 \(error)")
            }
            guard case .notABackupPackage = packageError else {
                return XCTFail("期望 notABackupPackage，得到 \(packageError)")
            }
        }
    }

    func testValidateRejectsRegularFile() throws {
        let dir = TempDirectory(test: self, name: "file")
        let file = dir.url.appendingPathComponent("x.txt")
        try Data("hello".utf8).write(to: file)
        XCTAssertThrowsError(try PackageIO.validateBackupFolder(file))
    }

    // MARK: 预览

    func testPreviewReturnsManifestSummary() throws {
        let dir = TempDirectory(test: self, name: "preview")
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload())
        let preview = try PackageIO.preview(from: fixture.packageURL)
        XCTAssertEqual(preview.manifest.deviceName, "测试机 iPhone")
        XCTAssertEqual(preview.manifest.recordCount, fixture.manifest.recordCount)
        XCTAssertTrue(preview.hasKeyWrap)
    }

    // MARK: 密码解封

    func testMasterKeyRejectsWrongPassword() throws {
        let dir = TempDirectory(test: self, name: "wrongpass")
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload())
        XCTAssertThrowsError(try PackageIO.masterKey(from: fixture.packageURL, password: "wrong-password")) { error in
            guard case PackageImportError.wrongPassword = error as! PackageImportError else {
                return XCTFail("期望 wrongPassword，得到 \(error)")
            }
        }
    }

    func testMasterKeyUnwrapsWithCorrectPassword() throws {
        let dir = TempDirectory(test: self, name: "unwrap")
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload())
        let key = try PackageIO.masterKey(from: fixture.packageURL, password: fixture.password)
        XCTAssertEqual(key, fixture.masterKey)
        XCTAssertEqual(key.count, FileCrypto.keyByteCount)
    }

    // MARK: 库快照解密

    func testLoadPayloadRoundTrip() throws {
        let dir = TempDirectory(test: self, name: "payload")
        let payload = TestPackageFactory.makePayload()
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: payload)
        let loaded = try PackageIO.loadPayload(from: fixture.packageURL, masterKey: fixture.masterKey)
        XCTAssertEqual(loaded.captures.count, payload.captures.count)
        XCTAssertEqual(loaded.projects.map(\.id), payload.projects.map(\.id))
        XCTAssertEqual(loaded.sites.count, payload.sites.count)
    }

    func testLoadPayloadRejectsWrongKey() throws {
        let dir = TempDirectory(test: self, name: "badkey")
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload())
        let wrongKey = FileCrypto.generateKeyData()
        XCTAssertThrowsError(try PackageIO.loadPayload(from: fixture.packageURL, masterKey: wrongKey)) { error in
            guard case PackageImportError.malformed = error as! PackageImportError else {
                return XCTFail("期望 malformed，得到 \(error)")
            }
        }
    }

    // MARK: 本地复制与媒体读取

    func testCopyPackageCopiesAllFilesAndReportsProgress() throws {
        let dir = TempDirectory(test: self, name: "copy")
        let media = Data("fake-photo-bytes-0123456789".utf8)
        let fixture = try TestPackageFactory.makePackage(
            in: dir.url.appendingPathComponent("source"), payload: TestPackageFactory.makePayload(), mediaBytes: media
        )
        let destination = dir.url.appendingPathComponent("local")
        var progressCalls = 0
        var lastProgress: (Int64, Int64) = (0, 0)
        let copied = try PackageIO.copyPackage(
            from: fixture.packageURL,
            to: destination,
            onProgress: { completed, total in
                progressCalls += 1
                lastProgress = (completed, total)
            }
        )
        XCTAssertGreaterThan(copied, 0)
        XCTAssertEqual(lastProgress.1, copied)
        XCTAssertGreaterThan(progressCalls, 0)
        // 清单 / 密钥封装 / 库快照 / 媒体全部落地。
        for name in ["manifest.json", "key.wrap", "library.enc"] {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: destination.appendingPathComponent(name).path),
                "缺少 \(name)"
            )
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.appendingPathComponent("files/Photos/original/origin.enc").path)
        )
        // 重试导入是幂等的：目标目录残留会被先清掉。
        _ = try PackageIO.copyPackage(from: fixture.packageURL, to: destination, onProgress: nil)
    }

    func testReadMediaDecryptsToOriginalBytes() throws {
        let dir = TempDirectory(test: self, name: "media")
        let media = Data("photo-bytes-abcdef-9876543210".utf8)
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload(), mediaBytes: media)
        // 本地副本里读（copyPackage 之后）；本地副本就是整包复制。
        let local = dir.url.appendingPathComponent("local")
        _ = try PackageIO.copyPackage(from: fixture.packageURL, to: local, onProgress: nil)
        let plain = try PackageIO.readMedia(
            folder: local,
            relPath: "Photos/original/origin.enc",
            masterKey: fixture.masterKey
        )
        XCTAssertEqual(plain, media)
    }

    func testReadMediaFailsOnMissingFile() throws {
        let dir = TempDirectory(test: self, name: "missing")
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload())
        XCTAssertThrowsError(
            try PackageIO.readMedia(folder: fixture.packageURL, relPath: "Photos/original/none.enc", masterKey: fixture.masterKey)
        )
    }

    /// 兼容回退：修复前（备份包格式规范 v1 定稿前）的拍摄端把媒体密文传到了
    /// 顶层而不是 `files/` 下——那种包的媒体也应该读得出来。
    func testReadMediaFallsBackToTopLevelForLegacyPackages() throws {
        let dir = TempDirectory(test: self, name: "legacy")
        let media = Data("legacy-package-media-bytes".utf8)
        let fixture = try TestPackageFactory.makePackage(in: dir.url, payload: TestPackageFactory.makePayload(), mediaBytes: media)
        // 把 files/ 下的密文搬到顶层，模拟缺陷版本写出的包。
        let legacyRelPath = "Photos/original/origin.enc"
        let cipherData = try Data(
            contentsOf: fixture.packageURL.appendingPathComponent("files").appendingPathComponent(legacyRelPath)
        )
        try FileManager.default.removeItem(at: fixture.packageURL.appendingPathComponent("files"))
        let topLevelURL = fixture.packageURL.appendingPathComponent(legacyRelPath)
        try FileManager.default.createDirectory(
            at: topLevelURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try cipherData.write(to: topLevelURL)
        let plain = try PackageIO.readMedia(
            folder: fixture.packageURL,
            relPath: legacyRelPath,
            masterKey: fixture.masterKey
        )
        XCTAssertEqual(plain, media)
    }

    // MARK: 指纹

    func testFingerprintIsStableAndDistinct() throws {
        let summary = PackageManifestSummary(
            createdAt: TestPackageFactory.baseDate,
            deviceName: "A",
            appVersion: "1.0",
            recordCount: 10,
            fileCount: 2,
            totalBytes: 100
        )
        let same = PackageManifestSummary(
            createdAt: TestPackageFactory.baseDate,
            deviceName: "A",
            appVersion: "1.0",
            recordCount: 10,
            fileCount: 2,
            totalBytes: 100
        )
        let different = PackageManifestSummary(
            createdAt: TestPackageFactory.baseDate.addingTimeInterval(60),
            deviceName: "A",
            appVersion: "1.0",
            recordCount: 10,
            fileCount: 2,
            totalBytes: 100
        )
        XCTAssertEqual(PackageIO.fingerprint(of: summary), PackageIO.fingerprint(of: same))
        XCTAssertNotEqual(PackageIO.fingerprint(of: summary), PackageIO.fingerprint(of: different))
    }
}
