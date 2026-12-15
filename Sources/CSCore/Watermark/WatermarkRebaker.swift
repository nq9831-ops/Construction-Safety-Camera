import Foundation
import SwiftData
import CoreGraphics

/// 对存量照片重新合成水印。
///
/// 为什么可行：原图始终完整保留（`Photos/original/*.enc`），而
/// `WatermarkRenderer.render` 是纯函数——只要有原图、字段与布局，就能重新渲染。
///
/// 为什么必须谨慎：这是**唯一会改写已存在像素**的操作。它不改任何快照字段，
/// 但水印图会换一版，且新版用的是**当前**的拍摄人名与时间格式，可能与初版不同。
/// 所以每次重烧都写一条 `AuditLog(field: "watermarkRebaked")`——
/// 没有这条记录，「水印即事实」就破了。
@MainActor
public struct WatermarkRebaker {

    private let store: FileStore
    private let crypto: FileCrypto
    private let thumbnails: ThumbnailRenderer
    /// 缩略图缓存根（`Caches/`）。
    ///
    /// 不能拿 `store.root`（那是 Documents）凑——缩略图写在 `Caches/thumbs/`，
    /// 落库路径是 `Caches/thumbs/…`。传错根会把图写到 `Documents/thumbs/`，
    /// 网格读不到，看起来就是「重烧了但图没变」。
    private let thumbRootURL: URL

    public init(
        store: FileStore,
        crypto: FileCrypto,
        thumbnails: ThumbnailRenderer,
        thumbRootURL: URL = URL.cachesDirectory
    ) {
        self.store = store
        self.crypto = crypto
        self.thumbnails = thumbnails
        self.thumbRootURL = thumbRootURL
    }

    /// 重烧一条记录的水印图。
    ///
    /// - Returns: 是否真的重烧了。视频、缺原图、解码失败都返回 `false`
    ///   且不留审计——批量任务里个别失败不该中断其余记录。
    @discardableResult
    public func rebake(
        _ capture: Capture,
        inspectorName: String,
        layout: WatermarkLayout,
        categoryName: (String) -> String = { $0 },
        in context: ModelContext
    ) throws -> Bool {
        guard let photo = capture.photos.first,
              photo.role != .video,
              !photo.originalPath.isEmpty,
              !photo.watermarkedPath.isEmpty
        else { return false }

        // 1. 原图 → 明文位图。原图本身只在内存里读，不回写。
        guard let cipher = try? store.read(relPath: photo.originalPath),
              let plain = try? crypto.decrypt(cipher),
              let image = ImageDecoder.decode(plain)
        else { return false }

        // 2. 还原字段并重新合成
        let fields = CaptureFieldBuilder.fields(
            for: capture,
            inspectorName: inspectorName,
            fieldOrder: layout.fieldOrder,
            categoryName: categoryName
        )
        // 与拍摄链路同一条换算：原图是 4032 宽，11pt 的字铺在上面就是一条糊线。
        // 重烧的调用方常常只传默认 layout，这里必须自己按画幅放大。
        let scaledLayout = layout.scaledForImageWidth(CGFloat(image.width))
        // 重烧也要带二维码：不带的话重烧会把初版的防伪码抹掉。
        // 重烧同样还原小地图：tile 是拍摄时刻的快照（存 `Capture.mapTileData`），
        // 不依赖重烧现场还有网。
        let rendered = WatermarkRenderer.render(
            image: image,
            fields: fields,
            layout: scaledLayout,
            qrPayload: photo.originalHash,
            mapTile: capture.mapTileData.flatMap { ImageDecoder.decode($0) }
        )

        guard let jpeg = try? thumbnails.fullSizeJPEGData(from: rendered) else {
            return false
        }

        // 3. 覆写水印副本（同一路径，台账里的引用不必变）
        try store.write(try crypto.encrypt(jpeg), to: photo.watermarkedPath)

        // 4. 缩略图是**独立文件**，而图库网格显示的正是它。不重写这一步会出现
        //    「重烧成功了，但图库里看到的还是旧图」——用户会直接判定功能坏了。
        //
        //    这里不用 `try?` 吞掉失败：缩略图写不进去时水印副本已经更新了，
        //    结果是「详情页新、图库旧」，只有把失败写进审计记录才解释得清。
        var thumbnailNote = ""
        if let thumbPath = photo.thumbPath, !thumbPath.isEmpty {
            do {
                guard let thumb = thumbnails.makeThumbnail(from: rendered) else {
                    thumbnailNote = "；缩略图重建失败"
                    return finish(capture: capture, inspectorName: inspectorName, thumbnailNote: thumbnailNote, in: context)
                }
                let thumbJPEG = try thumbnails.jpegData(from: thumb)
                try thumbnails.writeJPEG(thumb, forPhotoId: photo.id, rootURL: thumbRootURL)
            } catch {
                thumbnailNote = "；缩略图写入失败（图库可能仍显示旧图）"
            }
        }

        return finish(capture: capture, inspectorName: inspectorName, thumbnailNote: thumbnailNote, in: context)
    }

    /// 写审计记录并返回成功。
    ///
    /// 抽出来是因为「缩略图失败」这条路径也要留痕，不能静默返回 true。
    @discardableResult
    private func finish(
        capture: Capture,
        inspectorName: String,
        thumbnailNote: String,
        in context: ModelContext
    ) -> Bool {
        // 留痕：写明重烧时的上下文，避免日后无法解释像素为何与初版不同
        let log = AuditLog(
            action: .edit,
            field: "watermarkRebaked",
            fromValue: nil,
            toValue: "重烧于 \(Date.now.formatted(date: .numeric, time: .standard))（拍摄人：\(inspectorName)）\(thumbnailNote)"
        )
        context.insert(log)
        log.capture = capture

        return true
    }

    /// 批量重烧。逐条独立，个别失败不影响其余。
    @discardableResult
    public func rebake(
        _ captures: [Capture],
        inspectorName: String,
        layout: WatermarkLayout,
        categoryName: (String) -> String = { $0 },
        in context: ModelContext
    ) -> Int {
        captures.reduce(0) { count, capture in
            let done = (try? rebake(
                capture,
                inspectorName: inspectorName,
                layout: layout,
                categoryName: categoryName,
                in: context
            )) ?? false
            return count + (done ? 1 : 0)
        }
    }
}
