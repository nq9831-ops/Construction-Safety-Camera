import XCTest
import SwiftData
import CoreGraphics
@testable import CSCore

/// 批量重烧水印的语义测试。
///
/// 重烧是这条产品线里唯一会**改写已存在像素**的操作，所以判据必须死：
/// 1. 水印图变了；2. 原图一个字节都不能动；3. 每次重烧都留审计。
/// 少任何一条，都不该被允许上线。
@MainActor
final class WatermarkRebakerTests: XCTestCase {

    private var base: URL!
    private var cacheRoot: URL!
    private var store: FileStore!
    private var crypto: FileCrypto!
    private var context: ModelContext!
    private let thumbnails = ThumbnailRenderer()

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("rebake-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        store = FileStore(rootURL: base.appendingPathComponent("Documents", isDirectory: true))
        // 缩略图写在 Caches/ 而不是 Documents/ 下——与生产同构，
        // 路径传错时这条测试能直接抓住。
        cacheRoot = base.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        crypto = try FileCrypto(keyData: Data(repeating: 9, count: 32))
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    private func makeImage(color: CGColor) throws -> CGImage {
        let context = CGContext(
            data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        return context.makeImage()!
    }

    /// 造一条带真实原图密文与「旧水印」占位密文的记录。
    private func makeCapture(role: PhotoRole = .cover) throws -> Capture {
        let captureId = UUID().uuidString
        let image = try makeImage(color: CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        let originalJPEG = try thumbnails.jpegData(from: image)

        let originalRel = "Photos/original/\(captureId).enc"
        let watermarkedRel = "Photos/watermarked/\(captureId).enc"
        try store.write(try crypto.encrypt(originalJPEG), to: originalRel)
        try store.write(try crypto.encrypt(Data("OLD-WATERMARK".utf8)), to: watermarkedRel)

        let capture = Capture(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼东侧",
            lat: 31.23,
            lng: 121.47,
            addressCache: "上海市浦东新区"
        )
        let photo = Photo(
            role: role,
            originalPath: originalRel,
            watermarkedPath: watermarkedRel,
            originalHash: nil,
            thumbPath: nil
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        // 图库网格显示的是缩略图（独立文件）。给它写一张「旧缩略图」，
        // 才能验证重烧也把它一并刷新——否则网格里看到的仍是旧图。
        let thumbRel = try thumbnails.assetRelPath(forPhotoId: photo.id)
        photo.thumbPath = thumbRel
        if let oldThumb = thumbnails.makeThumbnail(from: image) {
            try thumbnails.writeJPEG(oldThumb, forPhotoId: photo.id, rootURL: cacheRoot)
        }
        return capture
    }

    private func watermarkedBytes(_ capture: Capture) throws -> Data {
        let rel = try XCTUnwrap(capture.photos.first?.watermarkedPath)
        return try crypto.decrypt(try store.read(relPath: rel))
    }

    // MARK: - 测试

    func testRebakeRewritesWatermark() throws {
        let capture = try makeCapture()
        let rebaker = WatermarkRebaker(store: store, crypto: crypto, thumbnails: thumbnails)

        XCTAssertTrue(
            try rebaker.rebake(
                capture,
                inspectorName: "张三",
                layout: WatermarkLayout(),
                in: context
            )
        )

        let after = try watermarkedBytes(capture)
        XCTAssertNotEqual(after, Data("OLD-WATERMARK".utf8), "水印图必须被重新生成")
        XCTAssertGreaterThan(after.count, 100, "重烧结果应是一张图，而不是占位文本")
    }

    /// 图库网格显示的是缩略图（独立文件）。若重烧只覆写水印图而不重建缩略图，
    /// 用户回到网格看到的还是旧图——会直接判定功能坏了。
    func testRebakeRefreshesThumbnail() throws {
        let capture = try makeCapture()
        let photo = try XCTUnwrap(capture.photos.first)
        let thumbRel = try XCTUnwrap(photo.thumbPath)
        // thumbPath 是落库形态（带 `Caches/` 前缀），文件实际在缓存根之下。
        let storageRel = ThumbnailRenderer.storagePath(fromAssetRelPath: thumbRel)
        let url = cacheRoot.appendingPathComponent(storageRel)
        let before = try Data(contentsOf: url)

        try WatermarkRebaker(
            store: store, crypto: crypto, thumbnails: thumbnails, thumbRootURL: cacheRoot
        )
        .rebake(capture, inspectorName: "张三", layout: WatermarkLayout(), in: context)

        let after = try Data(contentsOf: url)
        XCTAssertNotEqual(before, after, "缩略图必须随水印重建，否则网格里看到的还是旧图")
    }

    /// 最硬的一条：原图是取证底片，重烧只碰水印副本。
    func testOriginalBytesStayUntouched() throws {
        let capture = try makeCapture()
        let originalRel = try XCTUnwrap(capture.photos.first?.originalPath)
        let before = try store.read(relPath: originalRel)

        try WatermarkRebaker(store: store, crypto: crypto, thumbnails: thumbnails)
            .rebake(capture, inspectorName: "张三", layout: WatermarkLayout(), in: context)

        let after = try store.read(relPath: originalRel)
        XCTAssertEqual(before, after, "原图密文必须逐字节不变")
    }

    func testRebakeWritesAuditTrail() throws {
        let capture = try makeCapture()
        try WatermarkRebaker(store: store, crypto: crypto, thumbnails: thumbnails)
            .rebake(capture, inspectorName: "张三", layout: WatermarkLayout(), in: context)

        let log = try XCTUnwrap(capture.auditLogs.first { $0.field == "watermarkRebaked" })
        XCTAssertEqual(log.action, .edit)
        XCTAssertNil(log.fromValue)
        XCTAssertNotNil(log.toValue, "重烧要记下当时的拍摄人/时间，便于解释像素为何与初版不同")
    }

    /// 视频没有水印图，不该被重烧，也不该留一条假审计。
    func testVideoRecordIsSkipped() throws {
        let capture = try makeCapture(role: .video)
        let rebaker = WatermarkRebaker(store: store, crypto: crypto, thumbnails: thumbnails)

        XCTAssertFalse(
            try rebaker.rebake(capture, inspectorName: "张三", layout: WatermarkLayout(), in: context)
        )
        XCTAssertTrue(capture.auditLogs.isEmpty)
    }

    /// 原图丢失（文件被删/密钥变了）时不该抛崩整个批量任务，而是返回 false。
    func testMissingOriginalReturnsFalse() throws {
        let capture = try makeCapture()
        let rel = try XCTUnwrap(capture.photos.first?.originalPath)
        try store.delete(relativePath: rel)

        let raker = WatermarkRebaker(store: store, crypto: crypto, thumbnails: thumbnails)
        XCTAssertFalse(
            try raker.rebake(capture, inspectorName: "张三", layout: WatermarkLayout(), in: context)
        )
    }
}
