import CSCore
import Foundation
import LockedCameraCapture

/// 锁屏快拍扩展的收件人：把扩展写下的照片搬进加密库。
///
/// 扩展被挂起时系统会清空它的会话目录，所以不能等「下次打开 App 再说」——
/// App 在前台时靠 `sessionContentUpdates` 的 `.added` 实时搬；冷启动时序列会先给出
/// `.initial`（现存的全部会话目录），把上次没来得及处理的积压一次收完。
///
/// 每个目录处理完都要 `invalidateSessionContent(at:)`，系统才会真正删除它；
/// 不释放的话明文照片会一直躺在容器里。
@MainActor
final class ExtensionCaptureImporter: ObservableObject {
    static let shared = ExtensionCaptureImporter()

    /// 最近一次收件条数（界面可据此提示「已从锁屏快拍导入 N 张」）。
    @Published private(set) var lastImportedCount = 0

    private var isObserving = false

    private init() {}

    /// 挂到根视图上。幂等：重复调用不会开第二个监听。
    func start() async {
        guard !isObserving else { return }
        isObserving = true
        guard #available(iOS 18.0, *) else { return }

        let environment = AppEnvironment.shared
        let updates = LockedCameraCaptureManager.shared.sessionContentUpdates
        for await update in updates {
            switch update {
            case .initial(let urls):
                await importDirectories(urls, into: environment)
            case .added(let url):
                await importDirectories([url], into: environment)
            case .removed:
                // 目录已被系统收走，无事可做。
                break
            @unknown default:
                break
            }
        }
    }

    // MARK: - 导入

    @available(iOS 18.0, *)
    private func importDirectories(_ urls: [URL], into environment: AppEnvironment) async {
        guard !urls.isEmpty else { return }
        var imported = 0
        for directory in urls {
            let result = await importDirectory(directory, into: environment)
            imported += result.imported
            // 全部图片都已入库（非图片文件跳过）才释放目录；有失败就留着，下次启动再试。
            if !result.hasFailure {
                try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: directory)
            }
        }
        if imported > 0 {
            lastImportedCount = imported
        }
    }

    private func importDirectory(
        _ directory: URL,
        into environment: AppEnvironment
    ) async -> (imported: Int, hasFailure: Bool) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            // 目录读不到：不是图片的问题，交给系统回收。
            return (0, false)
        }

        let profile = environment.profile()
        var imported = 0
        var hasFailure = false
        for file in files where Self.isImage(file) {
            guard let data = try? Data(contentsOf: file) else {
                hasFailure = true
                continue
            }
            var draft = environment.extensionDraft()
            // 拍摄时刻取文件的修改时间——扩展在锁屏下拍完即写，这个时间就是快门时刻。
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            draft.capturedAt = modified ?? TimeSync.now()
            // 影像来源标锁屏快拍：「仅实拍」筛选与受控导入（批次 G）据此区分。
            draft.provenance = .lockscreen
            let layout = CaptureIngest.layout(for: profile, statusTitle: draft.statusTitle)
            do {
                try environment.ingest.ingestPhoto(data, draft: draft, layout: layout, in: environment.context)
                imported += 1
            } catch {
                hasFailure = true
            }
        }
        environment.save()
        return (imported, hasFailure)
    }

    private static func isImage(_ url: URL) -> Bool {
        ["jpg", "jpeg", "png", "heic", "heif"].contains(url.pathExtension.lowercased())
    }
}
