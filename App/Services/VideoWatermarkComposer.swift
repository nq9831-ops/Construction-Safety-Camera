import AVFoundation
import CoreGraphics
import Foundation

/// 视频水印的离线烧录器：把 CSCore 渲出的水印层合成进成片。
///
/// 路线是 Apple 官方样例（AVSimpleEditor / Rosetta writer）同款的
/// **AVAssetReader → 逐帧合成 → AVAssetWriter**：
/// - 读侧用 `AVAssetReaderVideoCompositionOutput` + `AVMutableVideoComposition(propertiesOf:)`，
///   解码帧**已经按 preferredTransform 转正**（横竖拍的朝向在读取时就归一了）；
/// - 每帧在 CGContext 上先铺原片、再压水印层（`WatermarkRenderer` 在透明画布上
///   渲出的同源层），BGRA 直写 writer 的像素缓冲；
/// - 音轨原样直通（`outputSettings: nil`），不重编码。
///
/// 为什么用读 / 写逐帧合成，而不是更省代码的 `AVVideoCompositionCoreAnimationTool`（CALayer 合成）：
/// 逐帧路线不依赖 CoreAnimation 渲染管线，在模拟器上也能稳定跑完，可以用单测逐像素验证
/// （见 `VideoWatermarkComposerTests`）。走 CoreAnimation 的版本当时在模拟器上遇到过
/// IOSurface 渲染崩溃，没法在模拟器上回归；崩溃签名与同一天模拟器自身渲染崩溃的一致，
/// 不能据此断定该 API 在模拟器上不可用。
///
/// 不做实时处理（采集线程卡一帧就是废片），拍完在后台任务里烧。
/// 水印图由调用方用 `WatermarkRenderer.render` 在**透明画布**上生成，
/// 与照片烧录同一个渲染器、同一套版式——照片和视频的水印像素表现一致。
enum VideoWatermarkComposer {

    enum ComposerError: Error, LocalizedError {
        case noVideoTrack
        case emptyRenderSize
        case readerFailed(String)
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "视频里没有视频轨"
            case .emptyRenderSize: "视频画幅为空"
            case .readerFailed(let reason): "水印烧录读取失败：\(reason)"
            case .writerFailed(let reason): "水印烧录写入失败：\(reason)"
            }
        }
    }

    /// BGRA 缓冲在 CGContext 里的位图描述：小端 32 位、预乘首通道（蓝）。
    private static let bgraBitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue

    /// 合成后的展示画幅（已按 `preferredTransform` 换向）。
    ///
    /// 水印图必须按这个尺寸生成，图层才能与画面逐像素对齐。
    static func displaySize(of asset: AVAsset) async throws -> CGSize {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ComposerError.noVideoTrack
        }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(rect.width), height: abs(rect.height))
        guard size.width > 0, size.height > 0 else { throw ComposerError.emptyRenderSize }
        return size
    }

    /// 把覆盖层烧进视频。
    ///
    /// - Parameters:
    ///   - sourceURL: 明文源片（调用方负责落盘与清理）。
    ///   - overlay: 与 `displaySize` 同尺寸、带 alpha 的水印图。
    ///   - outputURL: 输出文件（.mov），已存在会被覆盖。
    static func compose(
        sourceURL: URL,
        overlay: CGImage,
        outputURL: URL
    ) async throws {
        // 全部重活挪到并发执行器：`compose` 的调用方是 @MainActor 的烧录编排。
        try await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: sourceURL)
            let display = try await displaySize(of: asset)
            // 轨道属性用异步接口读完再进阻塞段（同步的 `tracks` / `nominalFrameRate` 已弃用）。
            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw ComposerError.noVideoTrack
            }
            let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
            let frameRate = try await videoTrack.load(.nominalFrameRate)
            try composeBlocking(
                asset: asset,
                videoTrack: videoTrack,
                audioTrack: audioTrack,
                frameRate: frameRate,
                overlay: overlay,
                displaySize: display,
                outputURL: outputURL
            )
        }.value
    }

    // MARK: - 逐帧合成（阻塞式，跑在并发执行器上）

    /// 读 → 逐帧压水印 → 写 的完整链路。
    private static func composeBlocking(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        frameRate: Float,
        overlay: CGImage,
        displaySize: CGSize,
        outputURL: URL
    ) throws {
        // 1) 读侧：视频走 composition 输出（帧已转正），音轨直通。
        guard let reader = try? AVAssetReader(asset: asset) else {
            throw ComposerError.readerFailed("无法创建读取器")
        }
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        // `propertiesOf:` 按轨道属性填好 frameDuration 与（含换向的）renderSize。
        videoOutput.videoComposition = AVMutableVideoComposition(propertiesOf: asset)
        guard reader.canAdd(videoOutput) else {
            throw ComposerError.readerFailed("视频轨不能走 composition 输出")
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }
        guard reader.startReading() else {
            throw ComposerError.readerFailed(reader.error?.localizedDescription ?? "未知错误")
        }

        // 2) 写侧：视频重编码（H.264，展示画幅），音频直通。
        try? FileManager.default.removeItem(at: outputURL)
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mov) else {
            throw ComposerError.writerFailed("无法创建写入器")
        }
        // 码率 ≈ 0.16 bit/像素·帧率——与采集端 `AssetWriterRecorder` 同一量级。
        let frameRate = Double(frameRate > 0 ? frameRate : 30)
        let bitRate = Int(Double(displaySize.width * displaySize.height) * 0.16 * frameRate)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(displaySize.width),
            AVVideoHeightKey: Int(displaySize.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(bitRate, 2_000_000)],
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(displaySize.width),
                kCVPixelBufferHeightKey as String: Int(displaySize.height),
            ]
        )
        guard writer.canAdd(videoInput) else {
            throw ComposerError.writerFailed("视频输入不能挂到写入器")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }
        guard writer.startWriting() else {
            throw ComposerError.writerFailed(writer.error?.localizedDescription ?? "未知错误")
        }
        writer.startSession(atSourceTime: .zero)

        // 3) 视频帧：逐帧「原片 + 水印」压进新缓冲。
        while true {
            guard videoInput.isReadyForMoreMediaData || reader.status == .completed else {
                usleep(2_000)
                continue
            }
            guard let sample = videoOutput.copyNextSampleBuffer() else { break }
            guard let composed = composeFrame(
                sample: sample,
                overlay: overlay,
                adaptor: adaptor,
                displaySize: displaySize
            ) else { continue }
            let stamp = CMSampleBufferGetPresentationTimeStamp(sample)
            adaptor.append(composed, withPresentationTime: stamp)
            if reader.status == .failed {
                throw ComposerError.readerFailed(reader.error?.localizedDescription ?? "读取中断")
            }
        }
        videoInput.markAsFinished()

        // 4) 音轨：读出的样本原样写给写入器， PTS 由样本自带。
        if let audioOutput, let audioInput {
            while true {
                guard audioInput.isReadyForMoreMediaData || reader.status == .completed else {
                    usleep(2_000)
                    continue
                }
                guard let sample = audioOutput.copyNextSampleBuffer() else { break }
                if !audioInput.append(sample), writer.status == .failed {
                    throw ComposerError.writerFailed(writer.error?.localizedDescription ?? "音频写入中断")
                }
            }
            audioInput.markAsFinished()
        }

        if reader.status == .failed {
            throw ComposerError.readerFailed(reader.error?.localizedDescription ?? "读取中断")
        }

        // 5) 收尾：等写出完成。
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        guard writer.status == .completed else {
            throw ComposerError.writerFailed(writer.error?.localizedDescription ?? "导出意外中止")
        }
    }

    /// 单帧合成：解码帧 → CGImage → 目标缓冲上先铺帧、再压水印。
    private static func composeFrame(
        sample: CMSampleBuffer,
        overlay: CGImage,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        displaySize: CGSize
    ) -> CVPixelBuffer? {
        guard let source = CMSampleBufferGetImageBuffer(sample) else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        let sourceImage: CGImage? = {
            guard let base = CVPixelBufferGetBaseAddress(source) else { return nil }
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let context = CGContext(
                data: base,
                width: CVPixelBufferGetWidth(source),
                height: CVPixelBufferGetHeight(source),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(source),
                space: colorSpace,
                bitmapInfo: bgraBitmapInfo
            )
            return context?.makeImage()
        }()
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
        guard let sourceImage else { return nil }

        guard let pool = adaptor.pixelBufferPool else { return nil }
        var target: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &target) == kCVReturnSuccess,
              let buffer = target else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        guard let context = CGContext(
            data: base,
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: bgraBitmapInfo
        ) else { return nil }

        // composition 输出已把帧转正到展示画幅：原片铺满、水印压顶，坐标系一致。
        context.interpolationQuality = .high
        context.draw(sourceImage, in: CGRect(origin: .zero, size: displaySize))
        context.draw(overlay, in: CGRect(origin: .zero, size: displaySize))
        return buffer
    }
}
