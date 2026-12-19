import AVFoundation
import CoreMedia
import Foundation

/// 用 `AVAssetWriter` 把采集输出的样本缓冲写成 `.mov`。
///
/// 不用 `AVCaptureMovieFileOutput` 的原因：iOS 17 上它不能暂停，也没法在开录前决定是否收音；
/// 而 4K、静音、暂停/继续这三件事取证录像都需要。做法对照 Apple AVCam 在 iOS 18 之前的
/// `CaptureRecorder` / `MovieRecorder`：视频轨 H.264，未静音时加一条 AAC 音轨。
///
/// 线程纪律：**所有状态只在 `queue`（会话队列）上读写**——委托回调、追加样本、开始、停止
/// 都被派发到这个队列，因此内部不需要加锁。
final class AssetWriterRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {

    enum RecorderError: LocalizedError {
        case notStarted
        case writer(String)
        case tooShort
        case cancelled

        var errorDescription: String? {
            switch self {
            case .notStarted: "录制尚未开始"
            case .writer(let reason): "录像写入失败：\(reason)"
            case .tooShort: "录像太短，已丢弃"
            case .cancelled: "录制已取消"
            }
        }
    }

    struct Output {
        let url: URL
        let duration: TimeInterval
    }

    /// 已录制时长（不含暂停的时间）。只在本类的队列上更新。
    private(set) var recordedDuration: TimeInterval = 0
    private(set) var isRecording = false
    private(set) var isPaused = false

    private let queue: DispatchQueue

    private var outputURL: URL?
    private var muted = false
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStart: CMTime?
    private var pausedDuration = CMTime.zero
    private var pauseStart: CMTime?
    private var lastVideoTime: CMTime?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    // MARK: - 控制（可在任意线程调用，内部转到队列上）

    /// 开始录制。文件在收到第一帧视频时才真正建立——宽高要取自那一帧。
    func start(url: URL, muted: Bool) {
        queue.async {
            self.resetState()
            self.outputURL = url
            self.muted = muted
            self.isRecording = true
        }
    }

    func pause() {
        queue.async {
            guard self.isRecording else { return }
            self.isPaused = true
        }
    }

    func resume() {
        queue.async {
            guard self.isRecording else { return }
            self.isPaused = false
        }
    }

    /// 停止并落盘。时长不足 0.5 秒的录像没有取证价值，直接丢弃并抛错。
    func stop() async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.finish(into: continuation)
            }
        }
    }

    /// 取消：放弃文件并删除，不抛错。
    func cancel() {
        queue.async {
            self.isRecording = false
            self.isPaused = false
            if let writer = self.writer, writer.status == .writing {
                writer.cancelWriting()
            }
            if let url = self.outputURL {
                try? FileManager.default.removeItem(at: url)
            }
            self.resetState()
        }
    }

    // MARK: - 采集输出委托

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // 委托回调就在本类的队列上（设置委托时指定），这里直接处理。
        guard isRecording, let outputURL else { return }
        let isVideo = output is AVCaptureVideoDataOutput
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard timestamp.isValid else { return }

        if isVideo, writer == nil {
            do {
                try openWriter(for: sampleBuffer, at: outputURL)
            } catch {
                // 建不出写入器：停止录制并保留错误，`stop()` 时报出来。
                self.isRecording = false
                self.failure = error
                return
            }
        }
        guard let writer else { return }

        // 第一个样本的时间戳作为整段时间轴的起点（音轨可能先于视频到达）。
        if sessionStart == nil {
            writer.startSession(atSourceTime: timestamp)
            sessionStart = timestamp
        }

        // 暂停：丢掉样本，但记下暂停起点，继续时把这一段从时间轴上抹掉。
        if isPaused {
            if pauseStart == nil { pauseStart = timestamp }
            return
        }
        if let pauseStart {
            pausedDuration = CMTimeAdd(pausedDuration, CMTimeSubtract(timestamp, pauseStart))
            self.pauseStart = nil
        }
        let adjusted = CMTimeSubtract(timestamp, pausedDuration)

        if isVideo {
            guard let adaptor, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            lastVideoTime = adjusted
            if let sessionStart {
                recordedDuration = max(0, CMTimeGetSeconds(CMTimeSubtract(adjusted, sessionStart)))
            }
            // 写入器没准备好就丢这一帧：录像宁可少一帧，也不能把采集管道堵住。
            if videoInput?.isReadyForMoreMediaData == true {
                adaptor.append(pixelBuffer, withPresentationTime: adjusted)
            }
        } else {
            guard !muted, let audioInput, audioInput.isReadyForMoreMediaData else { return }
            var timing = CMSampleTimingInfo(
                duration: CMSampleBufferGetDuration(sampleBuffer),
                presentationTimeStamp: adjusted,
                decodeTimeStamp: .invalid
            )
            var timed: CMSampleBuffer?
            let status = CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleBufferOut: &timed
            )
            guard status == noErr, let timed else { return }
            audioInput.append(timed)
        }
    }

    // MARK: - 内部

    private var failure: Error?

    /// 用第一帧视频的宽高建立写入器并开始写入会话。
    private func openWriter(for sampleBuffer: CMSampleBuffer, at url: URL) throws {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            throw RecorderError.writer("视频帧缺少格式描述")
        }
        let dimensions = CMVideoFormatDescriptionGetDimensions(description)
        // 编码器要求偶数宽高，奇数尺寸会直接失败或静默降级。
        let width = max(2, Int(dimensions.width) / 2 * 2)
        let height = max(2, Int(dimensions.height) / 2 * 2)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // 写入器构造后到 `self.writer` 真正赋值之前的这段，任何一步失败都要主动清理——
        // `cancel()`/`finish()` 的收尾逻辑都靠 `self.writer != nil` 才找得到它，
        // 顺序错配会让已建好的空文件永远留在临时目录里，没人追踪、没人删除。
        do {
            // 码率按像素流量估：1080p30 ≈ 10 Mbps，4K30 ≈ 40 Mbps。
            let pixelsPerFrame = Double(width) * Double(height)
            let framesPerSecond = 30.0
            let bitsPerPixel = 0.16
            let bitRate = Int64(pixelsPerFrame * framesPerSecond * bitsPerPixel)
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitRate,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ])
            video.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: video,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                ]
            )
            guard writer.canAdd(video) else { throw RecorderError.writer("无法加入视频轨") }
            writer.add(video)

            var audio: AVAssetWriterInput?
            if !muted {
                let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 44_100,
                    AVEncoderBitRateKey: 128_000,
                ])
                track.expectsMediaDataInRealTime = true
                if writer.canAdd(track) {
                    writer.add(track)
                    audio = track
                }
            }

            guard writer.startWriting() else {
                throw RecorderError.writer(writer.error?.localizedDescription ?? "无法开始写入")
            }

            self.writer = writer
            videoInput = video
            audioInput = audio
            self.adaptor = adaptor
        } catch {
            // 走到这里 `self.writer` 必然还是 nil，上面提到的清理逻辑摸不到这个
            // 已经建好的写入器与磁盘文件，这里主动收尾，不依赖 `self.writer` 的存在。
            if writer.status == .writing {
                writer.cancelWriting()
            }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func finish(into continuation: CheckedContinuation<Output, Error>) {
        isRecording = false
        isPaused = false
        defer { resetState() }

        if let failure {
            continuation.resume(throwing: failure)
            return
        }
        guard let writer, let url = outputURL, writer.status == .writing else {
            continuation.resume(throwing: RecorderError.notStarted)
            return
        }

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()

        guard recordedDuration >= 0.5 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            continuation.resume(throwing: RecorderError.tooShort)
            return
        }

        let duration = recordedDuration
        writer.finishWriting {
            if writer.status == .completed {
                continuation.resume(returning: Output(url: url, duration: duration))
            } else {
                try? FileManager.default.removeItem(at: url)
                continuation.resume(
                    throwing: RecorderError.writer(writer.error?.localizedDescription ?? "写入未完成")
                )
            }
        }
    }

    private func resetState() {
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        sessionStart = nil
        pausedDuration = .zero
        pauseStart = nil
        lastVideoTime = nil
        failure = nil
        recordedDuration = 0
    }
}
