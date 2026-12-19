import CSCore
import CoreImage
import CoreGraphics
import CryptoKit
import Foundation
import UniformTypeIdentifiers

// MARK: - 二维码解码

/// 从图片里读出防伪二维码的载荷。
///
/// 拍摄端约定（CSCore `CapturePipeline`）：二维码内容 = 原图字节的 SHA-256
/// 十六进制（小写 64 位）。水印图把这个码画在画幅一角，宽度约为短边 12%——
/// 按比例缩图后检测即可，超大原图直接喂给检测器会拖慢一两个数量级。
enum QRDecoder {

    static func payloads(in image: CGImage) -> [String] {
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        guard let detector else { return [] }

        // 大图先缩到长边 ≤ 2000 再检测（二维码仍占足够像素，速度差一个量级）；
        // 缩图读不到再试原分辨率一次（兜底极端裁切/小码场景）。
        let maxEdge = max(image.width, image.height)
        var imageToScan = image
        if maxEdge > 2000 {
            let scale = CGFloat(2000) / CGFloat(maxEdge)
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            if let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let resized = context.makeImage() { imageToScan = resized }
            }
        }

        func scan(_ cgImage: CGImage) -> [String] {
            let ciImage = CIImage(cgImage: cgImage)
            let features = detector.features(in: ciImage)
            return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        }

        let fromScaled = scan(imageToScan)
        if !fromScaled.isEmpty { return fromScaled }
        return scan(image)
    }
}

// MARK: - 验真引擎

/// 拖入文件的验真判定（对 App 侧 `VerifyView` 的三段校验同一套语义）：
///
/// 1. **认形态**：文件字节的 SHA-256（视频也走这一步——拍摄端对视频字节算哈希）。
/// 2. **查库**：与当前库快照里每条 `Photo.originalHash` 比对——命中即「强结论」，
///    因为库里存的是拍摄瞬间对原图字节算的哈希，相等 = 拖入的字节就是原图字节。
/// 3. **读防伪码**：未命中且是图片 → 解出图内二维码：
///    - 码内容命中库里某条原图哈希 → 拖入的是水印图/衍生文件（防伪码为真）；
///    - 码内容 == 文件哈希 → 文件自带防伪码且自洽，但库中没有该记录（未导入的包）；
///    - 码内容 ≠ 文件哈希 → **篡改嫌疑**（防伪码对不上当前字节）；
///    - 读不到码 → 无证据（非本 App 图片，或码被裁掉）。
enum VerificationEngine {

    /// 单次验真的完整结果。
    struct VerificationResult: Identifiable, Equatable, Sendable {
        let id = UUID()
        let fileName: String
        let fileSize: Int64
        let fileHash: String
        let outcome: Outcome
        let checkedAt: Date
    }

    /// 结论。每个 case 自带供展示/报告使用的证据。
    enum Outcome: Equatable, Sendable {
        /// 文件字节哈希命中库中记录（最强结论：与拍摄底片逐位一致）。
        case matchedRecord(RecordSummary)
        /// 防伪二维码命中库中某条记录的原图哈希——文件是水印图/衍生图，
        /// 原图本身在库里（`qrPayload` 即命中记录的原图哈希）。
        case derivedWatermark(RecordSummary, qrPayload: String)
        /// 二维码内哈希与文件哈希一致，但库中没有这条记录（可能来自未导入的备份包）。
        case selfConsistent(qrPayload: String)
        /// 二维码内哈希与文件哈希不一致——文件可能被改动过。
        case tamperSuspected(qrPayload: String)
        /// 无证据：不是图片、读不到二维码，或码内容不是本 App 的哈希形态。
        case noEvidence(detail: String)
    }

    /// 命中的记录摘要（结果面板与 PDF 报告共用）。
    struct RecordSummary: Equatable, Sendable {
        let captureID: String
        let capturedAt: Date
        let categoryID: String
        let itemName: String
        let projectName: String
        let siteName: String
        let note: String?
        let originalHash: String
        let photoID: String
    }

    /// 没有激活备份包时的比对空间（只做文件内防伪码自洽校验）。
    static let emptyPayload = LibraryPayload(
        exportedAt: .distantPast,
        projects: [], sites: [], categories: [], templates: [], watermarkRules: [],
        captures: [], photos: [], fileAssets: [], tags: [], auditLogs: [],
        userProfile: nil, checklistItems: []
    )

    // MARK: 入口（文件 URL：流式哈希，不整读大文件）

    /// 对磁盘上的文件做验真。哈希按 1 MiB 分块流式计算，
    /// 只有图片路径才把字节读进内存（视频不读，避免 GB 级驻留）。
    static func verify(fileAt url: URL, payload: LibraryPayload) throws -> VerificationResult {
        let hash = try sha256Hex(ofFileAt: url)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let fileName = url.lastPathComponent

        let isImage = UTType(filenameExtension: url.pathExtension)?
            .conforms(to: .image) ?? false

        // 图片：读入内存走二维码链路；其他（视频等）：仅哈希比对。
        var imageData: Data?
        if isImage {
            imageData = try Data(contentsOf: url)
        }
        return verifyCore(
            fileName: fileName,
            fileSize: Int64(size),
            fileHash: hash,
            imageData: imageData,
            payload: payload
        )
    }

    /// 对已持有的字节做验真（小文件直接走）。
    static func verify(fileName: String, data: Data, payload: LibraryPayload) -> VerificationResult {
        verifyCore(
            fileName: fileName,
            fileSize: Int64(data.count),
            fileHash: BackupHashing.sha256Hex(of: data),
            imageData: data,
            payload: payload
        )
    }

    // MARK: 核心（哈希已知）

    /// 判定核心。`internal` 而非 `private`：单测需要直接给定 fileHash 构造
    /// 「二维码自洽」这类现实里需要密码学巧合才能出现的分支。
    static func verifyCore(
        fileName: String,
        fileSize: Int64,
        fileHash: String,
        imageData: Data?,
        payload: LibraryPayload
    ) -> VerificationResult {
        let checkedAt = Date.now

        // 1. 强结论：文件哈希命中库中原图哈希。
        if let hit = photoByHash(fileHash, in: payload) {
            return VerificationResult(
                fileName: fileName,
                fileSize: fileSize,
                fileHash: fileHash,
                outcome: .matchedRecord(summary(of: hit, payload: payload)),
                checkedAt: checkedAt
            )
        }

        // 2. 图片才走二维码链路（视频不烧水印，没有防伪码）。
        guard let data = imageData, let image = ImageDecoder.decode(data) else {
            return result(
                fileName: fileName, fileSize: fileSize, hash: fileHash, checkedAt: checkedAt,
                outcome: .noEvidence(
                    detail: imageData == nil
                        ? "文件不是图片（视频等媒体不烧水印码），只能按文件哈希比对，未能命中库中记录。"
                        : "图片解码失败（数据损坏或格式不认识），无法读取防伪二维码。"
                )
            )
        }
        let codes = QRDecoder.payloads(in: image)
        guard let qrPayload = codes.first, !qrPayload.isEmpty else {
            return result(
                fileName: fileName, fileSize: fileSize, hash: fileHash, checkedAt: checkedAt,
                outcome: .noEvidence(detail: "图中没有读出防伪二维码。可能不是本 App 出片的图片，或二维码被裁切/遮挡。")
            )
        }

        // 3. 码内容形态校验：64 位十六进制才是本 App 的防伪码。
        let payloadLower = qrPayload.lowercased()
        let hashlike = payloadLower.count == 64 && payloadLower.allSatisfy { $0.isHexDigit }
        guard hashlike else {
            return result(
                fileName: fileName, fileSize: fileSize, hash: fileHash, checkedAt: checkedAt,
                outcome: .noEvidence(detail: "读出了二维码，但内容不是本 App 的防伪码（64 位哈希）。")
            )
        }

        // 4. 码 → 库：水印图/衍生图的判定。
        if let hit = photoByHash(payloadLower, in: payload) {
            return VerificationResult(
                fileName: fileName,
                fileSize: fileSize,
                fileHash: fileHash,
                outcome: .derivedWatermark(
                    summary(of: hit, payload: payload),
                    qrPayload: payloadLower
                ),
                checkedAt: checkedAt
            )
        }

        // 5. 码 ↔ 文件自洽性。
        if payloadLower == fileHash {
            return result(
                fileName: fileName, fileSize: fileSize, hash: fileHash, checkedAt: checkedAt,
                outcome: .selfConsistent(qrPayload: payloadLower)
            )
        }
        return result(
            fileName: fileName, fileSize: fileSize, hash: fileHash, checkedAt: checkedAt,
            outcome: .tamperSuspected(qrPayload: payloadLower)
        )
    }

    // MARK: 工具

    private static func result(
        fileName: String, fileSize: Int64, hash: String, checkedAt: Date, outcome: Outcome
    ) -> VerificationResult {
        VerificationResult(
            fileName: fileName,
            fileSize: fileSize,
            fileHash: hash,
            outcome: outcome,
            checkedAt: checkedAt
        )
    }

    /// 哈希 → 命中的照片（相机端约定：originalHash 对原图编码字节算，小写 hex）。
    private static func photoByHash(_ hash: String, in payload: LibraryPayload) -> PhotoDTO? {
        payload.photos.first { ($0.originalHash ?? "").lowercased() == hash }
    }

    /// 照片 → 记录摘要（工程/地点优先用当前归档名，缺则退回拍摄快照名）。
    static func summary(of photo: PhotoDTO, payload: LibraryPayload) -> RecordSummary {
        guard let capture = payload.captures.first(where: { $0.id == photo.captureId }) else {
            // 照片悬空（理论不该发生）：给一个不撒谎的摘要。
            return RecordSummary(
                captureID: photo.captureId ?? "",
                capturedAt: .distantPast,
                categoryID: "",
                itemName: "（记录缺失）",
                projectName: "未命名工程",
                siteName: "未选地点",
                note: nil,
                originalHash: photo.originalHash ?? "",
                photoID: photo.id
            )
        }
        let projectName = capture.projectId.flatMap { id in
            payload.projects.first { $0.id == id }?.name
        } ?? capture.projectNameSnapshot
        let siteName = capture.siteId.flatMap { id in
            payload.sites.first { $0.id == id }?.name
        } ?? capture.siteNameSnapshot
        return RecordSummary(
            captureID: capture.id,
            capturedAt: capture.capturedAt,
            categoryID: capture.categoryId,
            itemName: capture.itemName,
            projectName: projectName.isEmpty ? "未命名工程" : projectName,
            siteName: siteName.isEmpty ? "未选地点" : siteName,
            note: capture.note,
            originalHash: photo.originalHash ?? "",
            photoID: photo.id
        )
    }

    /// 大文件流式 SHA-256（1 MiB 分块，内存占用恒定）。
    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
