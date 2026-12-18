import AVFoundation
import CoreGraphics
import XCTest
@testable import ConstructionSafetyCamera

/// 视频水印合成器的离线验证。
///
/// 模拟器没有摄像头，拍不了真片——用 `AVAssetWriter` 现造一段纯色测试视频，
/// 过一遍 `VideoWatermarkComposer.compose` 的完整链路（读轨、组层、导出），
/// 断言输出存在、时长不丢、水印像素真的压了进去。
final class VideoWatermarkComposerTests: XCTestCase {

    // MARK: - 测试素材

    /// 造一段纯色视频（320×240、30 帧、10fps），横竖两种朝向各可指定。
    private func makeSolidVideo(
        size: CGSize,
        preferredTransform: CGAffineTransform,
        pixel: UInt8 = 60
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vwm-test-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = preferredTransform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        // 缓冲必须从 adaptor 自带的 pool 里造（Apple 样例的写法）：
        // 手工 CVPixelBufferCreate 的属性对不上 sourcePixelBufferAttributes，
        // append 会被直接拒绝。
        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "vwm-test", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "拿不到像素缓冲池",
            ])
        }
        let timescale: Int32 = 600
        let frameDelta = CMTimeValue(timescale / 10)
        for index in 0..<30 {
            // 有界自旋：写入失败（像素缓冲不合规等）时 isReady 永远不置真，
            // 无界自旋会把整个测试挂死。自旋超时后不能直接 append——
            // AVFoundation 对「readyForMoreMediaData == NO 时追加」抛
            // NSInternalInconsistencyException，会崩掉整个测试进程；
            // 这里改为干净退出，让断言以「帧数不足」的明确原因失败。
            var spins = 0
            while !input.isReadyForMoreMediaData, spins < 600, writer.status == .writing {
                Thread.sleep(forTimeInterval: 0.01)
                spins += 1
            }
            guard writer.status == .writing, input.isReadyForMoreMediaData else { break }
            // 每帧从池里取一个**新**缓冲：同一个缓冲反复 append，写入器在慢负载下
            // 会长期持有它，readyForMoreMediaData 迟迟回不来（2026-12-19 实测）。
            // Apple 样例（AVSimpleEditor）也是逐帧取新缓冲。
            var frame: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &frame)
            guard let buffer = frame else { break }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(pixel), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(
                value: CMTimeValue(index) * frameDelta,
                timescale: timescale
            )) else { break }
        }
        input.markAsFinished()
        let finish = expectation(description: "writer finished")
        writer.finishWriting { finish.fulfill() }
        wait(for: [finish], timeout: 10)
        return url
    }

    /// 一张带 alpha 的小水印图：**左半屏不透明红**，右半屏全透明。
    ///
    /// 故意做成整半屏：断言对「上下朝向」与「通道排布」都不敏感——
    /// 左半任意点两版必须不同，右半任意点必须一致。
    private func makeOverlay(size: CGSize) -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
        return context.makeImage()!
    }

    private func firstFramePixel(at url: URL, point: CGPoint) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let image = try generator.copyCGImage(at: .zero, actualTime: nil)
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            throw NSError(domain: "vwm-test", code: 1)
        }
        let bpr = image.bytesPerRow
        let row = Int(point.y) * bpr
        let offset = row + Int(point.x) * (image.bitsPerPixel / 8)
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }

    /// 一张全透明的水印图（对照组用：合成结果应与不带水印几乎一致）。
    private func makeEmptyOverlay(size: CGSize) -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    // MARK: - 用例

    /// 全链路：合成后输出存在、时长保持、水印真的压进了画面。
    ///
    /// 断言用「同一源片、带水印 vs 空水印」两次合成的**同点对比**：
    /// 不假设输出帧的通道排布（BGRA/ARGB 随解码器而定），只要两点不同，
    /// 就证明覆盖层的像素确实进去了。
    func testComposeBurnsOverlayIntoVideo() async throws {
        let size = CGSize(width: 320, height: 240)
        let source = try makeSolidVideo(size: size, preferredTransform: .identity)
        defer { try? FileManager.default.removeItem(at: source) }

        let burned = FileManager.default.temporaryDirectory
            .appendingPathComponent("vwm-burned-\(UUID().uuidString).mov")
        let plain = FileManager.default.temporaryDirectory
            .appendingPathComponent("vwm-plain-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: burned)
            try? FileManager.default.removeItem(at: plain)
        }

        try await VideoWatermarkComposer.compose(
            sourceURL: source, overlay: makeOverlay(size: size), outputURL: burned
        )
        try await VideoWatermarkComposer.compose(
            sourceURL: source, overlay: makeEmptyOverlay(size: size), outputURL: plain
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: burned.path), "导出文件必须存在")
        let asset = AVURLAsset(url: burned)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2.9, accuracy: 0.6, "时长不应明显丢失")

        // 水印盖住左半屏：左半任意点带水印版必须与空水印版不同。
        let inside = CGPoint(x: size.width * 0.25, y: size.height * 0.5)
        let withOverlay = try firstFramePixel(at: burned, point: inside)
        let withoutOverlay = try firstFramePixel(at: plain, point: inside)
        XCTAssertNotEqual(
            [withOverlay.r, withOverlay.g, withOverlay.b],
            [withoutOverlay.r, withoutOverlay.g, withoutOverlay.b],
            "左半屏（水印区）两版像素必须不同：带水印 \(withOverlay) vs 空水印 \(withoutOverlay)"
        )

        // 右半屏没有水印：两版应一致（覆盖层不该动到别处）。
        let outside = CGPoint(x: size.width * 0.75, y: size.height * 0.5)
        let outsideBurned = try firstFramePixel(at: burned, point: outside)
        let outsidePlain = try firstFramePixel(at: plain, point: outside)
        XCTAssertEqual(
            [outsideBurned.r, outsideBurned.g, outsideBurned.b],
            [outsidePlain.r, outsidePlain.g, outsidePlain.b],
            "水印圆外两版像素应一致：\(outsideBurned) vs \(outsidePlain)"
        )
    }

    /// 竖拍常见形态：轨道自然尺寸横放 + 90° `preferredTransform`。
    /// `displaySize` 必须把宽高换向，水印层才不会横竖颠倒。
    func testDisplaySizeSwapsForRotatedTrack() async throws {
        let size = CGSize(width: 320, height: 240)
        let source = try makeSolidVideo(
            size: size,
            preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        )
        defer { try? FileManager.default.removeItem(at: source) }

        let display = try await VideoWatermarkComposer.displaySize(of: AVURLAsset(url: source))
        XCTAssertEqual(display.width, 240, "竖拍片：展示宽 = 自然高")
        XCTAssertEqual(display.height, 320, "竖拍片：展示高 = 自然宽")
    }
}
