import AVFoundation
import Foundation
import SwiftData
import UIKit
import CSCore

// MARK: - 新拍摄内容通知

extension Notification.Name {
    /// 新拍摄内容（照片或视频）已写入数据库。
    ///
    /// 云备份模块（`CloudBackupStore`）监听它，把新内容排入自动备份队列。
    /// 用通知而不是直接调用，是为了把拍摄链路与备份功能解耦：拍照页、确认页、
    /// 锁屏快拍收件都走 `CaptureIngest`，一处发出，要不要自动备份由备份模块自己裁决。
    static let captureStored = Notification.Name("csc.captureStored")
}

// MARK: - 拍摄上下文

/// 快门时刻冻结的拍摄上下文——成图水印与入库记录的唯一来源。
///
/// 现场先拍、回头再补的场景很常见，所以 `itemName` 允许为空（是否强制必填由
/// `UserProfile.itemNameRequired` 在快门上把关）。坐标拿不到时如实落 `0, 0`，
/// 水印层会写成「定位不可用」，绝不编造位置。
/// 从隐患详情发起的「补拍整改后证据」深链上下文。
struct HazardShootContext: Identifiable, Equatable {
    let hazardId: String
    let itemName: String
    let subcontractorID: String?
    var id: String { hazardId }
}

struct CaptureDraft: Equatable {
    var categoryId: String
    var itemName: String
    var projectId: String?
    var siteId: String?
    /// 烧录进像素的工程名快照。空串由水印层降级为「未命名工程」。
    var projectName: String
    /// 烧录进像素的地点名快照。空串由水印层降级为「未选择地点」。
    var siteName: String
    var capturedAt: Date = TimeSync.now()
    var lat: Double = 0
    var lng: Double = 0
    var address: String?
    var altitude: Double?
    var heading: Double?
    var weatherText: String?
    var locationAccuracy: Double?
    /// 定位小地图瓦片（PNG）。拍摄时刻的快照，重烧时还原。
    var mapTile: Data?
    var inspectorName: String
    /// `false` = 进「待归档」，回头统一确认。
    var isArchived: Bool = true
    /// 影像来源。拍照/录像默认 `.camera`；锁屏收件、（后续批次的）受控导入由调用方显式标。
    var provenance: CaptureProvenance = .camera
    /// 隐患责任分包商 id（批次 B 隐患流转）：确认页选 `hazard`/`rectify_before`
    /// 栏目时带上。nil = 不进隐患流转（快拍/普通栏目）。
    var subcontractorID: String? = nil
    /// 深链补拍关联的隐患 id（仅本次拍摄的草稿字段，不持久化）。
    var hazardId: String? = nil

    /// 水印首行的状态大字：有工程写「施工中」，没工程如实写「未命名工程」。
    var statusTitle: String {
        let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名工程" : "施工中"
    }
}

// MARK: - 入库

/// 把快门产物（照片字节 / 视频文件）交给 CSCore 流水线入库。
///
/// 字段组装刻意走 `CaptureFieldBuilder.fields(for:)`——与「批量重烧」是同一个函数。
/// 这样拍下去的那一版水印，和日后任何一次重烧的结果逐字一致；自己另写一套拼字段的
/// 代码，迟早会出现「初版有天气行、重烧后没有」这种说不清的差异。
@MainActor
struct CaptureIngest {
    let photoPipeline: CapturePipeline
    let videoPipeline: VideoPipeline
    /// 入库完成后回调（AppEnvironment 接上做隐患深链补拍的自动挂接）。
    /// var 带默认值：既有显式 init 不用动。
    var onCaptureIngested: ((String, CaptureDraft) -> Void)? = nil

    init(photoPipeline: CapturePipeline, videoPipeline: VideoPipeline) {
        self.photoPipeline = photoPipeline
        self.videoPipeline = videoPipeline
    }

    /// 按用户配置组装水印版式：字段顺序 + 样式 + 状态大字。
    ///
    /// `statusTitle` 是默认状态（有工程「施工中」、没工程「未命名工程」）；
    /// 用户在「水印样式」里填了自定义状态字时以用户为准。
    static func layout(for profile: UserProfile, statusTitle: String?) -> WatermarkLayout {
        let style = WatermarkStyle.decoded(from: profile.watermarkStyleJSON)
        let base = WatermarkLayout(
            fieldOrder: WatermarkFieldCatalog.sanitized(profile.watermarkFieldKeys)
        )
        var layout = style.applied(to: base)
        if layout.statusTitle == nil {
            layout.statusTitle = statusTitle
        }
        return layout
    }

    /// 水印字段。与批量重烧同源：用一个不入库的 `Capture` 探针走 `CaptureFieldBuilder`。
    func fields(for draft: CaptureDraft, fieldOrder: [String]?) -> [WatermarkField] {
        let probe = Capture(
            id: "capture-draft-probe",
            projectId: draft.projectId,
            siteId: draft.siteId,
            categoryId: draft.categoryId,
            templateId: nil,
            itemName: draft.itemName,
            projectNameSnapshot: draft.projectName,
            siteNameSnapshot: draft.siteName,
            capturedAt: draft.capturedAt,
            lat: draft.lat,
            lng: draft.lng,
            addressCache: draft.address,
            note: nil,
            altitude: draft.altitude,
            heading: draft.heading,
            weatherText: draft.weatherText,
            locationAccuracy: draft.locationAccuracy,
            mapTileData: draft.mapTile,
            isArchived: draft.isArchived
        )
        return CaptureFieldBuilder.fields(
            for: probe,
            inspectorName: draft.inspectorName,
            fieldOrder: fieldOrder,
            categoryName: CategoryDisplay.name(for:)
        )
    }

    /// 照片入库：哈希 → 加密落盘 → 烧录水印 → 加密落盘 → 缩略图 → 建记录。
    ///
    /// 全程同步跑在调用线程上，只给「不在拍照交互里」的调用方用（锁屏快拍收件、
    /// 演示数据）。拍照页与确认页请走 `ingestPhotoInBackground`，否则界面会被冻住。
    /// 调用方负责 `context.save()`。
    @discardableResult
    func ingestPhoto(
        _ data: Data,
        draft: CaptureDraft,
        layout: WatermarkLayout,
        in context: ModelContext
    ) throws -> CaptureResult {
        let result = try photoPipeline.run(photoInput(data, draft: draft, layout: layout), in: context)
        notifyCaptureStored()
        return result
    }

    /// 照片入库（后台版）：哈希、解码、AES-GCM 加密、水印渲染、三次落盘这些重活
    /// 放到并发执行器上，主线程只算水印字段、做 SwiftData 插入。
    /// 拍完之后界面不再被同步流水线冻住——快拍路径必须走这里。
    ///
    /// 分工依据：字段组装只做字符串拼接、依赖草稿的界面态快照，留在主线程；
    /// `CaptureInput` 是 Sendable 值类型，跨线程携带安全；`ModelContext` 不允许
    /// 跨线程，插入必须回主线程做。调用方负责 `context.save()`。
    @discardableResult
    func ingestPhotoInBackground(
        _ data: Data,
        draft: CaptureDraft,
        layout: WatermarkLayout,
        in context: ModelContext
    ) async throws -> CaptureResult {
        let input = photoInput(data, draft: draft, layout: layout)
        let pipeline = photoPipeline
        // prepare 是 nonisolated 的纯重活：detached 到用户发起优先级的并发执行器，
        // 主线程零等待；等它回来再在主线程插入建关系。
        let prepared = try await Task.detached(priority: .userInitiated) {
            try pipeline.prepare(input)
        }.value
        let result = pipeline.insert(prepared, input: input, in: context)
        notifyCaptureStored()
        onCaptureIngested?(result.captureId, draft)
        return result
    }

    /// 新内容已写入数据库：通知云备份模块（要不要自动备份由它裁决）。
    private func notifyCaptureStored() {
        NotificationCenter.default.post(name: .captureStored, object: nil)
    }

    /// 拍照入库的输入：原图字节 + 快门时刻冻结的草稿 + 同源的水印字段与版式。
    private func photoInput(_ data: Data, draft: CaptureDraft, layout: WatermarkLayout) -> CaptureInput {
        CaptureInput(
            originalData: data,
            categoryId: draft.categoryId,
            templateId: nil,
            itemName: draft.itemName,
            projectId: draft.projectId,
            siteId: draft.siteId,
            projectNameSnapshot: draft.projectName,
            siteNameSnapshot: draft.siteName,
            capturedAt: draft.capturedAt,
            lat: draft.lat,
            lng: draft.lng,
            addressCache: draft.address,
            note: nil,
            altitude: draft.altitude,
            heading: draft.heading,
            weatherText: draft.weatherText,
            locationAccuracy: draft.locationAccuracy,
            mapTile: draft.mapTile,
            photoRole: .cover,
            watermarkFields: fields(for: draft, fieldOrder: layout.fieldOrder),
            watermarkLayout: layout,
            isArchived: draft.isArchived,
            provenance: draft.provenance,
            subcontractorID: draft.subcontractorID
        )
    }

    /// 视频入库：读出字节、取首帧做缩略图，交给 `VideoPipeline`。
    /// 入库后**不**删除源文件——是否删除由调用方决定（确认页可能还要播放它）。
    @discardableResult
    func ingestVideo(
        at url: URL,
        duration: TimeInterval,
        draft: CaptureDraft,
        in context: ModelContext
    ) async throws -> VideoResult {
        let videoData = try Data(contentsOf: url)
        guard let thumbnail = await Self.videoThumbnailJPEG(at: url) else {
            throw CaptureIngestError.thumbnailFailed
        }
        let input = VideoInput(
            videoData: videoData,
            thumbnailJPEG: thumbnail,
            durationSeconds: duration,
            categoryId: draft.categoryId,
            itemName: draft.itemName,
            projectId: draft.projectId,
            siteId: draft.siteId,
            projectNameSnapshot: draft.projectName,
            siteNameSnapshot: draft.siteName,
            capturedAt: draft.capturedAt,
            lat: draft.lat,
            lng: draft.lng,
            addressCache: draft.address,
            note: nil,
            altitude: draft.altitude,
            heading: draft.heading,
            weatherText: draft.weatherText,
            isArchived: draft.isArchived,
            provenance: draft.provenance,
            subcontractorID: draft.subcontractorID
        )
        let result = try videoPipeline.persist(input, in: context)
        // 与照片同一通知：自动备份只认「有新内容入库」这一件事。
        notifyCaptureStored()
        onCaptureIngested?(result.captureId, draft)
        return result
    }

    /// 视频首帧 JPEG（长边 ≤ 1024）。先取 0.5 秒处，时长不足再退回起点。
    static func videoThumbnailJPEG(at url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        let candidates = [CMTime(seconds: 0.5, preferredTimescale: 600), .zero]
        for time in candidates {
            if let (image, _) = try? await generator.image(at: time) {
                return UIImage(cgImage: image).jpegData(compressionQuality: 0.82)
            }
        }
        return nil
    }
}

enum CaptureIngestError: Error, LocalizedError {
    case thumbnailFailed
    case watermarkCanvasFailed

    var errorDescription: String? {
        switch self {
        case .thumbnailFailed: "无法生成视频缩略图"
        case .watermarkCanvasFailed: "无法创建水印画布"
        }
    }
}

// MARK: - 应用环境

/// 全应用共享的服务容器：数据库、密钥、文件、流水线与常用查询。
///
/// 视图通过 `@EnvironmentObject` 拿到它；所有写操作都从这里过，避免界面层绕过
/// `AuditLog` 直接改字段（归档、移动、编辑、删除各有其守门人）。
///
/// 本类对外的方法签名与调用方式保持不变；真正的业务逻辑收在 `App/Domain/` 下的
/// 六个独立类型里（`HazardWorkflow`、`ProjectDirectory`、`CaptureLibrary`、
/// `CaptureEditingFacade`、`VideoWatermarkBurner`、`DemoDataSeeder`），
/// 本类退化为依赖持有者 + 状态容器 + 转发壳，可以脱离 SwiftUI 环境单独构造测试。
@MainActor
final class AppEnvironment: ObservableObject {
    static let shared = AppEnvironment()

    /// 当前拍摄的默认地点（隶属默认工程）。存在 UserDefaults 而不是加一列：
    /// 这是界面选择状态，不是取证事实。
    @Published var currentSiteId: String? {
        didSet { UserDefaults.standard.set(currentSiteId, forKey: Self.currentSiteKey) }
    }

    /// 最近一次操作的错误提示（弹层/toast 用）。
    @Published var lastError: String?

    /// 是否需要弹出使用引导（首次启动为真，看完/跳过即清；设置页可重放）。
    /// 界面观察这个标志而不是 `profile.hasSeenOnboarding`：引导消失要立即生效，不等人重查库。
    @Published var needsOnboarding = false

    /// 检查项词库的变更计数：增删词条走 SwiftData，界面靠 bump 它立即刷新建议列表。
    @Published var checklistRevision = 0

    /// 界面主题（跟随系统 / 浅色 / 深色）。根视图据此设置 `preferredColorScheme`；
    /// 改动走 `setThemeMode` 落库并立即全 App 生效。
    @Published var themeMode: ThemeMode = .system

    /// 正在烧水印的视频照片 id。详情页与播放器据此显示「烧录中」，完成即移除。
    @Published var pendingVideoBurnIds: Set<String> = []
    /// 深链补拍上下文：隐患详情「去补拍」写入；拍摄入库后自动消费并清空。
    @Published var pendingHazardShoot: HazardShootContext?
    /// 切到相机 tab 的钩子（App 根在 TabView 处注入）。
    var switchToCameraTab: (() -> Void)?

    let container: ModelContainer
    let store: FileStore
    let crypto: FileCrypto
    /// 缩略图根目录（`Caches/`），明文、可被系统回收。
    let thumbRoot: URL
    let images: ImageLoader
    var ingest: CaptureIngest
    let rebaker: WatermarkRebaker

    /// 业务域类型：职责单一、可独立构造测试，本类只负责持有与转发。
    let hazardWorkflow = HazardWorkflow()
    let projectDirectory = ProjectDirectory()
    let monthlyReportGenerator = MonthlyReportGenerator()
    let captureLibrary: CaptureLibrary
    let captureEditing = CaptureEditingFacade()

    private let deleter: CaptureDeleter
    /// 仅供 `deleteProject`/`deleteSite` 内部使用：孤儿记录重新归属与工程/地点
    /// 删除要落在同一次 `save()` 里，不经过 `move(_:to:site:)` 公开壳（它自己会存一次盘）。
    private let mover = CaptureMover()

    private static let currentSiteKey = "cscamera.currentSiteId"

    var context: ModelContext { container.mainContext }

    init() {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let thumbRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]

        // 主密钥：首次启动生成并写进钥匙串；之后每次启动读同一把。
        let keyStore = KeychainKeyStore()
        let keyData: Data
        do {
            keyData = try keyStore.loadKey()
        } catch KeyStoreError.itemNotFound {
            let fresh = FileCrypto.generateKeyData()
            try? keyStore.store(fresh)
            keyData = fresh
        } catch {
            // 读不到旧密钥（非正常环境）：用一把临时钥匙让界面还能起来，
            // 旧照片解不开时会如实报错，好过直接崩溃在启动页。
            keyData = FileCrypto.generateKeyData()
        }

        // 密钥长度不是 32 字节（钥匙串条目损坏）时同样退到临时钥匙，不让启动失败。
        let crypto: FileCrypto
        if let loaded = try? FileCrypto(keyData: keyData) {
            crypto = loaded
        } else {
            // generateKeyData() 恒为 32 字节，这里的构造不会抛。
            crypto = try! FileCrypto(keyData: FileCrypto.generateKeyData())
        }
        let store = FileStore(rootURL: documents)
        let container: ModelContainer
        do {
            container = try ModelContainerFactory.makeContainer()
        } catch {
            // 库打不开（磁盘满、迁移失败）：退到内存库，保证相机仍可拍、仍可导出。
            do {
                container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
            } catch {
                // 连内存库都建不出来，说明是 SwiftData schema 本身的问题，而非磁盘/迁移——
                // 这不是能靠「再退一步」救回来的故障，继续运行只会在后续每次数据操作上
                // 崩溃在更难定位的位置。给出明确诊断信息后终止，好过把一次性构造失败
                // 伪装成「不会抛」的 `try!`。
                fatalError("无法创建 SwiftData 容器（磁盘与内存均失败）：\(error)")
            }
        }

        self.container = container
        self.crypto = crypto
        self.store = store
        self.thumbRoot = thumbRoot
        self.images = ImageLoader(crypto: crypto, store: store, thumbRoot: thumbRoot)
        let photoPipeline = CapturePipeline(crypto: crypto, store: store, thumbRootURL: thumbRoot)
        let videoPipeline = VideoPipeline(store: store, crypto: crypto)
        self.ingest = CaptureIngest(photoPipeline: photoPipeline, videoPipeline: videoPipeline)
        self.rebaker = WatermarkRebaker(
            store: store,
            crypto: crypto,
            thumbnails: ThumbnailRenderer(),
            thumbRootURL: thumbRoot
        )
        let deleter = CaptureDeleter(store: store, thumbRootURL: thumbRoot)
        self.deleter = deleter
        self.captureLibrary = CaptureLibrary(deleter: deleter)
        self.currentSiteId = UserDefaults.standard.string(forKey: Self.currentSiteKey)
        // 冷启动恢复上次选定的主题（库打不开退内存库时 profile 也能读到）。
        themeMode = profile().themeMode

        // UI 测试专用：清空数据的开关必须排在 `ensureSeed` 之前——
        // 首次引导是否出现，取决于档案里「已看过引导」的标记。
        let arguments = CommandLine.arguments
        if arguments.contains("-uitest-reset") {
            DemoDataSeeder.wipeEverything(
                captureLibrary: captureLibrary,
                projectDirectory: projectDirectory,
                profile: profile(),
                context: context
            )
            currentSiteId = nil
            save()
        }

        ensureSeed()
        purgeTemporaryFiles()
        purgeExpiredTrash()

        // UI 测试专用启动参数：真机截图验收时灌一批演示记录，图库/详情才有内容可看。
        if arguments.contains("-uitest-reset") || arguments.contains("-uitest-seed") {
            if let siteId = DemoDataSeeder.seedDemoCaptures(
                profile: profile(),
                projectDirectory: projectDirectory,
                ingest: ingest,
                context: context
            ) {
                currentSiteId = siteId
            }
            save()
        }
        // 激活云备份总控：它在初始化时注册「新内容入库」的监听、恢复持久化状态。
        // 不在启动时建它，用户第一次进设置页之前自动备份都不会被触发。
        // 放在演示数据灌完之后：演示数据不该被当成新拍摄内容排进备份队列。
        // 隐患深链补拍：入库完成后由回调触发自动挂接（判定/落库都是 AppEnvironment 的事）。
        ingest.onCaptureIngested = { [weak self] captureId, draft in
            self?.autoAttachHazardIfNeeded(captureId: captureId, draft: draft)
        }
        _ = CloudBackupStore.shared
    }

    // MARK: - 启动

    /// 冷启动校时：失败静默，保住旧偏移（现场永远以拍到为先）。
    func calibrateTime() async {
        await TimeSyncService.shared.calibrate()
    }

    /// 写入九栏目、用户配置单例与内置检查项词库。幂等，每次启动调用。
    private func ensureSeed() {
        // 内置九栏目补种已收敛进 CSCore：只补缺、不改存量（id/name/sortOrder 都不碰），
        // 与 `swift test` 共用同一实现，避免 App/测试两套播种逻辑漂移。
        _ = CategoryCatalog.seedBuiltIns(in: context)
        _ = profile()
        _ = ChecklistSeeder.seed(in: context)
        // 存量档案升级后 hasSeenOnboarding 同为默认 false——自动化运行显式跳过引导。
        needsOnboarding = !profile().hasSeenOnboarding && !LaunchFlags.skipOnboarding
        save()
    }

    /// 清掉上次异常退出留下的明文录像/播放临时文件。
    private func purgeTemporaryFiles() {
        let temporary = FileManager.default.temporaryDirectory
        _ = TemporaryVideoCleaner.purge(in: temporary)
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        for url in leftovers where url.lastPathComponent.hasPrefix("record-") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - 持久化

    func save() {
        do {
            try context.save()
        } catch {
            lastError = "保存失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 主题

    /// 切换界面主题：写回配置单例落库，`@Published` 同步驱动根视图立即换肤。
    func setThemeMode(_ mode: ThemeMode) {
        guard mode != themeMode else { return }
        themeMode = mode
        profile().themeMode = mode
        save()
    }

    // MARK: - 用户配置与工程

    /// 用户配置单例；不存在时创建。
    func profile() -> UserProfile {
        let id = UserProfile.singletonId
        let descriptor = FetchDescriptor<UserProfile>(predicate: #Predicate { $0.id == id })
        if let existing = (try? context.fetch(descriptor))?.first {
            return existing
        }
        let created = UserProfile()
        context.insert(created)
        save()
        return created
    }

    func projects() -> [Project] { projectDirectory.projects(in: context) }

    // MARK: - 使用引导

    /// 看完或跳过引导：持久化「已看过」，立即撤下引导层。
    func finishOnboarding() {
        profile().hasSeenOnboarding = true
        save()
        needsOnboarding = false
    }

    /// 设置页「使用引导」重放：只置运行时标志，不回写 `hasSeenOnboarding`。
    func replayOnboarding() {
        needsOnboarding = true
    }

    // MARK: - 检查项词库

    /// 某栏目的常用检查项：内置词条在前（按 `sortOrder`），自定义词条在后（按创建时间）。
    func checklistItems(categoryId: String) -> [ChecklistItem] {
        let descriptor = FetchDescriptor<ChecklistItem>(
            predicate: #Predicate { $0.categoryId == categoryId },
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]
        )
        let items = (try? context.fetch(descriptor)) ?? []
        return items.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            if lhs.isBuiltIn { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt < rhs.createdAt
        }
    }

    /// 「存为常用」：同一栏目下不重名才插入。成功后 bump `checklistRevision` 让建议行立即刷新。
    @discardableResult
    func addCustomChecklistItem(name: String, categoryId: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !checklistItems(categoryId: categoryId).contains(where: { $0.name == trimmed }) else {
            return false
        }
        context.insert(
            ChecklistItem(name: trimmed, categoryId: categoryId, isBuiltIn: false, sortOrder: 0)
        )
        save()
        checklistRevision += 1
        return true
    }

    /// 删除词条。内置词条（`isBuiltIn`）随版本分发，拒绝删除。
    @discardableResult
    func deleteChecklistItem(_ item: ChecklistItem) -> Bool {
        guard !item.isBuiltIn else { return false }
        context.delete(item)
        save()
        checklistRevision += 1
        return true
    }

    // MARK: - 巡查提醒（853号令第15条：按频次提醒巡查）

    /// 当前全部逾期（或从未排查过）的检查项——全库检查项与全库取证记录各扫一遍。
    func overdueChecklistItems(now: Date = Date.now) -> [InspectionReminderCalculator.OverdueItem] {
        let items = (try? context.fetch(FetchDescriptor<ChecklistItem>())) ?? []
        let captures = (try? context.fetch(FetchDescriptor<Capture>())) ?? []
        return InspectionReminderCalculator.overdueItems(
            checklistItems: items, captures: captures, now: now, calendar: .current
        )
    }

    /// 设置页开关同步点：关着就撤掉全部待发提醒；开着就按当前逾期情况重排。
    func syncChecklistReminders() {
        guard profile().checklistReminderEnabled else {
            ChecklistReminderScheduler.shared.cancelAll()
            return
        }
        ChecklistReminderScheduler.shared.syncAll(overdueChecklistItems())
    }

    // MARK: - 重大隐患倒查统计（853号令第17/18条）

    /// 180日内同一单元同类重大隐患满足阈值的命中清单；口径见 `MajorHazardLookback`。
    func majorHazardLookbackHits(windowDays: Int = 180, threshold: Int = 3) -> [MajorHazardLookback.Hit] {
        let hazards = (try? context.fetch(FetchDescriptor<Hazard>())) ?? []
        return MajorHazardLookback.lookbackHits(
            hazards: hazards, windowDays: windowDays, threshold: threshold, calendar: .current
        )
    }

    // MARK: - 重大事故隐患判定表（853号令第17条）

    /// 判定表全部条目，按展示顺序。目录从空开始，由用户维护（见模型文件头注释）。
    func majorHazardCriteria() -> [MajorHazardCriterion] {
        let descriptor = FetchDescriptor<MajorHazardCriterion>(
            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 新增一条判定条目，追加在末尾；`sourceNote` 留空按「待核对」处理。
    @discardableResult
    func addMajorHazardCriterion(text: String, sourceNote: String) -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return false }
        let trimmedNote = sourceNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextOrder = (majorHazardCriteria().map(\.sortOrder).max() ?? -1) + 1
        context.insert(
            MajorHazardCriterion(
                text: trimmedText,
                sourceNote: trimmedNote.isEmpty ? "待核对" : trimmedNote,
                sortOrder: nextOrder
            )
        )
        save()
        return true
    }

    /// 删除一条判定条目。已经被某些历史隐患单勾过的条目照样允许删——那些单据按 id 留痕，
    /// 不会因为条目本身被删就丢失「当时勾了什么」的记录。
    func deleteMajorHazardCriterion(_ criterion: MajorHazardCriterion) {
        context.delete(criterion)
        save()
    }

    // MARK: - 月检报告（853号令第19条）

    /// 全部月检报告，按周期倒序；`projectId` 传 nil 不筛工程。
    func monthlyReports(projectId: String? = nil) -> [MonthlyInspectionReport] {
        let all = (try? context.fetch(FetchDescriptor<MonthlyInspectionReport>(
            sortBy: [SortDescriptor(\.periodStart, order: .reverse)]
        ))) ?? []
        guard let projectId else { return all }
        return all.filter { $0.projectId == projectId }
    }

    /// 生成（或重新生成未签字版）某工程某自然月的报告。`projectId` 为 nil 代表「全部工程」。
    @discardableResult
    func generateMonthlyReport(projectId: String?, periodStart: Date, periodEnd: Date) throws -> MonthlyInspectionReport {
        let name = projectId.flatMap { project(id: $0)?.name } ?? "全部工程"
        let report = try monthlyReportGenerator.generate(
            projectId: projectId, projectName: name,
            periodStart: periodStart, periodEnd: periodEnd,
            in: context, store: store, crypto: crypto
        )
        save()
        return report
    }

    /// 签字固化：姓名 + 时间戳确认，重新落盘最终版 PDF 并算哈希。
    func signMonthlyReport(_ report: MonthlyInspectionReport, signerName: String) throws {
        let name = report.projectId.flatMap { project(id: $0)?.name } ?? "全部工程"
        try monthlyReportGenerator.sign(
            report, signerName: signerName, projectName: name,
            in: context, store: store, crypto: crypto
        )
        save()
    }

    /// 解密读出某月检报告当前落盘的 PDF 明文，供预览/分享。
    func monthlyReportPDFData(_ report: MonthlyInspectionReport) -> Data? {
        monthlyReportGenerator.pdfData(for: report, store: store, crypto: crypto)
    }

    func sites(of projectId: String) -> [Site] { projectDirectory.sites(of: projectId, in: context) }

    func project(id: String?) -> Project? { projectDirectory.project(id: id, in: context) }

    // MARK: - 分包商与隐患（批次 B 隐患闭环）

    func subcontractors(of projectId: String?) -> [Subcontractor] {
        projectDirectory.subcontractors(of: projectId, in: context)
    }

    func subcontractor(id: String?) -> Subcontractor? {
        projectDirectory.subcontractor(id: id, in: context)
    }

    func defaultSubcontractorId(for projectId: String?) -> String? {
        projectDirectory.defaultSubcontractorId(for: projectId)
    }

    func setDefaultSubcontractorId(_ id: String?, for projectId: String?) {
        projectDirectory.setDefaultSubcontractorId(id, for: projectId)
    }

    /// 隐患库（台账用）：未删除归属过滤交给界面，这里按签发时间倒序。
    func hazards() -> [Hazard] { hazardWorkflow.hazards(in: context) }

    func hazard(id: String) -> Hazard? { hazardWorkflow.hazard(id: id, in: context) }

    /// 发起隐患（拍摄确认页保存时调用）。
    @discardableResult
    func issueHazard(
        for capture: Capture,
        subcontractor: Subcontractor?,
        content: String? = nil,
        deadline: Date?
    ) -> Hazard? {
        do {
            let hazard = try hazardWorkflow.issue(
                for: capture,
                subcontractor: subcontractor,
                content: content,
                deadline: deadline,
                inspectorName: profile().inspectorName,
                in: context
            )
            save()
            return hazard
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// 状态流转（确认页/详情页共用守门人）。
    @discardableResult
    func transitionHazard(_ hazard: Hazard, to status: HazardStatus, reviewResult: String? = nil) -> Bool {
        do {
            try hazardWorkflow.transition(hazard, to: status, reviewResult: reviewResult)
            save()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func site(id: String?) -> Site? { projectDirectory.site(id: id, in: context) }

    var currentProject: Project? { project(id: profile().defaultProjectId) }
    var currentSite: Site? { site(id: currentSiteId) }

    /// 切换默认工程：当前地点跟着切到该工程的第一个地点（没有就清空）。
    func selectProject(_ id: String?) {
        profile().defaultProjectId = id
        currentSiteId = id.flatMap { sites(of: $0).first?.id }
        save()
    }

    func selectSite(_ id: String?) {
        currentSiteId = id
    }

    @discardableResult
    func createProject(name: String) -> Project {
        let project = projectDirectory.createProject(name: name, defaultingFor: profile(), in: context)
        save()
        return project
    }

    /// 删除工程：其地点级联删除；挂在下面的记录改为「未归档」（索引变化，写审计）。
    func deleteProject(_ project: Project) {
        let projectId = project.id
        let orphans = captures().filter { $0.projectId == projectId }
        mover.move(orphans, to: nil, site: nil, in: context)
        projectDirectory.delete(project, in: context)
        if profile().defaultProjectId == projectId {
            profile().defaultProjectId = projects().first?.id
            currentSiteId = nil
        }
        save()
    }

    @discardableResult
    func createSite(name: String, lat: Double, lng: Double, in project: Project) -> Site {
        let site = projectDirectory.createSite(name: name, lat: lat, lng: lng, in: project, context: context)
        save()
        return site
    }

    func deleteSite(_ site: Site) {
        let siteId = site.id
        let orphans = captures().filter { $0.siteId == siteId }
        mover.move(orphans, to: nil, site: nil, in: context)
        projectDirectory.delete(site, in: context)
        if currentSiteId == siteId {
            currentSiteId = nil
        }
        save()
    }

    // MARK: - 查询

    /// 全部可见记录（不含回收站），按拍摄时间倒序。
    func captures(includeTrashed: Bool = false) -> [Capture] {
        captureLibrary.captures(includeTrashed: includeTrashed, in: context)
    }

    func capture(id: String) -> Capture? { captureLibrary.capture(id: id, in: context) }

    // MARK: - 隐患深链补拍（853号令整改闭环）

    /// 从隐患详情发起补拍：记录上下文并切到相机 tab。
    func beginHazardShoot(hazardId: String, itemName: String, subcontractorID: String?) {
        pendingHazardShoot = HazardShootContext(
            hazardId: hazardId,
            itemName: itemName,
            subcontractorID: subcontractorID
        )
        switchToCameraTab?()
    }

    func endHazardShoot() {
        pendingHazardShoot = nil
    }

    /// 拍后自动挂接：草稿带隐患 id 且判定通过（整改后栏目/不早于签发/未挂他人）
    /// → `capture.hazardAfter = hazard`。照片与视频的入库统一路径都调用这里。
    /// 无论成败都清空深链上下文——一张照片只服务一次补拍意图。
    func autoAttachHazardIfNeeded(captureId: String, draft: CaptureDraft) {
        defer {
            if pendingHazardShoot?.hazardId == draft.hazardId { endHazardShoot() }
        }
        guard let hazardId = draft.hazardId,
              let hazard = hazard(id: hazardId),
              let capture = capture(id: captureId),
              HazardPairing.canAutoAttach(capture: capture, to: hazard) else { return }
        capture.hazardAfter = hazard
        save()
    }


    /// 回收站里的记录，最近删除的在前。
    func trashedCaptures() -> [Capture] { captureLibrary.trashedCaptures(in: context) }

    /// 当前归档工程名；记录已失去工程时退回烧录时的快照名。
    func projectName(for capture: Capture) -> String {
        project(id: capture.projectId)?.name ?? capture.projectNameSnapshot
    }

    func siteName(for capture: Capture) -> String {
        site(id: capture.siteId)?.name ?? capture.siteNameSnapshot
    }

    /// 缩略图的磁盘位置（明文 JPEG，在 `Caches/thumbs/`）。
    func thumbURL(for photo: Photo) -> URL? {
        guard let path = photo.thumbPath, !path.isEmpty else { return nil }
        return thumbRoot.appendingPathComponent(
            ThumbnailRenderer.storagePath(fromAssetRelPath: path)
        )
    }

    /// 一条记录是否是视频。
    func isVideo(_ capture: Capture) -> Bool {
        capture.photos.first?.role == .video
    }

    // MARK: - 归档 / 回收站 / 编辑（全部留审计）

    func archive(_ list: [Capture]) {
        captureLibrary.archive(list, in: context)
        save()
    }

    func unarchive(_ list: [Capture]) {
        captureLibrary.unarchive(list, in: context)
        save()
    }

    /// 移入回收站（软删除）。落盘文件一个不动，保留期内可恢复。
    func trash(_ list: [Capture]) {
        captureLibrary.trash(list, in: context)
        save()
    }

    func restore(_ list: [Capture]) {
        captureLibrary.restore(list, in: context)
        save()
    }

    /// 彻底删除：先删文件、再删记录（`CaptureDeleter` 的顺序，中途失败不留悬空引用）。
    func deletePermanently(_ list: [Capture]) {
        captureLibrary.deletePermanently(list, in: context)
        save()
    }

    /// 清掉超过保留期的回收站记录。
    func purgeExpiredTrash() {
        captureLibrary.purgeExpiredTrash(in: context)
    }

    func setNote(_ note: String, for capture: Capture) {
        captureEditing.setNote(note, for: capture, in: context)
        save()
    }

    func setTags(_ names: [String], for capture: Capture) {
        captureEditing.setTags(names, for: capture, in: context)
        save()
    }

    /// 当前库里的全部标签名（去重排序）。
    func allTagNames() -> [String] { captureEditing.allTagNames(in: context) }

    func move(_ list: [Capture], to project: Project?, site: Site?) {
        captureEditing.move(list, to: project, site: site, in: context)
        save()
    }

    /// 用当前设置重烧一条记录的水印。
    ///
    /// 视频走「后台重新烧录」：解密源片 → 现行版式重新合成 → 替换水印版文件，
    /// 异步进行（见 `burnVideoWatermark`），这里只负责接单并返回已受理。
    /// 照片维持同步重烧；缺原图返回 `false`。
    @discardableResult
    func rebake(_ capture: Capture) -> Bool {
        if isVideo(capture) {
            Task { await burnVideoWatermark(for: capture) }
            return true
        }
        let layout = CaptureIngest.layout(
            for: profile(),
            statusTitle: capture.projectNameSnapshot.isEmpty ? "未命名工程" : "施工中"
        )
        let done = (try? rebaker.rebake(
            capture,
            inspectorName: profile().inspectorName,
            layout: layout,
            categoryName: CategoryDisplay.name(for:),
            in: context
        )) ?? false
        save()
        return done
    }

    /// 批量重烧。逐条进行，条与条之间让出主线程，界面不卡死。
    func rebake(_ list: [Capture]) async -> Int {
        var done = 0
        for capture in list {
            if rebake(capture) { done += 1 }
            await Task.yield()
        }
        return done
    }

    // MARK: - 视频水印后台烧录

    /// 视频入库后开烧（不阻塞确认页关闭）。找不到记录静默返回。
    func startVideoWatermarkBurn(captureId: String) {
        guard let capture = capture(id: captureId) else { return }
        Task { await burnVideoWatermark(for: capture) }
    }

    /// 启动补烧：上次退出（杀进程/断电）时没烧完的视频，这次启动继续。
    /// 已带水印的（`watermarkedPath` 非空）视为完成，不重烧。
    func resumePendingVideoBurns() async {
        let pending = captures(includeTrashed: false)
            .filter { isVideo($0) }
            .compactMap { $0.photos.first }
            .filter { $0.watermarkedPath.isEmpty }
        guard !pending.isEmpty else { return }
        let ids = pending.compactMap(\.capture?.id)
        for captureId in ids {
            guard let capture = capture(id: captureId) else { continue }
            await burnVideoWatermark(for: capture)
        }
    }

    /// 烧录主体：维护「烧录中」标志与失败提示，实际编排交给 `VideoWatermarkBurner`。
    ///
    /// 重烧语义：`watermarkedPath` 已有值时先删旧文件再写新值——幂等。
    func burnVideoWatermark(for capture: Capture) async {
        guard let photo = capture.photos.first, photo.role == .video else { return }
        guard !pendingVideoBurnIds.contains(photo.id) else { return }
        pendingVideoBurnIds.insert(photo.id)
        do {
            try await VideoWatermarkBurner.burn(
                photo: photo,
                capture: capture,
                profile: profile(),
                store: store,
                crypto: crypto,
                images: images,
                thumbRoot: thumbRoot,
                context: context
            )
            save()
        } catch {
            // 烧录失败不打扰现场拍摄：原片完好，重烧/重启补烧都能再来一次。
            lastError = "视频水印烧录失败：\(error.localizedDescription)"
        }
        pendingVideoBurnIds.remove(photo.id)
    }

    // MARK: - 锁屏快拍扩展的收件上下文

    /// 扩展拍下的照片没有定位、没有检查项：进「待归档」，用当前默认工程与拍摄人。
    func extensionDraft() -> CaptureDraft {
        let profile = profile()
        let project = currentProject
        let site = currentSite
        return CaptureDraft(
            categoryId: CategoryDisplay.default.rawValue,
            itemName: "",
            projectId: project?.id,
            siteId: site?.id,
            projectName: project?.name ?? "",
            siteName: site?.name ?? "",
            inspectorName: profile.inspectorName,
            isArchived: false
        )
    }
}
