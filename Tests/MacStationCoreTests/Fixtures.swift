import CSCore
import CoreGraphics
import Foundation
import ImageIO
@testable import MacStationCore
import UniformTypeIdentifiers
import XCTest

// MARK: - 备份包夹具

/// 构造一个真实形态的备份包（manifest.json + key.wrap + library.enc + files/）。
/// 全部走 CSCore 的真实加密 API——测试里没有捷径可走，密文必须能被解开。
enum TestPackageFactory {

    struct Fixture {
        let packageURL: URL
        let manifest: BackupManifest
        let masterKey: Data
        let password: String
        let payload: LibraryPayload
    }

    /// 固定时刻（避免 ISO8601 秒级截断带来的比较噪声）。
    static let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    /// 造一份库快照：2 个工程、2 个地点、3 个栏目、5 条记录
    /// （隐患 2 条、回收站 1 条、区间外 1 条）。
    static func makePayload() -> LibraryPayload {
        let daily = BuiltInCategory.dailyPatrol.rawValue
        let hazard = BuiltInCategory.hazard.rawValue
        let fire = BuiltInCategory.fireHotWork.rawValue

        func capture(
            _ id: String,
            project: String?,
            site: String?,
            category: String,
            itemName: String,
            offsetDays: Int,
            hour: Int,
            note: String? = nil,
            trashed: Bool = false,
            archived: Bool = true
        ) -> CaptureDTO {
            // 「第 N 天第 M 小时」按本地日历语义构造（从当天 0 点起算），
            // 而不是对 baseDate 直接加秒——baseDate 的时刻未必在本地 0 点，
            // 直接加秒会让「小时」跨过本地午夜，日期断言随之漂移。
            let dayStart = Calendar.current.startOfDay(for: baseDate)
            let at = Calendar.current.date(byAdding: .day, value: offsetDays, to: dayStart)!
                .addingTimeInterval(TimeInterval(hour * 3600))
            return CaptureDTO(
                id: id,
                projectId: project,
                siteId: site,
                categoryId: category,
                templateId: nil,
                itemName: itemName,
                projectNameSnapshot: project.map { "快照-\($0)" } ?? "",
                siteNameSnapshot: site.map { "快照-\($0)" } ?? "",
                capturedAt: at,
                lat: 31.0,
                lng: 121.0,
                addressCache: nil,
                note: note,
                altitude: nil,
                heading: nil,
                locationAccuracy: nil,
                weatherText: nil,
                mapTileData: nil,
                deletedAt: trashed ? at : nil,
                isArchived: archived,
                tagIds: []
            )
        }

        return LibraryPayload(
            exportedAt: baseDate,
            projects: [
                ProjectDTO(id: "p-1", name: "滨江住宅楼", createdAt: baseDate),
                ProjectDTO(id: "p-2", name: "BRT 高架", createdAt: baseDate),
            ],
            sites: [
                SiteDTO(id: "s-1", name: "东区基坑", lat: 31.1, lng: 121.1, projectId: "p-1"),
                SiteDTO(id: "s-2", name: "西段桥面", lat: 31.2, lng: 121.2, projectId: "p-2"),
            ],
            categories: [
                CategoryDTO(id: daily, name: "日常巡检", sortOrder: 0),
                CategoryDTO(id: hazard, name: "隐患记录", sortOrder: 1),
                CategoryDTO(id: fire, name: "消防动火", sortOrder: 2),
            ],
            templates: [],
            watermarkRules: [],
            captures: [
                // 区间内（以「现在」往回 1~3 天的固定锚不成立——区间由用例自选，
                // 这里用相对 baseDate 的绝对天数，用例构造区间时对齐 baseDate）。
                capture("c-1", project: "p-1", site: "s-1", category: daily, itemName: "临边防护检查", offsetDays: 0, hour: 9, note: "护栏完好"),
                capture("c-2", project: "p-1", site: "s-1", category: hazard, itemName: "电线私拉乱接", offsetDays: 0, hour: 10, note: "已口头警告"),
                capture("c-3", project: "p-2", site: "s-2", category: hazard, itemName: "脚手架连墙件缺失", offsetDays: 1, hour: 14, note: nil),
                capture("c-4", project: "p-2", site: "s-2", category: fire, itemName: "动火作业看护", offsetDays: 1, hour: 15),
                // 回收站（不计入统计）
                capture("c-5", project: "p-1", site: "s-1", category: daily, itemName: "误拍删除", offsetDays: 1, hour: 16, trashed: true),
            ],
            photos: [],
            fileAssets: [],
            tags: [],
            auditLogs: [],
            userProfile: nil,
            checklistItems: []
        )
    }

    /// 把快照落成备份包。`mediaBytes` 额外写一条媒体文件
    /// （`Photos/original/<id>.enc`，密文入库清单）。
    static func makePackage(
        in directory: URL,
        payload: LibraryPayload,
        password: String = "site-pass-2026",
        mediaBytes: Data? = nil,
        mediaRelPath: String = "Photos/original/origin.enc"
    ) throws -> Fixture {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let masterKey = FileCrypto.generateKeyData()
        let crypto = try FileCrypto(keyData: masterKey)

        // library.enc
        let libraryCipher = try crypto.encrypt(payload.encoded())
        try libraryCipher.write(to: directory.appendingPathComponent("library.enc"))

        // key.wrap
        let envelope = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)
        try envelope.encoded().write(to: directory.appendingPathComponent("key.wrap"))

        // files/ + 清单条目
        var entries: [BackupFileEntry] = []
        if let mediaBytes {
            let cipher = try crypto.encrypt(mediaBytes)
            let fileURL = directory
                .appendingPathComponent("files")
                .appendingPathComponent(mediaRelPath)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try cipher.write(to: fileURL)
            entries.append(
                BackupFileEntry(
                    path: mediaRelPath,
                    byteCount: cipher.count,
                    sha256: BackupHashing.sha256Hex(of: cipher)
                )
            )
        }

        let manifest = BackupManifest(
            createdAt: baseDate,
            deviceName: "测试机 iPhone",
            appVersion: "0.1.0 (1)",
            recordCount: payload.recordCount,
            files: entries
        )
        try manifest.encoded().write(to: directory.appendingPathComponent("manifest.json"))

        return Fixture(
            packageURL: directory,
            manifest: manifest,
            masterKey: masterKey,
            password: password,
            payload: payload
        )
    }
}

// MARK: - 图片夹具

/// 渲染一张内嵌防伪二维码的 PNG（白底 + 左上角二维码），供验真引擎测试。
enum TestImageFactory {

    static func pngData(_ image: CGImage) -> Data {
        let buffer = NSMutableData()
        guard let consumer = CGDataConsumer(data: buffer as CFMutableData),
              let destination = CGImageDestinationCreateWithDataConsumer(
                  consumer,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              ) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        // 不 finalize 就拿不到字节——编码器在 finalize 时才落数据。
        CGImageDestinationFinalize(destination)
        return buffer as Data
    }

    /// 白底画布，二维码 payload 按**原生尺寸**（1:1）画入左上角。
    /// 缩放绘制会把码点插值糊掉，检测器时读时不读（曾复现为偶发失败）。
    static func imageWithQR(payload: String) -> CGImage? {
        guard let qr = QRCodeRenderer.makeImage(payload: payload, scale: 4) else { return nil }
        let qrSide = max(CGFloat(qr.width), CGFloat(qr.height))
        let width = max(400, Int(qrSide) + 32)
        let height = max(300, Int(qrSide) + 32)
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(qr, in: CGRect(x: 16, y: 16, width: qrSide, height: qrSide))
        return context.makeImage()
    }

    /// 无二维码的纯色图。
    static func plainImage() -> CGImage? {
        let width = 200
        let height = 120
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// 64 位十六进制串（每个字节两字符）。
    static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 临时目录

/// 每个用例独立的临时目录（自动清理，创建即存在）。
final class TempDirectory {
    let url: URL

    init(test: XCTestCase, name: String) {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacStationCoreTests-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        test.addTeardownBlock {
            try? FileManager.default.removeItem(at: self.url)
        }
    }
}
