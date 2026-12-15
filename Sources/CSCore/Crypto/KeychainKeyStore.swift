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

    /// 是否允许这条密钥随 iCloud 钥匙串同步到用户的其他设备。
    ///
    /// **这是本项目唯一会削弱现有安全边界的开关**，默认 `false`：
    /// - `false` → `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，密钥与设备绑定，
    ///   换机后旧照片解不开。
    /// - `true`  → `kSecAttrAccessibleWhenUnlocked` + `kSecAttrSynchronizable`，
    ///   换机能继续解密（用户明确选择的代价）。
    ///
    /// 两条不变量：主密钥**永不写明文到文件**（只走 Keychain API）；
    /// 同步出去的是密钥条目本身，原图/水印图明文永不离开沙盒。
    public let synchronizable: Bool

    /// 只记录定位条目的标识，不触碰钥匙串。
    public init(
        service: String = KeychainKeyStore.defaultService,
        account: String = KeychainKeyStore.defaultAccount,
        synchronizable: Bool = false
    ) {
        self.service = service
        self.account = account
        self.synchronizable = synchronizable
    }

    /// 定位一条密钥的基础查询项。同步与不同步是**两组互不相通的条目**：
    /// 查询时必须带上同样的 `kSecAttrSynchronizable`，否则会互相读不到。
    private var identity: [String: Any] {
        var dict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if synchronizable {
            dict[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        return dict
    }

    /// 写入时附加的属性。可访问性随同步开关切换——这是安全边界的实际落点。
    private var valueAttributes: [String: Any] {
        var dict: [String: Any] = [
            kSecAttrAccessible as String: synchronizable
                ? kSecAttrAccessibleWhenUnlocked
                : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        if synchronizable {
            dict[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        return dict
    }

    public func loadKey() throws -> Data {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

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
        var attributes = valueAttributes
        attributes[kSecValueData as String] = key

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
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.unhandled(status)
        }
    }

    /// 把一条不同步的密钥迁到同步条目（或反过来）。
    ///
    /// 切换同步开关时必须走这一步：`kSecAttrSynchronizable` 是查询键的一部分，
    /// 两边的条目在系统里是两条互不相通的东西。只改开关而不搬迁，
    /// 结果是「打开同步之后旧照片全解不开了」。
    ///
    /// - Returns: 是否发生了搬迁（源不存在时返回 `false`）。
    @discardableResult
    public static func migrate(
        from source: KeychainKeyStore,
        to destination: KeychainKeyStore
    ) throws -> Bool {
        guard source.synchronizable != destination.synchronizable else { return false }

        guard let key = try? source.loadKey() else { return false }
        // 先写目标再删源：中途失败最多留下两份相同密钥，不会把唯一一份弄丢。
        // 反过来（先删后写）在中途失败时会直接丢掉主密钥——那等于所有照片永久解不开。
        try destination.store(key)
        try? source.delete()
        return true
    }
}
