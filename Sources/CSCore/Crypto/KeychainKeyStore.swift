import Foundation
import Security

/// 基于钥匙串的密钥保管实现。
///
/// 存放于 `kSecClassGenericPassword`，可访问性为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`：
/// 设备锁定时不可读，且不随 iCloud 备份迁移到其他设备——密钥与设备绑定。
///
/// 生命周期约定（与 headless 运行环境直接相关）：
/// - 初始化器只保存 service/account 两个标识字符串，**不发起任何钥匙串操作**——
///   不创建条目、不查询、不做「首次启动探测」。
/// - 全部 `SecItem*` 调用都落在 `loadKey()` / `store(_:)` / `delete()` 三个实例方法内，
///   由调用方按需触发。
///
/// 这样拆分的原因是钥匙串访问依赖进程的签名与权限上下文：无有效签名身份或未在
/// 应用沙盒中运行的进程（CI、单元测试宿主）访问 data-protection keychain 会得到
/// `errSecMissingEntitlement`，或在交互环境中弹出系统授权框。把访问推迟到方法调用，
/// 使「装配对象」与「真正读写密钥」解耦——构造一个实例永远不会产生副作用。
public struct KeychainKeyStore: KeyStore {
    /// 默认服务标识，与 App 的 Bundle Identifier 对齐。
    public static let defaultService = "com.csc.construction-safety-camera"
    /// 默认账户标识，标识「文件加密主密钥」这一条。
    public static let defaultAccount = "file-encryption-master-key"

    public let service: String
    public let account: String

    /// 只记录定位条目的两个标识，不触碰钥匙串。
    public init(service: String = KeychainKeyStore.defaultService,
                account: String = KeychainKeyStore.defaultAccount) {
        self.service = service
        self.account = account
    }

    public func loadKey() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                throw KeyStoreError.unexpectedData
            }
            return data
        case errSecItemNotFound:
            throw KeyStoreError.itemNotFound
        default:
            throw KeyStoreError.unhandled(status)
        }
    }

    public func store(_ key: Data) throws {
        // 先查后写会留一个「查完到写入」的空窗；这里用 update-then-add：
        // 条目存在则原地更新，不存在才新增，避免中途删掉旧密钥。
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]

        var status = SecItemUpdate(identity as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = identity
            insert.merge(attributes) { current, _ in current }
            status = SecItemAdd(insert as CFDictionary, nil)
        }

        guard status == errSecSuccess else {
            throw KeyStoreError.unhandled(status)
        }
    }

    public func delete() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.unhandled(status)
        }
    }
}
