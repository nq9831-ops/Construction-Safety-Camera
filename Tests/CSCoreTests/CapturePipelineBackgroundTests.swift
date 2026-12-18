import XCTest
import SwiftData
import CryptoKit
import CoreGraphics
@testable import CSCore

/// 「prepare 后台跑、insert 主线程插」的重构约束：
/// prepare 不需要 ModelContext、prepare+insert 与 run 结果等价、失败不留悬空文件。
@MainActor
final class CapturePipelineBackgroundTests: XCTestCase {

    // XCTest 的 setUpWithError/tearDownWithError 是 nonisolated 入口，进不了
    // MainActor——这些夹具只在单个用例生命周期内使用，按仓库惯例 opt out。
    nonisolated(unsafe) private var base: URL!
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var thumbRoot: URL!
    nonisolated(unsafe) private var crypto: FileCrypto!
    nonisolated(unsafe) private var store: FileStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-pipeline-bg-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Documents", isDirectory: true)
        thumbRoot = base.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbRoot, withIntermediateDirectories: true)
        crypto = try FileCrypto(keyData: Data(repeating: 0x2A, count: 32))
        store = FileStore(rootURL: root)
    }

    override func tearDownWithError() throws {
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    private func makeJPEGData(width: Int = 960, height: Int = 720) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.75, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        return try ThumbnailRenderer().jpegData(from: image, quality: 0.9)
    }

    private func makeInput(data: Data) -> CaptureInput {
        CaptureInput(
            originalData: data,
            categoryId: "hazard",
            itemName: "临边防护缺失",
            projectId: "p-1",
            siteId: "s-1",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼东侧",
            capturedAt: Date(timeIntervalSince1970: 1_765_000_000),
            lat: 31.23, lng: 121.47,
            altitude: 12,
            locationAccuracy: 5,
            watermarkFields: [WatermarkField(label: "时间", value: "2026-12-14 14:32")],
            isArchived: false
        )
    }

    /// prepare 是 nonisolated 的：全程不建 ModelContainer / ModelContext 也能独立完成
    /// 哈希、加密落盘与缩略图落盘，返回值携带入库所需的全部字段。
    func testPrepareWorksWithoutModelContext() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        let originalData = try makeJPEGData()

        let prepared = try pipeline.prepare(makeInput(data: originalData))

        XCTAssertEqual(
            prepared.originalHash,
            SHA256.hash(data: originalData).map { String(format: "%02x", $0) }.joined(),
            "哈希必须对编码后字节计算"
        )
        XCTAssertEqual(prepared.originalByteCount, originalData.count)
        XCTAssertGreaterThan(prepared.watermarkedByteCount, 0)
        XCTAssertTrue(prepared.originalRelPath.hasPrefix("Photos/original/"))
        XCTAssertTrue(prepared.watermarkedRelPath.hasPrefix("Photos/watermarked/"))
        XCTAssertTrue(prepared.thumbnailRelPath.hasPrefix("Caches/thumbs/"))

        XCTAssertTrue(try store.exists(relativePath: prepared.originalRelPath))
        XCTAssertTrue(try store.exists(relativePath: prepared.watermarkedRelPath))
        // 缩略图在 Caches 根下是明文 JPEG
        let thumbURL = thumbRoot.appendingPathComponent(
            ThumbnailRenderer.storagePath(fromAssetRelPath: prepared.thumbnailRelPath)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path))
    }

    /// prepare + insert 与 run 结果等价：实体字段、哈希、字节数、缩略图落盘逐项一致。
    /// （id 与落盘路径因 UUID 随机而不同，故按「同一份输入」核对含义而非字面值。）
    func testPreparePlusInsertMatchesRun() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)

        let data = try makeJPEGData(width: 800, height: 600)
        let runResult = try pipeline.run(makeInput(data: data), in: context)
        try context.save()

        let prepared = try pipeline.prepare(makeInput(data: data))
        let insertResult = pipeline.insert(prepared, input: makeInput(data: data), in: context)
        try context.save()

        // 同一份输入字节 → 哈希必然一致；路径结构与产物含义一致。
        XCTAssertEqual(prepared.originalHash, runResult.originalHash)
        XCTAssertEqual(insertResult.originalHash, runResult.originalHash)
        XCTAssertEqual(
            insertResult.originalRelPath.split(separator: "/").map { $0.hasSuffix(".enc") },
            runResult.originalRelPath.split(separator: "/").map { $0.hasSuffix(".enc") }
        )

        let captures = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(captures.count, 2, "两条记录都应已入库")
        let runCapture = try XCTUnwrap(captures.first { $0.id == runResult.captureId })
        let insertCapture = try XCTUnwrap(captures.first { $0.id == insertResult.captureId })
        XCTAssertEqual(insertCapture.categoryId, runCapture.categoryId)
        XCTAssertEqual(insertCapture.itemName, runCapture.itemName)
        XCTAssertEqual(insertCapture.projectId, runCapture.projectId)
        XCTAssertEqual(insertCapture.projectNameSnapshot, runCapture.projectNameSnapshot)
        XCTAssertEqual(insertCapture.siteNameSnapshot, runCapture.siteNameSnapshot)
        XCTAssertEqual(insertCapture.capturedAt, runCapture.capturedAt)
        XCTAssertEqual(insertCapture.lat, runCapture.lat)
        XCTAssertEqual(insertCapture.lng, runCapture.lng)
        XCTAssertEqual(insertCapture.isArchived, runCapture.isArchived)

        let runPhoto = try XCTUnwrap(runCapture.photos.first)
        let insertPhoto = try XCTUnwrap(insertCapture.photos.first)
        XCTAssertEqual(insertPhoto.originalHash, runPhoto.originalHash)
        XCTAssertEqual(insertPhoto.role, runPhoto.role)
        XCTAssertEqual(insertPhoto.watermarkedPath.isEmpty, runPhoto.watermarkedPath.isEmpty)

        func assets(of photo: Photo) -> [FileAssetKind: FileAsset] {
            Dictionary(uniqueKeysWithValues: photo.fileAssets.map { ($0.kind, $0) })
        }
        let runAssets = assets(of: runPhoto)
        let insertAssets = assets(of: insertPhoto)
        XCTAssertEqual(runAssets.count, 3)
        XCTAssertEqual(insertAssets.count, 3)
        XCTAssertEqual(insertAssets[.original]?.byteSize, runAssets[.original]?.byteSize)
        XCTAssertEqual(insertAssets[.watermarked]?.byteSize, runAssets[.watermarked]?.byteSize)
        XCTAssertEqual(insertAssets[.original]?.isEncrypted, true)
        XCTAssertEqual(insertAssets[.watermarked]?.isEncrypted, true)
        XCTAssertEqual(insertAssets[.thumb]?.isEncrypted, false)

        // 两张记录的缩略图都真实存在；解密原图可复算回输入字节。
        for photo in [runPhoto, insertPhoto] {
            let rel = try XCTUnwrap(photo.thumbPath)
            let url = thumbRoot.appendingPathComponent(ThumbnailRenderer.storagePath(fromAssetRelPath: rel))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "缩略图应已落盘：\(rel)")
        }
        XCTAssertEqual(
            try crypto.decrypt(try store.read(relPath: insertResult.originalRelPath)),
            data
        )
    }

    /// prepare 中途失败（缩略图落盘被同名文件挡住）时，已写入的原图与水印图必须被清理，
    /// 不留悬空文件。FileStore 建出的空目录不算悬空文件（下次写入会复用）。
    func testPrepareFailureCleansUpWrittenFiles() throws {
        // 把缩略图目录 `Caches/thumbs` 换成一个普通文件：createDirectory 必然失败，
        // 而失败点在原图与水印图已落盘之后——正好命中清理路径。
        try Data([0x00]).write(to: thumbRoot.appendingPathComponent("thumbs"))

        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        XCTAssertThrowsError(try pipeline.prepare(makeInput(data: try makeJPEGData())))

        let leftovers = try remainingFiles(under: root)
        XCTAssertTrue(leftovers.isEmpty, "失败后不应留下任何文件：\(leftovers.map(\.relativePath))")
    }

    /// 无法解码的输入必须在落盘前被拒绝（prepare 阶段即抛错，无文件写入）。
    func testPrepareRejectsUndecodableInputWithoutWriting() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        XCTAssertThrowsError(try pipeline.prepare(makeInput(data: Data([0x00, 0x01, 0x02, 0x03])))) { error in
            XCTAssertEqual(error as? CapturePipelineError, .undecodableOriginal)
        }
        let leftovers = try remainingFiles(under: root)
        XCTAssertTrue(leftovers.isEmpty)
    }

    /// 枚举根目录下残留的普通文件（不含目录本身）。
    private func remainingFiles(under root: URL) throws -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        )
        return (enumerator?.allObjects.compactMap { $0 as? URL } ?? []).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false
        }
    }
}
