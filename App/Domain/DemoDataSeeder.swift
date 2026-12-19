import CoreGraphics
import Foundation
import SwiftData
import CSCore

/// UI 测试专用的演示数据：清空与灌入。
///
/// 仅在 `-uitest-reset`/`-uitest-seed` 启动参数下被 `AppEnvironment.init()` 调用，
/// 生产路径完全不会触达。独立成型只是为了不让生产代码（`AppEnvironment` 主体）
/// 承担测试基础设施的重量，不代表这里有什么业务价值——纯粹是搬运。
///
/// `@MainActor`：唯一调用方是 `AppEnvironment.init()`（主线程），且内部读写 SwiftData 主上下文。
@MainActor
enum DemoDataSeeder {

    /// 清空全部业务数据（工程、地点、记录、标签），并把「已看过引导」复位。
    /// 调用方负责把自己的 `currentSiteId`（UI 状态）也清掉。
    static func wipeEverything(
        captureLibrary: CaptureLibrary,
        projectDirectory: ProjectDirectory,
        profile: UserProfile,
        context: ModelContext
    ) {
        let everything = captureLibrary.captures(includeTrashed: true, in: context)
        captureLibrary.deletePermanently(everything, in: context)
        for project in projectDirectory.projects(in: context) { context.delete(project) }
        for tag in (try? context.fetch(FetchDescriptor<Tag>())) ?? [] { context.delete(tag) }
        profile.defaultProjectId = nil
        profile.hasSeenOnboarding = false
    }

    /// 灌入一批演示记录：九栏目各有分布、跨今天与昨天，含 3 条待归档与 2 条隐患。
    /// 图片是程序生成的渐变底，但走的是真实入库管线（哈希、加密、水印、缩略图一样不少）。
    ///
    /// 可重复执行：演示工程已存在就不再灌第二批（真机上反复跑截图用例时数据不会越堆越多）。
    /// 调用方据返回的地点 id 设置自己的 `currentSiteId`（UI 状态）；`nil` 表示本次跳过。
    @discardableResult
    static func seedDemoCaptures(
        profile: UserProfile,
        projectDirectory: ProjectDirectory,
        ingest: CaptureIngest,
        context: ModelContext
    ) -> String? {
        guard !projectDirectory.projects(in: context).contains(where: { $0.name == "厦沙高速" }) else {
            return nil
        }
        profile.inspectorName = "王工"
        let project = projectDirectory.createProject(name: "厦沙高速", defaultingFor: profile, in: context)
        let site = projectDirectory.createSite(
            name: "基坑东侧", lat: 24.792554, lng: 118.081748, in: project, context: context
        )
        profile.defaultProjectId = project.id

        let layout = CaptureIngest.layout(for: profile, statusTitle: "施工中")
        let items: [(BuiltInCategory, String, Bool, Int)] = [
            (.dailyPatrol, "基坑支护变形观测", true, 0),
            (.dailyPatrol, "塔吊附着装置检查", true, 0),
            (.hazard, "临边防护栏杆缺失", true, 0),
            (.dailyPatrol, "施工用电配电箱巡检", true, 0),
            (.rectifyAfter, "临边防护栏杆复检", false, 0),
            (.rectifyBefore, "脚手架连墙件整改前", false, 0),
            (.preShiftBriefing, "架子工班前安全交底", true, 0),
            (.specialEquipment, "施工升降机限位器检查", false, 0),
            (.edgeOpening, "电梯井口防护盖板", true, 1),
            (.fireHotWork, "动火作业监护记录", true, 1),
            (.civilizedConstruction, "现场材料堆放与洒水", true, 1),
            (.dailyPatrol, "临时用电线路巡查", true, 1),
            (.hazard, "基坑边坡裂缝观测", true, 1),
            (.rectifyAfter, "配电箱门锁修复复验", true, 1),
        ]
        let calendar = Calendar.current
        for (offset, entry) in items.enumerated() {
            let (category, item, archived, daysAgo) = entry
            let base = calendar.date(byAdding: .day, value: -daysAgo, to: Date.now) ?? Date.now
            let capturedAt = calendar.date(
                bySettingHour: 10, minute: 43, second: 0, of: base
            )?.addingTimeInterval(TimeInterval(-offset * 19 * 60)) ?? base
            var draft = CaptureDraft(
                categoryId: category.rawValue,
                itemName: item,
                projectId: project.id,
                siteId: site.id,
                projectName: project.name,
                siteName: site.name,
                capturedAt: capturedAt,
                lat: site.lat,
                lng: site.lng,
                address: "厦门市同安区S206(云洋路)",
                altitude: 32,
                heading: 137,
                weatherText: "多云 29度 东北风3级",
                locationAccuracy: 5,
                inspectorName: profile.inspectorName,
                isArchived: archived
            )
            draft.mapTile = nil
            let hue = Double(offset) / Double(items.count)
            guard let data = demoImage(hue: hue) else { continue }
            _ = try? ingest.ingestPhoto(data, draft: draft, layout: layout, in: context)
        }
        return site.id
    }

    /// 程序生成一张 1200×900 的双色渐变底图（JPEG），充当演示照片。
    private static func demoImage(hue: Double) -> Data? {
        let width = 1200
        let height = 900
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                CGColor(red: 0.35 + hue * 0.3, green: 0.45, blue: 0.30, alpha: 1),
                CGColor(red: 0.20, green: 0.26 + hue * 0.2, blue: 0.18, alpha: 1),
            ] as CFArray,
            locations: [0, 1]
        ) else { return nil }
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: CGFloat(height)),
            end: CGPoint(x: CGFloat(width), y: 0),
            options: []
        )
        guard let image = context.makeImage() else { return nil }
        return try? ThumbnailRenderer().jpegData(from: image, quality: 0.9)
    }
}
