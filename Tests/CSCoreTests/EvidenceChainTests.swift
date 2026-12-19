import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import CSCore

/// 证据链（哈希链）领域层测试：
/// 存量锚点 + 增量段两段链、追加、篡改/缺失/乱序/新增检测、持久化与 manifest 兼容。
@MainActor
final class EvidenceChainTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var rootURL: URL!
    private var store: FileStore!
    private var crypto: FileCrypto!

    override func setUpWithError() throws {
        try super.setUpWithError()
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = container.mainContext
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("evidence-chain-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        store = FileStore(rootURL: rootURL)
        crypto = try FileCrypto(keyData: FileCrypto.generateKeyData())
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
        container = nil
        context = nil
        store = nil
        crypto = nil
        try super.tearDownWithError()
    }

    // MARK: - 夹具

    /// 插入一条带照片与加密原图文件的记录，返回其媒体哈希（明文 SHA-256）。
    @discardableResult
    private func insertCapture(
        id: String,
        plaintext: String,
        capturedAt: Date = Date(timeIntervalSince1970: 1_760_000_000),
        writeFile: Bool = true
    ) throws -> String {
        let plain = Data(plaintext.utf8)
        let hash = EvidenceChainHasher.sha256Hex(plain)
        let relPath = "Photos/original/\(id).enc"
        if writeFile {
            try store.write(try crypto.encrypt(plain), to: relPath)
        }
        let capture = Capture(
            id: id,
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "检查项-\(id)",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "基坑",
            capturedAt: capturedAt,
            lat: 24.79,
            lng: 118.08
        )
        let photo = Photo(
            id: "photo-\(id)",
            role: .cover,
            originalPath: relPath,
            watermarkedPath: "Photos/watermarked/\(id).enc",
            originalHash: hash
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture
        try context.save()
        return hash
    }

    private func makeService() -> EvidenceChainService {
        EvidenceChainService(store: store)
    }

    // MARK: - 存量锚点 + 增量段

    func testFirstSyncBuildsLegacyAnchorSortedById() throws {
        // 故意乱序插入：锚点必须按 captureId 升序拼接。
        let hashB = try insertCapture(id: "cap-b", plaintext: "media-b")
        let hashA = try insertCapture(id: "cap-a", plaintext: "media-a")

        let service = makeService()
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        let expectedAnchor = EvidenceChainHasher.sha256Hex(hashA + hashB)
        XCTAssertEqual(state.anchor, expectedAnchor)
        XCTAssertEqual(state.head, expectedAnchor, "无增量时链头等于存量锚点")
        XCTAssertEqual(state.legacyCount, 2)
        XCTAssertEqual(state.incrementalCount, 0)
        XCTAssertEqual(state.totalCount, 2)
        XCTAssertEqual(state.anchorRecords.map(\.captureId), ["cap-a", "cap-b"])
        XCTAssertNotNil(state.checksum)

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.isValid, "初始两段链应完整：\(report.findings)")
        XCTAssertEqual(report.head, expectedAnchor)
    }

    func testEmptyLibraryAnchorIsSha256OfEmptyBytes() throws {
        let service = makeService()
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        XCTAssertEqual(state.anchor, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(state.head, state.anchor)
        XCTAssertEqual(state.totalCount, 0)
        XCTAssertTrue(try service.verify(in: context, crypto: crypto).isValid)
    }

    func testIncrementalSegmentChainsFromAnchor() throws {
        let hashA = try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let first = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        XCTAssertEqual(first.anchor, EvidenceChainHasher.sha256Hex(hashA))

        let hashC = try insertCapture(
            id: "cap-c", plaintext: "new-c",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_200)
        )
        let second = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))

        XCTAssertEqual(second.anchor, first.anchor, "存量锚点首次确定后不再变化")
        XCTAssertEqual(second.entries.count, 1)
        let entry = second.entries[0]
        let expectedChain = EvidenceChainHasher.sha256Hex(hashC + first.anchor)
        XCTAssertEqual(entry.sequence, 1)
        XCTAssertEqual(entry.captureId, "cap-c")
        XCTAssertEqual(entry.mediaHash, hashC)
        XCTAssertEqual(entry.previousHash, first.anchor)
        XCTAssertEqual(entry.chainHash, expectedChain)
        XCTAssertEqual(second.head, expectedChain)
        XCTAssertEqual(second.totalCount, 2)

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.isValid, "存量锚点 + 增量段应完整：\(report.findings)")
        XCTAssertEqual(report.legacyCount, 1)
        XCTAssertEqual(report.incrementalCount, 1)
        XCTAssertEqual(report.head, expectedChain)
    }

    func testMultipleNewCapturesAppendInDeterministicOrder() throws {
        let hashA = try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let first = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        // 同一拍摄时刻两条记录：按 id 升序追加。
        let hashD = try insertCapture(
            id: "cap-d", plaintext: "new-d",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_500)
        )
        let hashB = try insertCapture(
            id: "cap-b", plaintext: "new-b",
            capturedAt: Date(timeIntervalSince1970: 1_760_000_400)
        )
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_600))

        XCTAssertEqual(state.anchor, first.anchor)
        XCTAssertEqual(state.entries.map(\.captureId), ["cap-b", "cap-d"], "按 capturedAt 升序追加")
        let h1 = EvidenceChainHasher.sha256Hex(hashB + state.anchor)
        let h2 = EvidenceChainHasher.sha256Hex(hashD + h1)
        XCTAssertEqual(state.entries[0].chainHash, h1)
        XCTAssertEqual(state.entries[1].previousHash, h1)
        XCTAssertEqual(state.entries[1].chainHash, h2)
        XCTAssertEqual(state.head, h2)
        XCTAssertEqual(hashA, EvidenceChainMedia.mediaHash(of: try context.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-a" }!))
        XCTAssertTrue(try service.verify(in: context, crypto: crypto).isValid)
    }

    // MARK: - 篡改 / 缺失 / 乱序 / 新增

    func testTamperedIncrementalMediaHashDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))

        // 篡改库里的 originalHash
        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-c" })
        capture.photos.first?.originalHash = String(repeating: "0", count: 64)
        try context.save()

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.findings.contains {
            if case .recordAltered(let id, _, _) = $0 { return id == "cap-c" }
            return false
        }, "应识别增量记录媒体哈希被改：\(report.findings)")
    }

    func testTamperedLegacyMediaHashDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-a" })
        capture.photos.first?.originalHash = String(repeating: "1", count: 64)
        try context.save()

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains {
            if case .anchorRecordAltered(let id, _, _) = $0 { return id == "cap-a" }
            return false
        }, "应识别存量记录被改：\(report.findings)")
    }

    func testTamperedMediaFileBytesDetectedWithCrypto() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))

        // 不改数据库，直接替换磁盘上的加密原图（换成另一份明文字节）。
        let forged = try crypto.encrypt(Data("forged-bytes".utf8))
        try store.write(forged, to: "Photos/original/cap-c.enc")

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains {
            if case .recordAltered(let id, _, let actual) = $0 {
                return id == "cap-c" && actual == EvidenceChainHasher.sha256Hex(Data("forged-bytes".utf8))
            }
            return false
        }, "解密后复算应发现磁盘字节被改：\(report.findings)")
    }

    func testMissingCaptureRecordDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first { $0.id == "cap-c" })
        context.delete(capture)
        try context.save()

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains(.recordMissing(captureId: "cap-c")), "\(report.findings)")
    }

    func testMissingMediaFileDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        try store.delete(relativePath: "Photos/original/cap-a.enc")

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains {
            if case .mediaFileMissing(let id, let path) = $0 {
                return id == "cap-a" && path == "Photos/original/cap-a.enc"
            }
            return false
        }, "应识别缺文件：\(report.findings)")
    }

    func testReorderedEntriesDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-b", plaintext: "new-b", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_300))
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_400))
        XCTAssertEqual(state.entries.count, 2)

        // 交换两条增量记录顺序后重新保存（checksum 合法，但链序断裂）。
        var reordered = state
        reordered.entries.swapAt(0, 1)
        try service.saveState(reordered)

        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.findings.contains {
            if case .orderBroken = $0 { return true }
            return false
        }, "应识别链序断裂：\(report.findings)")
    }

    func testStateFileTamperDetected() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        // 直接改状态文件里的 anchor，不更新 checksum。
        let url = rootURL.appendingPathComponent(EvidenceChainService.stateRelPath)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        object["anchor"] = String(repeating: "a", count: 64)
        let tampered = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try tampered.write(to: url, options: .atomic)

        XCTAssertThrowsError(try service.loadState()) { error in
            guard case EvidenceChainError.stateIntegrityFailed = error else {
                return XCTFail("应报 stateIntegrityFailed，实际：\(error)")
            }
        }
        let report = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains {
            if case .stateIntegrityFailed = $0 { return true }
            return false
        }, "\(report.findings)")
        XCTAssertTrue(report.findings.contains {
            if case .anchorDigestMismatch = $0 { return true }
            return false
        }, "锚点与明细复算不一致也应报告：\(report.findings)")

        // 同步遇到被改的状态必须拒绝覆盖，不静默洗白。
        XCTAssertThrowsError(try service.sync(in: context))
        XCTAssertEqual(state.checksum, try service.loadState(validateChecksum: false).checksum)
    }

    func testUnlinkedNewCaptureDetectedUntilSync() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        try insertCapture(id: "cap-new", plaintext: "new", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        let before = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(before.findings.contains(.unlinkedCapture(captureId: "cap-new")), "\(before.findings)")

        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))
        let after = try service.verify(in: context, crypto: crypto)
        XCTAssertTrue(after.isValid, "同步后应完整：\(after.findings)")
    }

    // MARK: - 持久化 / 往返

    func testStatePersistsAndReloads() throws {
        let hashA = try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let saved = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))

        let reloaded = try makeService().loadState()
        XCTAssertEqual(reloaded, saved)
        XCTAssertEqual(reloaded.anchor, EvidenceChainHasher.sha256Hex(hashA))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent(EvidenceChainService.stateRelPath).path
        ))
    }

    // MARK: - manifest 兼容 / 往返

    func testOldManifestWithoutEvidenceChainDecodesAndOmitsKey() throws {
        let legacyJSON = """
        {
          "appVersion" : "0.1.0 (1)",
          "createdAt" : "2025-10-09T09:18:20Z",
          "deviceName" : "old-iphone",
          "files" : [],
          "formatVersion" : 1,
          "recordCount" : 3
        }
        """
        let manifest = try BackupManifest.decode(from: Data(legacyJSON.utf8))
        XCTAssertNil(manifest.evidenceChain)
        XCTAssertEqual(manifest.formatVersion, 1)

        // nil 时不编码 evidenceChain 键，旧包/既有向量字节形态不受影响。
        let encoded = try manifest.encoded()
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(text.contains("evidenceChain"))
    }

    func testManifestWithEvidenceChainRoundTrips() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        _ = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))
        let summary = state.summary

        let manifest = BackupManifest(
            createdAt: Date(timeIntervalSince1970: 1_760_000_400),
            deviceName: "iPhone 王工",
            appVersion: "0.1.0 (1)",
            recordCount: 4,
            files: [],
            evidenceChain: summary
        )
        let data = try manifest.encoded()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let chain = try XCTUnwrap(json["evidenceChain"] as? [String: Any])
        XCTAssertEqual(chain["algorithm"] as? String, "SHA-256")
        XCTAssertEqual(chain["anchor"] as? String, state.anchor)
        XCTAssertEqual(chain["head"] as? String, state.head)
        XCTAssertEqual(chain["count"] as? Int, 2)
        XCTAssertEqual(json["formatVersion"] as? Int, 1, "追加字段不 bump formatVersion")

        let decoded = try BackupManifest.decode(from: data)
        XCTAssertEqual(decoded, manifest)
        XCTAssertEqual(decoded.evidenceChain, summary)
        XCTAssertEqual(decoded.evidenceChain?.legacyCount, 1)
        XCTAssertEqual(decoded.evidenceChain?.orderedCaptureIds, ["cap-a", "cap-c"])
    }

    func testSummaryOmitsNilOptionalKeys() throws {
        let summary = EvidenceChainSummary(
            anchor: String(repeating: "a", count: 64),
            head: String(repeating: "b", count: 64),
            count: 1,
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
        let data = try JSONEncoder.iso8601.encode(summary)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["legacyCount"])
        XCTAssertNil(json["orderedCaptureIds"])
        XCTAssertEqual(json["algorithm"] as? String, "SHA-256")
    }

    // MARK: - 备份恢复重建

    func testRestoreRebuildsStateFromManifestSummary() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        try insertCapture(id: "cap-b", plaintext: "legacy-b")
        let source = makeService()
        _ = try source.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        try insertCapture(id: "cap-c", plaintext: "new-c", capturedAt: Date(timeIntervalSince1970: 1_760_000_200))
        let sourceState = try source.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_300))
        let summary = sourceState.summary

        // 模拟新设备：全新库 + 全新链状态目录，恢复后的 Capture 已在库中。
        let otherRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("evidence-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherStore = FileStore(rootURL: otherRoot)
        let otherContainer = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let otherContext = otherContainer.mainContext
        for (id, plain) in [("cap-a", "legacy-a"), ("cap-b", "legacy-b"), ("cap-c", "new-c")] {
            let capture = Capture(
                id: id,
                categoryId: BuiltInCategory.dailyPatrol.rawValue,
                itemName: id,
                projectNameSnapshot: "工地A",
                siteNameSnapshot: "基坑",
                lat: 0, lng: 0
            )
            let photo = Photo(
                id: "photo-\(id)",
                originalPath: "Photos/original/\(id).enc",
                watermarkedPath: "",
                originalHash: EvidenceChainHasher.sha256Hex(Data(plain.utf8))
            )
            otherContext.insert(capture)
            otherContext.insert(photo)
            photo.capture = capture
        }
        try otherContext.save()

        let target = EvidenceChainService(store: otherStore)
        let restored = try target.restore(
            from: summary,
            in: otherContext,
            now: Date(timeIntervalSince1970: 1_760_000_900)
        )
        XCTAssertEqual(restored.anchor, sourceState.anchor)
        XCTAssertEqual(restored.head, sourceState.head)
        XCTAssertEqual(restored.anchorRecords, sourceState.anchorRecords)
        XCTAssertEqual(restored.entries, sourceState.entries)
        XCTAssertEqual(restored.totalCount, 3)

        // 恢复后的链状态可正常加载且校验通过（checkMediaFiles=false：新设备没有媒体文件）。
        let report = try target.verify(against: summary, in: otherContext, checkMediaFiles: false)
        XCTAssertTrue(report.isValid, "恢复后对照 manifest 摘要应一致：\(report.findings)")
    }

    func testRestoreRejectsSummaryWithWrongHead() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        var summary = state.summary
        summary.head = String(repeating: "f", count: 64)

        let otherRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("evidence-restore-bad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let target = EvidenceChainService(store: FileStore(rootURL: otherRoot))
        XCTAssertThrowsError(try target.restore(from: summary, in: context))
    }

    func testVerifyAgainstManifestDetectsHeadMismatch() throws {
        try insertCapture(id: "cap-a", plaintext: "legacy-a")
        let service = makeService()
        let state = try service.sync(in: context, now: Date(timeIntervalSince1970: 1_760_000_100))
        var summary = state.summary
        summary.head = String(repeating: "c", count: 64)

        let report = try service.verify(against: summary, in: context, crypto: crypto)
        XCTAssertTrue(report.findings.contains {
            if case .manifestMismatch(let field, _, _) = $0 { return field == "head" }
            return false
        }, "\(report.findings)")
    }
}

private extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
