@preconcurrency import Photos
import UIKit

/// 存入系统相册。只申请 `.addOnly`「仅添加」权限——取证 App 没有理由读用户相册，
/// 权限最小化是隐私合规的底线，也是给用户的明确承诺。
final class PhotoLibrarySaver {

    static let shared = PhotoLibrarySaver()
    private init() {}

    enum SaveError: Error { case denied, failed }

    /// 申请「仅添加」权限。authorized / limited 均视为可用
    /// （limited 下新建资产不受影响，被限的只是读取）。
    func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// 逐张写入。任一张失败抛 `failed`，已写入的不回滚——相册是用户资产，App 无权代删。
    func save(_ images: [UIImage]) async throws {
        try await ensureAuthorized()
        for image in images {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    _ = PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
            } catch {
                throw SaveError.failed
            }
        }
    }

    /// 视频文件写入。先查文件存在再进 performChanges：目标不存在时
    /// creationRequestForAssetFromVideo 只会返回 nil 静默无操作，不会报错。
    func saveVideo(at fileURL: URL) async throws {
        try await ensureAuthorized()
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw SaveError.failed
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            }
        } catch {
            throw SaveError.failed
        }
    }

    /// 授权检查：已授权直接过；未决定则当场申请；被拒/受限抛 `denied`，
    /// 不引导跳设置页——那属于 UI 层的职责。
    private func ensureAuthorized() async throws {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            return
        case .notDetermined:
            guard await requestAuthorization() else { throw SaveError.denied }
        default:
            throw SaveError.denied
        }
    }
}
