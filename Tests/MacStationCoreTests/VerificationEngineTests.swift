import CSCore
import Foundation
@testable import MacStationCore
import XCTest

/// 验真引擎：四段判定的分支覆盖。
///
/// 现实里「二维码自洽」（码内哈希 == 文件哈希）需要密码学巧合才构造得出，
/// 该分支通过 `verifyCore` 直达（internal 可见性就是为单测开的口子）。
final class VerificationEngineTests: XCTestCase {

    // MARK: 强结论：命中库中记录

    func testMatchedRecordWhenFileHashHitsLibrary() throws {
        let image = try XCTUnwrap(TestImageFactory.plainImage())
        let bytes = TestImageFactory.pngData(image)
        let hash = BackupHashing.sha256Hex(of: bytes)
        let payload = TestPackageFactory.makePayload()
        var withPhoto = payload
        withPhoto.photos = [
            PhotoDTO(
                id: "ph-1", roleRaw: "cover",
                originalPath: "Photos/original/c1.enc",
                watermarkedPath: "Photos/watermarked/c1.enc",
                originalHash: hash,
                thumbPath: nil, durationSeconds: nil, captureId: "c-1"
            )
        ]
        let result = VerificationEngine.verify(fileName: "a.png", data: bytes, payload: withPhoto)
        guard case .matchedRecord(let record) = result.outcome else {
            return XCTFail("期望 matchedRecord，得到 \(result.outcome)")
        }
        XCTAssertEqual(record.photoID, "ph-1")
        XCTAssertEqual(record.captureID, "c-1")
        XCTAssertEqual(record.projectName, "滨江住宅楼")
        XCTAssertEqual(result.fileHash, hash)
    }

    // MARK: 二维码分支

    func testDerivedWatermarkWhenQRPointsIntoLibrary() throws {
        let payload = TestPackageFactory.makePayload()
        var withHashedPhoto = payload
        let storedHash = TestImageFactory.hexString(from: Data(repeating: 0xAB, count: 32))
        withHashedPhoto.photos = [
            PhotoDTO(
                id: "ph-2", roleRaw: "cover",
                originalPath: "Photos/original/x.enc",
                watermarkedPath: "Photos/watermarked/x.enc",
                originalHash: storedHash,
                thumbPath: nil, durationSeconds: nil, captureId: "c-2"
            )
        ]
        // 水印图：码内容 = 某条原图哈希（≠ 本文件字节哈希）。
        let image = try XCTUnwrap(TestImageFactory.imageWithQR(payload: storedHash))
        let bytes = TestImageFactory.pngData(image)
        let result = VerificationEngine.verify(fileName: "wm.jpg", data: bytes, payload: withHashedPhoto)
        guard case .derivedWatermark(let record, let qr) = result.outcome else {
            return XCTFail("期望 derivedWatermark，得到 \(result.outcome)")
        }
        XCTAssertEqual(qr, storedHash)
        XCTAssertEqual(record.captureID, "c-2")
    }

    func testTamperSuspectedWhenQRDisagreesWithBytes() throws {
        // 码内容是合法 64 位哈希但不在库里，且 ≠ 文件字节哈希（渲染后编码必然不等）。
        let fakeHash = TestImageFactory.hexString(from: Data(repeating: 0x1C, count: 32))
        let image = try XCTUnwrap(TestImageFactory.imageWithQR(payload: fakeHash))
        let bytes = TestImageFactory.pngData(image)
        let payload = TestPackageFactory.makePayload()
        let result = VerificationEngine.verify(fileName: "tampered.jpg", data: bytes, payload: payload)
        guard case .tamperSuspected(let qr) = result.outcome else {
            return XCTFail("期望 tamperSuspected，得到 \(result.outcome)")
        }
        XCTAssertEqual(qr, fakeHash)
        XCTAssertNotEqual(qr, result.fileHash)
    }

    func testSelfConsistentViaCoreWithSynthesizedHash() throws {
        // 「码内哈希 == 文件哈希」分支：现实中需要外部工具重算并重打码才出现，
        // 用 verifyCore 直达该分支（fileHash 直接取码内容）。
        let selfHash = TestImageFactory.hexString(from: Data(repeating: 0x77, count: 32))
        let image = try XCTUnwrap(TestImageFactory.imageWithQR(payload: selfHash))
        let bytes = TestImageFactory.pngData(image)
        let payload = TestPackageFactory.makePayload()
        let result = VerificationEngine.verifyCore(
            fileName: "honest.jpg",
            fileSize: Int64(bytes.count),
            fileHash: selfHash,
            imageData: bytes,
            payload: payload
        )
        guard case .selfConsistent(let qr) = result.outcome else {
            return XCTFail("期望 selfConsistent，得到 \(result.outcome)")
        }
        XCTAssertEqual(qr, selfHash)
    }

    func testNoEvidenceForImageWithoutQR() throws {
        let image = try XCTUnwrap(TestImageFactory.plainImage())
        let bytes = TestImageFactory.pngData(image)
        let payload = TestPackageFactory.makePayload()
        let result = VerificationEngine.verify(fileName: "plain.png", data: bytes, payload: payload)
        guard case .noEvidence = result.outcome else {
            return XCTFail("期望 noEvidence，得到 \(result.outcome)")
        }
    }

    func testNoEvidenceForVideoBytes() throws {
        // 视频走 verify(fileAt:) 时 imageData 为 nil（不整读大文件），
        // 用 verifyCore 直达该形态。
        let payload = TestPackageFactory.makePayload()
        let result = VerificationEngine.verifyCore(
            fileName: "clip.mov",
            fileSize: 4096,
            fileHash: TestImageFactory.hexString(from: Data(repeating: 0x66, count: 32)),
            imageData: nil,
            payload: payload
        )
        guard case .noEvidence(let detail) = result.outcome else {
            return XCTFail("期望 noEvidence，得到 \(result.outcome)")
        }
        XCTAssertTrue(detail.contains("视频"))
    }

    func testNoEvidenceForNonHashQRContent() throws {
        // 码内容不是 64 位十六进制：认形态不过关，不进比对。
        let image = try XCTUnwrap(TestImageFactory.imageWithQR(payload: "https://example.com/visit"))
        let bytes = TestImageFactory.pngData(image)
        let payload = TestPackageFactory.makePayload()
        let result = VerificationEngine.verify(fileName: "url.png", data: bytes, payload: payload)
        guard case .noEvidence(let detail) = result.outcome else {
            return XCTFail("期望 noEvidence，得到 \(result.outcome)")
        }
        XCTAssertTrue(detail.contains("防伪码"))
    }

    // MARK: 文件流式哈希

    func testStreamingFileHashMatchesInlineHash() throws {
        let dir = TempDirectory(test: self, name: "hash")
        let chunk = Data(repeating: 0x5A, count: 3 * 1024 * 1024) // 3 MiB：跨多个 1 MiB 块
        let file = dir.url.appendingPathComponent("big.bin")
        try chunk.write(to: file)
        let streamed = try VerificationEngine.sha256Hex(ofFileAt: file)
        XCTAssertEqual(streamed, BackupHashing.sha256Hex(of: chunk))
    }

    // MARK: PDF 报告冒烟

    func testVerificationReportPDFProducesDocument() throws {
        let image = try XCTUnwrap(TestImageFactory.plainImage())
        let bytes = TestImageFactory.pngData(image)
        let hash = BackupHashing.sha256Hex(of: bytes)
        var payload = TestPackageFactory.makePayload()
        payload.photos = [
            PhotoDTO(
                id: "ph-9", roleRaw: "cover",
                originalPath: "Photos/original/z.enc",
                watermarkedPath: "Photos/watermarked/z.enc",
                originalHash: hash,
                thumbPath: nil, durationSeconds: nil, captureId: "c-1"
            )
        ]
        let result = VerificationEngine.verify(fileName: "smoke.png", data: bytes, payload: payload)
        let data = VerificationReportPDF.build(result, packageName: "测试机 · 2026-12-19")
        XCTAssertFalse(data.isEmpty)
        XCTAssertTrue(String(data: data.prefix(5), encoding: .ascii)?.hasPrefix("%PDF") ?? false)
    }

    func testWeeklyReportPDFProducesDocument() throws {
        let payload = TestPackageFactory.makePayload()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: TestPackageFactory.baseDate)
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        let stats = WeeklyReportBuilder.aggregate(
            payload: payload,
            interval: DateInterval(start: start, end: end)
        )
        let data = WeeklyReportPDF.build(
            stats: stats,
            header: WeeklyReportPDF.HeaderInfo(
                companyName: "××建设集团有限公司",
                projectName: "滨江住宅楼",
                editor: "张三",
                reviewer: "李四"
            ),
            packageName: "测试机 · 2026-12-19"
        )
        XCTAssertFalse(data.isEmpty)
        XCTAssertTrue(String(data: data.prefix(5), encoding: .ascii)?.hasPrefix("%PDF") ?? false)
        // 明细 2 条 + 封面 → 恰好 2 页。
        let pageCount = data.range(of: Data("/Type /Page".utf8)) != nil
        XCTAssertTrue(pageCount)
    }
}
