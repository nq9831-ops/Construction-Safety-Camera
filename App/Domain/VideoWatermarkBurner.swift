import AVFoundation
import Foundation
import UIKit
import SwiftData
import CSCore

/// 视频水印烧录的编排逻辑：解密源片 → 同源水印层 → AVFoundation 合成 → 加密落盘 → 换带水印封面。
///
/// 从 `AppEnvironment.burnVideoWatermark` 原样搬出——纯编排 + IO，不持有任何状态。
/// 调用方（`AppEnvironment`）负责维护「烧录中」标志（`pendingVideoBurnIds`）与
/// 失败提示（`lastError`），本类型只管把一次烧录做完或抛出原因。
enum VideoWatermarkBurner {

    /// 烧录单条视频记录的水印。失败不中断调用方流程——原片始终完好，
    /// 调用方据 `Error` 决定如何提示用户（重烧/重启补烧都能再来一次）。
    ///
    /// 重烧语义：`photo.watermarkedPath` 已有值时先删旧文件再写新值——幂等。
    @MainActor
    static func burn(
        photo: Photo,
        capture: Capture,
        profile: UserProfile,
        store: FileStore,
        crypto: FileCrypto,
        images: ImageLoader,
        thumbRoot: URL,
        context: ModelContext
    ) async throws {
        // 长任务占住后台执行权：烧不完系统挂起任务也不至于直接杀。
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "video-watermark-burn")
        defer {
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }

        // 1. 解密源片到临时明文（.mov 后缀——AVFoundation 靠后缀识别格式）。
        let workDir = FileManager.default.temporaryDirectory
        let sourceURL = workDir.appendingPathComponent("burn-\(photo.id).mov")
        let outputURL = workDir.appendingPathComponent("burn-\(photo.id)-wm.mov")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        guard let originalData = await images.videoData(for: photo, watermarked: false) else {
            throw CaptureIngestError.thumbnailFailed
        }
        try await writeData(originalData, to: sourceURL)

        // 2. 水印层：与照片同一条链路——字段、版式、状态大字、防伪码、地图全一致。
        let display = try await VideoWatermarkComposer.displaySize(of: AVURLAsset(url: sourceURL))
        let layout = CaptureIngest.layout(
            for: profile,
            statusTitle: capture.projectNameSnapshot.isEmpty ? "未命名工程" : "施工中"
        )
        .scaledForImageWidth(display.width)
        let fields = CaptureFieldBuilder.fields(
            for: capture,
            inspectorName: profile.inspectorName,
            fieldOrder: layout.fieldOrder,
            categoryName: CategoryDisplay.name(for:)
        )
        let canvas = try transparentCanvas(width: Int(display.width), height: Int(display.height))
        let mapTile = capture.mapTileData.flatMap { ImageDecoder.decode($0) }
        let overlay = WatermarkRenderer.render(
            image: canvas,
            fields: fields,
            layout: layout,
            qrPayload: photo.originalHash,
            mapTile: mapTile
        )

        // 3. 合成 + 读回（重活全在并发执行器上，主线程只等结果）。
        try await VideoWatermarkComposer.compose(
            sourceURL: sourceURL,
            overlay: overlay,
            outputURL: outputURL
        )
        let watermarkedData = try await readData(at: outputURL)

        // 4. 加密落盘并替换记录里的水印版路径。
        let relPath = "Videos/\(capture.id)-wm.enc"
        try store.write(try crypto.encrypt(watermarkedData), to: relPath)
        if !photo.watermarkedPath.isEmpty, photo.watermarkedPath != relPath {
            try? store.delete(relativePath: photo.watermarkedPath)
        }
        photo.watermarkedPath = relPath
        let assetRow = FileAsset(
            kind: .watermarked,
            relPath: relPath,
            isEncrypted: true,
            byteSize: watermarkedData.count
        )
        context.insert(assetRow)
        assetRow.photo = photo

        // 5. 封面换成带水印版：覆盖同一缩略图文件（路径不变，网格无需换路径）。
        if let poster = await CaptureIngest.videoThumbnailJPEG(at: outputURL),
           let thumbRel = photo.thumbPath, !thumbRel.isEmpty {
            let storageRel = ThumbnailRenderer.storagePath(fromAssetRelPath: thumbRel)
            let thumbURL = thumbRoot.appendingPathComponent(storageRel)
            try? poster.write(to: thumbURL, options: .atomic)
        }
        images.clearCache()
    }

    // MARK: - 重活助手（非隔离：大文件 IO 不占主线程）

    private nonisolated static func writeData(_ data: Data, to url: URL) async throws {
        try data.write(to: url, options: .atomic)
    }

    private nonisolated static func readData(at url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }

    /// 全透明画布：水印渲染器往它上面画，画完就是一张带 alpha 的覆盖层。
    /// 色彩空间/画布创建理论上可能失败（极端内存压力下），改为 `throws` 而非强制解包，
    /// 失败时走调用方已有的「烧录失败不打扰现场拍摄，原片完好」降级路径。
    private static func transparentCanvas(width: Int, height: Int) throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CaptureIngestError.watermarkCanvasFailed
        }
        guard let context = CGContext(
            data: nil,
            width: max(width, 1),
            height: max(height, 1),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw CaptureIngestError.watermarkCanvasFailed
        }
        return image
    }
}
