import XCTest
import SwiftData
import ImageIO
import CryptoKit
import CoreGraphics
@testable import CSCore

@MainActor
final class CapturePipelineTests: XCTestCase {

    private var root: URL!
    private var thumbRoot: URL!
    private var crypto: FileCrypto!
    private var store: FileStore!
    private var context: ModelContext!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-pipeline-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Documents", isDirectory: true)
        thumbRoot = base.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbRoot, withIntermediateDirectories: true)

        crypto = try FileCrypto(keyData: Data(repeating: 0x2A, count: 32))
        store = FileStore(rootURL: root)

        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    private func makeJPEGData(width: Int = 960, height: Int = 720) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.75, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        return try ThumbnailRenderer().jpegData(from: image, quality: 0.9)
    }

    private func makePipeline() -> CapturePipeline {
        CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
    }

    /// 全链路：三份落盘物齐备，两份加密、一份明文缩略图。
    func testFullPipelineProducesEncryptedFilesAndPlainThumbnail() throws {
        let originalData = try makeJPEGData()
        let pipeline = makePipeline()

        let input = CaptureInput(
            originalData: originalData,
            categoryId: "hazard",
            itemName: "临边防护缺失",
            projectId: "p-1",
            siteId: "s-1",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼东侧",
            lat: 31.23, lng: 121.47,
            watermarkFields: [
                WatermarkField(label: "时间", value: "2026-12-14 14:32"),
                WatermarkField(label: "工程", value: "工地A"),
            ]
        )
        let result = try pipeline.run(input, in: context)
        try context.save()

        // ① 原图与水印图已落盘，且加密后的字节不等于明文（不能以 JPEG magic 开头）
        XCTAssertTrue(try store.exists(relativePath: result.originalRelPath))
        XCTAssertTrue(try store.exists(relativePath: result.watermarkedRelPath))
        let encOriginal = try store.read(relPath: result.originalRelPath)
        XCTAssertNotEqual(Array(encOriginal.prefix(2)), [0xFF, 0xD8], "加密落盘不应保留 JPEG 魔数")

        // ② 解密后能还原原图字节，且哈希可复算
        XCTAssertEqual(try crypto.decrypt(encOriginal), originalData)
        let recomputed = SHA256.hash(data: try crypto.decrypt(encOriginal))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(recomputed, result.originalHash, "哈希应可从落盘文件复算")

        // ③ 水印图解密后是有效 JPEG，且与原图字节不同（说明确实烧录了字段）
        let watermarkedData = try crypto.decrypt(try store.read(relPath: result.watermarkedRelPath))
        XCTAssertEqual(Array(watermarkedData.prefix(2)), [0xFF, 0xD8])
        XCTAssertNotEqual(watermarkedData, originalData, "合成后应与原图不同")

        // ④ 缩略图是**明文** JPEG，可被 ImageIO 直接解码，长边 512
        let thumbRel = try ThumbnailRenderer().relativePath(forPhotoId: result.photoId)
        let thumbURL = thumbRoot.appendingPathComponent(thumbRel)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path), "缩略图应写成明文文件")
        let thumbSource = try XCTUnwrap(CGImageSourceCreateWithURL(thumbURL as CFURL, nil))
        let thumbImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(thumbSource, 0, nil))
        XCTAssertEqual(max(thumbImage.width, thumbImage.height), 512)
    }

    /// 入库结构：一条 Capture 挂一张 Photo，Photo 挂三个 FileAsset，加密标记正确。
    func testPipelinePersistsEntitiesWithCorrectAssetFlags() throws {
        let pipeline = makePipeline()
        let input = CaptureInput(
            originalData: try makeJPEGData(width: 640, height: 480),
            categoryId: "daily_patrol",
            itemName: "日常巡查",
            projectNameSnapshot: "工地B",
            siteNameSnapshot: "1#楼",
            lat: 30.5, lng: 120.1,
            watermarkFields: [WatermarkField(label: "时间", value: "09:15")]
        )
        _ = try pipeline.run(input, in: context)
        try context.save()

        let captures = try context.fetch(FetchDescriptor<Capture>())
        XCTAssertEqual(captures.count, 1)
        let capture = try XCTUnwrap(captures.first)
        XCTAssertEqual(capture.itemName, "日常巡查")
        XCTAssertEqual(capture.projectNameSnapshot, "工地B", "快照字段写入拍摄时事实")
        XCTAssertEqual(capture.photos.count, 1)

        let photo = try XCTUnwrap(capture.photos.first)
        XCTAssertEqual(photo.fileAssets.count, 3)

        let byKind = Dictionary(uniqueKeysWithValues: photo.fileAssets.map { ($0.kind, $0) })
        XCTAssertEqual(byKind[.original]?.isEncrypted, true)
        XCTAssertEqual(byKind[.watermarked]?.isEncrypted, true)
        XCTAssertEqual(byKind[.thumb]?.isEncrypted, false, "缩略图按既有契约走明文")
        XCTAssertEqual(byKind[.thumb]?.relPath.hasPrefix("Caches/thumbs/"), true)
    }

    /// 无法解码的输入必须在落盘前被拒绝，不能留下半截文件。
    func testUndecodableInputIsRejectedBeforeWriting() throws {
        let pipeline = makePipeline()
        let input = CaptureInput(
            originalData: Data([0x00, 0x01, 0x02, 0x03]),
            categoryId: "hazard",
            itemName: "坏图",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "1#楼",
            lat: 0, lng: 0,
            watermarkFields: []
        )
        XCTAssertThrowsError(try pipeline.run(input, in: context)) { error in
            XCTAssertEqual(error as? CapturePipelineError, .undecodableOriginal)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 0, "失败不应留下实体")
    }
}
