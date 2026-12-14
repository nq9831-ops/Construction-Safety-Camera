import Foundation
import Security

/// 密钥保管错误。
public enum KeyStoreError: Error, Equatable {
    /// 保管区内还没有密钥（首次启动的正常状态）。
    case itemNotFound
    /// 查到的条目不是预期的数据形态。
    case unexpectedData
    /// Security 框架返回的非预期状态码。
    case unhandled(OSStatus)
}

/// 对称密钥保管协议。
///
/// 方法均可失败：读取可能因条目不存在或设备锁定而失败，写入可能因钥匙串权限失败。
/// 测试用内存实现替换，生产用 `KeychainKeyStore`。
public protocol KeyStore: Sendable {
    /// 读取 32 字节原始密钥。条目不存在时抛 `KeyStoreError.itemNotFound`。
    func loadKey() throws -> Data
    /// 写入密钥，已存在则覆盖。
    func store(_ key: Data) throws
    /// 删除密钥。条目不存在不算失败。
    func delete() throws
}

/// 具体实现见 `KeychainKeyStore.swift`（基于 Security 框架的钥匙串保管）。

