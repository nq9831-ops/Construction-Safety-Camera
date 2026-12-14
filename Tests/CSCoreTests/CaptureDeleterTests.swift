import XCTest
import SwiftData
import CoreGraphics
@testable import CSCore

@MainActor
final class CaptureDeleterTests: XCTestCase {

    private var root: URL!
    private var thumbRoot: URL!
    private var store: FileStore!
    private var context: ModelContext!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("deleter-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Documents", isDirectory: true)
        thumbRoot = base.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbRoot, withIntermediateDirectories: true)

        store = FileStore(rootURL: root)
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    /// 造一条带三份真实文件的记录。
    private func makeCaptureWithFiles() throws -> Capture {
        let capture = Capture(
            categoryId: BuiltInCategory.hazard.rawValue,
            itemName: "临边防护缺失",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "2#楼",
            lat: 31.2, lng: 121.4
        )
        let photo = Photo(
            role: .cover,
            originalPath: "Photos/original/a.enc",
            watermarkedPath: "Photos/watermarked/a.enc",
            thumbPath: "Caches/thumbs/a@512.jpg"
        )
        context.insert(capture)
        context.insert(photo)
        photo.capture = capture

        // 三份文件真实落盘
        try store.write(Data("orig".utf8), to: photo.originalPath)
        try store.write(Data("wm".utf8), to: photo.watermarkedPath)
        let thumbURL = thumbRoot.appendingPathComponent(
            ThumbnailRenderer.storagePath(fromAssetRelPath: photo.thumbPath!)
        )
        try FileManager.default.createDirectory(
            at: thumbURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("thumb".utf8).write(to: thumbURL)

        return capture
    }

    /// 删除记录时，三份文件与记录本人都应消失。
    func testDeleteRemovesFilesAndRecord() throws {
        let capture = try makeCaptureWithFiles()
        let photo = try XCTUnwrap(capture.photos.first)
        let origURL = root.appendingPathComponent(photo.originalPath)
        let wmURL = root.appendingPathComponent(photo.watermarkedPath)
        let thumbURL = thumbRoot.appendingPathComponent(
            ThumbnailRenderer.storagePath(fromAssetRelPath: photo.thumbPath!)
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: origURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path))
        try context.save()

        let deleter = CaptureDeleter(store: store, thumbRootURL: thumbRoot)
        let removed = deleter.delete(capture, in: context)
        try context.save()

        XCTAssertEqual(removed, 3, "应删掉原图、水印图、缩略图三份")
        XCTAssertFalse(FileManager.default.fileExists(atPath: origURL.path), "原图应被删除")
        XCTAssertFalse(FileManager.default.fileExists(atPath: wmURL.path), "水印图应被删除")
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumbURL.path), "缩略图应被删除")

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Photo>()), 0, "照片记录应级联删除")
    }

    /// 文件已不在时，删除记录不应抛错——记录本身仍要能删掉，
    /// 否则一条指向丢失文件的记录会永远卡在台账里打不开。
    func testDeleteSucceedsWhenFilesAlreadyGone() throws {
        let capture = try makeCaptureWithFiles()
        let photo = try XCTUnwrap(capture.photos.first)
        try store.delete(relativePath: photo.originalPath)
        try context.save()

        let deleter = CaptureDeleter(store: store, thumbRootURL: thumbRoot)
        XCTAssertNoThrow(deleter.delete(capture, in: context))
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 0)
    }

    /// 批量删除应逐条清理，互不影响。
    func testBatchDeleteRemovesAll() throws {
        let a = try makeCaptureWithFiles()
        let b = try makeCaptureWithFiles()
        try context.save()

        let deleter = CaptureDeleter(store: store, thumbRootURL: thumbRoot)
        deleter.delete([a, b], in: context)
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Capture>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Photo>()), 0)
    }
}
