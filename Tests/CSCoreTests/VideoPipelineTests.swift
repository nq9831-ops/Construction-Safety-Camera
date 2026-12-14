import XCTest
import SwiftData
import CryptoKit
@testable import CSCore

/// 视频记录的落盘管线测试。
///
/// 视频与照片共用同一套「加密落盘 + 台账记录」契约，区别只有两点：
/// 没有水印图（视频不做烧录），多一个时长字段。所以判据也照照片那套来：
/// 密文可解回原字节、哈希对编码后字节算、缩略图明文落 Caches。
@MainActor
final class VideoPipelineTests: XCTestCase {

    private var base: URL!
    private var store: FileStore!
    private var crypto: FileCrypto!
    private var context: ModelContext!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        store = FileStore(rootURL: base.appendingPathComponent("Documents", isDirectory: true))
        crypto = try FileCrypto(keyData: Data(repeating: 7, count: 32))
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    private func makeInput(
        videoBytes: Data = Data(repeating: 0xAB, count: 2048),
        duration: Double = 12.5
    ) -> VideoInput {
        VideoInput(
            videoData: videoBytes,
            thumbnailJPEG: Data(repeating: 0x11, count: 128),
            durationSeconds: duration,
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "吊篮未验收",
            projectId: nil,
            siteId: nil,
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼",
            capturedAt: Date(timeIntervalSince1970: 1_765_000_000),
            lat: 31.2,
            lng: 121.4,
            addressCache: "上海市",
            note: nil
        )
    }

    /// 记录要建成「一条 Capture + 一张 role=video 的 Photo」，并带时长。
    func testPersistCreatesVideoRecordWithDuration() throws {
        let pipeline = VideoPipeline(store: store, crypto: crypto)
        let result = try pipeline.persist(makeInput(), in: context)
        try context.save()

        let captures = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(captures.count, 1)
        let photo = try XCTUnwrap(captures.first?.photos.first)
        XCTAssertEqual(photo.role, .video)
        XCTAssertEqual(photo.durationSeconds, 12.5)
        XCTAssertEqual(photo.id, result.photoId)
        XCTAssertEqual(captures.first?.photos.count, 1, "一个视频一条记录，不拆多图")
    }

    /// 视频必须加密落盘，且能解回原字节。
    func testVideoIsEncryptedAndDecryptable() throws {
        let bytes = Data((0..<1024).map { UInt8($0 % 251) })
        let pipeline = VideoPipeline(store: store, crypto: crypto)
        let result = try pipeline.persist(makeInput(videoBytes: bytes), in: context)

        let cipher = try store.read(relPath: result.videoRelPath)
        XCTAssertNotEqual(cipher, bytes, "落盘的必须是密文")
        XCTAssertEqual(try crypto.decrypt(cipher), bytes, "必须能解回原字节")
    }

    /// 哈希对**编码后字节**算，且与同算法独立计算结果一致。
    func testHashMatchesEncodedBytes() throws {
        let bytes = Data(repeating: 0x5A, count: 4096)
        let pipeline = VideoPipeline(store: store, crypto: crypto)
        try pipeline.persist(makeInput(videoBytes: bytes), in: context)

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first)
        let photo = try XCTUnwrap(capture.photos.first)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(photo.originalHash, expected)
    }

    /// 缩略图是明文，落在 Caches/thumbs 下（台账滚动时才不用逐条解密）。
    func testThumbnailIsWrittenPlaintext() throws {
        let pipeline = VideoPipeline(store: store, crypto: crypto)
        let result = try pipeline.persist(makeInput(), in: context)

        let storageRel = ThumbnailRenderer.storagePath(fromAssetRelPath: result.thumbnailRelPath)
        let url = URL.cachesDirectory.appendingPathComponent(storageRel)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "缩略图应已落盘")
        XCTAssertEqual(try Data(contentsOf: url), Data(repeating: 0x11, count: 128), "缩略图应原样写入")
    }
}
