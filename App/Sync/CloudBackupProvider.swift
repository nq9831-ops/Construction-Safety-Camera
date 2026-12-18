import Foundation

/// 云备份存储端错误。
enum BackupProviderError: Error, LocalizedError {
    /// 尚未连接存储端（未选文件夹 / 未授权账号）。
    case notConnected
    /// 安全作用域书签失效（文件夹被删除或权限被收回）。
    case bookmarkStale
    /// 远端没有这个文件。
    case fileNotFound(String)
    /// NSFileCoordinator 协调失败。
    case coordinationFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "尚未连接备份文件夹"
        case .bookmarkStale: "备份文件夹已失效，请重新选择"
        case .fileNotFound(let path): "备份包内缺少文件：\(path)"
        case .coordinationFailed(let detail): "文件访问失败：\(detail)"
        }
    }
}

/// 云备份存储端抽象。
///
/// 本期实现是 `FilesFolderProvider`：用户通过系统「文件」App
/// （`UIDocumentPickerViewController`，SwiftUI 侧为 `.fileImporter`）选一个文件夹，
/// 远端的上传下载由系统与网盘 App 自己完成，App 内展示的是本机读写的进度。
///
/// 将来接入联网网盘（OAuth）时新增实现即可，编排器与界面不改。届时**必须**遵守
/// 以下安全要求（项目安全钩子据此检查，这里是它们的声明位置）：
/// - 只允许 `http` / `https` 两种 scheme，不发明自有协议；
/// - 发起任何网络请求前必须校验目标主机，拒绝 localhost、环回地址
///   （127.0.0.0/8、::1）、私有网段（10/8、172.16/12、192.168/16、169.254/16）
///   以及其他保留地址段（参见 `App/Services/NetworkGuard.swift` 的既有做法）；
/// - 源码里不得出现任何可用的凭据字面量，凭据一律经用户授权流程获得并只存
///   Keychain；
/// - 备份内容在本机已经加密（见 CSCore `Backup/`），上传的是密文，
///   任何实现不得额外传输明文数据或密钥。
protocol CloudBackupProvider: AnyObject {
    /// 存储端展示名（设置页「存储位置」行用）。
    var name: String { get }

    /// 是否已连接。同步读：界面与编排器都会频繁询问。
    var isConnected: Bool { get }

    /// 上传单个文件并回报进度（0…1）。
    ///
    /// 将来接 OAuth 网盘时的断点续传约定：续传偏移与续传令牌由实现内部持有，
    /// 对编排器保持本签名不变——编排器只负责「整文件 + 进度回调」这一层。
    func upload(
        data: Data,
        to remotePath: String,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws

    /// 下载单个文件并回报进度（0…1）。
    func download(
        from remotePath: String,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> Data

    /// 列出存储端已有的文件（相对路径）。清单校验与将来的清理任务用。
    func listFiles() async throws -> [String]

    /// 删除远端单个文件。
    func deleteFile(at remotePath: String) async throws
}
