import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import CSCore

final class ThumbnailTests: XCTestCase {

    // MARK: - 夹具

    /// 生成一张 8bpc sRGB 位图：上半红、下半蓝（用于检测垂直翻转），
    /// 或整幅纯色（`topIsRed: false` 时用同样两色便于取样）。
    private func makeImage(width: Int, height: Int, topIsRed: Bool = true) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let upper = topIsRed
            ? CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
            : CGColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)
        let lower = topIsRed
            ? CGColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)
            : CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)

        context.setFillColor(upper)
        context.fill(CGRect(x: 0, y: CGFloat(height) / 2, width: CGFloat(width), height: CGFloat(height) / 2))
        context.setFillColor(lower)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height) / 2))
        return context.makeImage()
    }

    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumbs-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 读取位图原始字节里的一个像素（r, g, b）。y = 0 是图像数据首行。
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int)? {
        guard let provider = image.dataProvider, let cfData = provider.data else { return nil }
        let data = cfData as Data
        let bytesPerPixel = image.bitsPerPixel / 8
        let offset = y * image.bytesPerRow + x * bytesPerPixel
        guard bytesPerPixel >= 3, offset + 2 < data.count else { return nil }
        return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
    }

    // MARK: - 降采样尺寸

    func testLandscapeLongEdgeClampedAndAspectKept() throws {
        let source = try XCTUnwrap(makeImage(width: 2000, height: 1000))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 512).makeThumbnail(from: source))

        XCTAssertEqual(max(thumb.width, thumb.height), 512, "长边必须被压到上限")
        XCTAssertEqual(Double(thumb.width) / Double(thumb.height), 2.0, accuracy: 0.02, "宽高比必须保持")
    }

    func testPortraitLongEdgeClampedAndAspectKept() throws {
        let source = try XCTUnwrap(makeImage(width: 1000, height: 2000))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 512).makeThumbnail(from: source))

        XCTAssertEqual(max(thumb.width, thumb.height), 512)
        XCTAssertEqual(thumb.width, 256, "竖图的短边按比例取整")
        XCTAssertEqual(thumb.height, 512)
    }

    func testSquareImageClamped() throws {
        let source = try XCTUnwrap(makeImage(width: 1024, height: 1024))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 128).makeThumbnail(from: source))
        XCTAssertEqual(thumb.width, 128)
        XCTAssertEqual(thumb.height, 128)
    }

    func testSmallImageIsNotUpscaled() throws {
        let source = try XCTUnwrap(makeImage(width: 160, height: 120))
        let thumb = try XCTUnwrap(ThumbnailRenderer().makeThumbnail(from: source))
        XCTAssertEqual(thumb.width, 160, "小图不放大")
        XCTAssertEqual(thumb.height, 120)
    }

    func testPerCallLimitOverridesInstanceLimit() throws {
        let source = try XCTUnwrap(makeImage(width: 800, height: 400))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 512).makeThumbnail(from: source, maxEdge: 100))
        XCTAssertEqual(max(thumb.width, thumb.height), 100)
    }

    func testZeroLimitIsClampedToOnePixel() throws {
        let source = try XCTUnwrap(makeImage(width: 40, height: 30))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 0).makeThumbnail(from: source))
        XCTAssertEqual(max(thumb.width, thumb.height), 1, "0 与负值夹到 1，不产生空图")
    }

    func testThumbnailKeepsVerticalOrientation() throws {
        let source = try XCTUnwrap(makeImage(width: 400, height: 200, topIsRed: true))
        let thumb = try XCTUnwrap(ThumbnailRenderer(maxEdge: 100).makeThumbnail(from: source))

        let sourceTop = try XCTUnwrap(pixel(source, x: source.width / 2, y: 0))
        let thumbTop = try XCTUnwrap(pixel(thumb, x: thumb.width / 2, y: 0))

        XCTAssertEqual(thumbTop.0 > thumbTop.2, sourceTop.0 > sourceTop.2, "降采样不得垂直翻转")
        XCTAssertGreaterThan(thumbTop.0, 100, "顶部应保留原图顶部的红色调")
    }

    // MARK: - JPEG 编码

    func testJPEGEncodingDecodesToThumbnailSize() throws {
        let source = try XCTUnwrap(makeImage(width: 1200, height: 600))
        let data = try ThumbnailRenderer(maxEdge: 256).jpegData(from: source)

        XCTAssertEqual(data[data.startIndex], 0xFF, "JPEG 必须以 SOI 起始")
        XCTAssertEqual(data[data.startIndex + 1], 0xD8)

        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        XCTAssertEqual(max(decoded.width, decoded.height), 256, "落盘字节解出来仍是缩略尺寸")
    }

    // MARK: - 路径语义

    func testRelativePathLayout() throws {
        let renderer = ThumbnailRenderer(maxEdge: 512)
        XCTAssertEqual(
            try renderer.relativePath(forPhotoId: "p-1"),
            "thumbs/p-1@512.jpg",
            "缓存相对路径挂在注入根目录下"
        )
        XCTAssertEqual(
            try renderer.assetRelPath(forPhotoId: "p-1"),
            "Caches/thumbs/p-1@512.jpg",
            "落库路径与 FileAsset.relPath 既有形态一致"
        )
    }

    func testPhotoIdWithPathSeparatorIsRejected() {
        let renderer = ThumbnailRenderer()
        XCTAssertThrowsError(try renderer.relativePath(forPhotoId: "../evil")) { error in
            XCTAssertEqual(error as? ThumbnailError, .invalidPhotoId("../evil"))
        }
        XCTAssertThrowsError(try renderer.relativePath(forPhotoId: "a/b"))
        XCTAssertThrowsError(try renderer.relativePath(forPhotoId: ""))
    }

    // MARK: - 缓存落盘 / 命中

    func testWriteThenCacheHit() throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let renderer = ThumbnailRenderer(maxEdge: 200)
        let source = try XCTUnwrap(makeImage(width: 1000, height: 500))

        let relPath = try renderer.writeJPEG(source, forPhotoId: "photo-1", rootURL: root)
        XCTAssertEqual(relPath, "thumbs/photo-1@200.jpg")

        let written = root.appendingPathComponent(relPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path), "缩略图必须落在注入的根目录下")
        XCTAssertTrue(written.path.hasPrefix(root.path), "不得写到注入根目录之外")

        let cached = try XCTUnwrap(renderer.cachedThumbnail(forPhotoId: "photo-1", rootURL: root))
        XCTAssertEqual(max(cached.width, cached.height), 200)
    }

    func testCacheMissReturnsNil() throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let renderer = ThumbnailRenderer()
        XCTAssertNil(
            renderer.cachedThumbnail(forPhotoId: "never-rendered", rootURL: root),
            "缓存被系统回收后是正常状态，返回 nil 而非抛错"
        )
    }

    /// 「缩略图可系统回收」的前提是它只落在 Caches 根下：不写 Documents，也不进备份。
    func testCacheLivesOnlyUnderInjectedCachesRoot() throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let renderer = ThumbnailRenderer(maxEdge: 64)
        let source = try XCTUnwrap(makeImage(width: 256, height: 128))
        try renderer.writeJPEG(source, forPhotoId: "photo-2", rootURL: root)

        let thumbsDirectory = root.appendingPathComponent(ThumbnailRenderer.directoryName)
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(contents, [ThumbnailRenderer.directoryName], "根目录下只应有 thumbs/")

        let thumbFiles = try FileManager.default.contentsOfDirectory(atPath: thumbsDirectory.path)
        XCTAssertEqual(thumbFiles, ["photo-2@64.jpg"])
    }

    // MARK: - 全尺寸编码

    /// 水印成品必须保持原分辨率。
    ///
    /// 真机事故（2026-12-15）：`CapturePipeline` 曾用 `jpegData(from:)` 编码水印图，
    /// 那个方法会先降采样，于是每张「水印成品」只有 512px、7–20 KB，
    /// 详情页放大后糊成一片。这里钉死「编码后尺寸不变」。
    func testFullSizeEncodingKeepsOriginalDimensions() throws {
        let source = try XCTUnwrap(makeImage(width: 1000, height: 750))
        let renderer = ThumbnailRenderer()

        let data = try renderer.fullSizeJPEGData(from: source, quality: 0.9)
        let decoded = try XCTUnwrap(decodeImage(data))

        XCTAssertEqual(decoded.width, 1000, "全尺寸编码不能缩到缩略图")
        XCTAssertEqual(decoded.height, 750)
    }

    /// 同一张图，缩略图编码必须变小——两个方法的职责边界不能混。
    func testThumbnailEncodingStillDownsamples() throws {
        let source = try XCTUnwrap(makeImage(width: 1000, height: 750))
        let renderer = ThumbnailRenderer(maxEdge: 128)

        let data = try renderer.jpegData(from: source)
        let decoded = try XCTUnwrap(decodeImage(data))

        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 128)
    }

    /// 从 JPEG 字节解出图像，用于断言实际尺寸。
    private func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
