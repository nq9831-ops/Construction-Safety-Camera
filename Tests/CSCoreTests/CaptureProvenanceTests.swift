import XCTest
import SwiftData
import CoreGraphics
@testable import CSCore

/// 影像来源（provenance）三条写入路的落库验证：
/// 照片/视频走相机链路默认 `.camera`，锁屏快拍显式 `.lockscreen`，
/// 受控导入的 `.imported` 先把字段落好（UI 在批次 G）。
@MainActor
final class CaptureProvenanceTests: XCTestCase {

    private var root: URL!
    private var thumbRoot: URL!
    private var crypto: FileCrypto!
    private var store: FileStore!
    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("provenance-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Documents", isDirectory: true)
        thumbRoot = base.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbRoot, withIntermediateDirectories: true)

        crypto = try FileCrypto(keyData: Data(repeating: 0x2A, count: 32))
        store = FileStore(rootURL: root)
        container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    private func makeJPEGData(width: Int = 480, height: Int = 360) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        return try ThumbnailRenderer().jpegData(from: image, quality: 0.9)
    }

    private func makeInput(provenance: CaptureProvenance? = nil) throws -> CaptureInput {
        var input = CaptureInput(
            originalData: try makeJPEGData(),
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "基坑支护变形观测",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "基坑东侧",
            lat: 24.79, lng: 118.08,
            watermarkFields: [WatermarkField(label: "时间", value: "2026-12-19 10:43")]
        )
        if let provenance {
            input.provenance = provenance
        }
        return input
    }

    /// 照片路：不显式传来源 = 相机实拍（默认值就是链路语义，不需要调用方记得传）。
    func testPhotoPathDefaultsToCamera() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        let result = try pipeline.run(makeInput(), in: context)
        try context.save()

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(capture.id, result.captureId)
        XCTAssertEqual(capture.provenance, .camera)
        XCTAssertEqual(capture.provenanceRaw, "camera", "落库存 raw 是库内契约")
    }

    /// 锁屏快拍路：显式 `.lockscreen` 原样落库，不被相机默认值吞掉。
    func testPhotoPathStoresExplicitLockscreen() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        _ = try pipeline.run(makeInput(provenance: .lockscreen), in: context)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<Capture>()).first?.provenance, .lockscreen)
    }

    /// 受控导入：`.imported` 字段先落好（导入 UI 在批次 G），责任分包商可同程携带。
    func testPhotoPathStoresImportedAndSubcontractor() throws {
        let pipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        var input = try makeInput(provenance: .imported)
        input.subcontractorID = "sub-1"
        _ = try pipeline.run(input, in: context)
        try context.save()

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(capture.provenance, .imported)
        XCTAssertEqual(capture.subcontractorID, "sub-1")
    }

    /// 视频路：同一条相机链路，默认 `.camera`。
    func testVideoPathDefaultsToCamera() throws {
        let videoPipeline = VideoPipeline(store: store, crypto: crypto)
        let input = VideoInput(
            videoData: Data(repeating: 0x11, count: 2048),
            thumbnailJPEG: try makeJPEGData(width: 64, height: 64),
            durationSeconds: 12.5,
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "塔吊附着装置检查",
            projectNameSnapshot: "工地A",
            siteNameSnapshot: "基坑东侧",
            lat: 24.79, lng: 118.08
        )
        _ = try videoPipeline.persist(input, in: context)
        try context.save()

        let capture = try XCTUnwrap(try context.fetch(FetchDescriptor<Capture>()).first)
        XCTAssertEqual(capture.provenance, .camera, "视频与照片同源相机链路")
    }

    /// 枚举解包的容错语义：未知 raw（备份恢复的老数据、脏数据）如实退 `.camera`，
    /// 而不是抛错卡死台账。
    func testUnknownRawFallsBackToCamera() {
        let capture = Capture(
            categoryId: BuiltInCategory.dailyPatrol.rawValue,
            itemName: "巡检",
            projectNameSnapshot: "工地A", siteNameSnapshot: "基坑东侧",
            lat: 0, lng: 0
        )
        capture.provenanceRaw = "someone_else_device"
        XCTAssertEqual(capture.provenance, .camera)
    }

    /// raw 全集契约：camera / lockscreen / imported 三值，不得增删漂移。
    func testProvenanceRawValues() {
        XCTAssertEqual(
            CaptureProvenance.allCases.map(\.rawValue),
            ["camera", "lockscreen", "imported"]
        )
    }
}
