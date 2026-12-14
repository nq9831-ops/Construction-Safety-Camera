import XCTest

import CSCore

/// `KeychainKeyStore` 的**类型层**验收。
///
/// 本文件刻意不实例化 `KeychainKeyStore`，也不调用它的任何实例方法：
/// 构造实例没有副作用（初始化器只记录 service/account），但真正的风险在访问——
/// 本机没有有效代码签名身份，headless 测试宿主访问 data-protection keychain 会得到
/// `errSecMissingEntitlement` 或弹出系统授权框。因此钥匙串读写路径由
/// `CryptoTests` 的 `MemoryKeyStore` 在协议层覆盖，这里只用编译期约束确认
/// 「生产实现确实实现了这个协议」以及「标识常量与 App Bundle 对齐」。
final class KeychainConformanceTests: XCTestCase {

    /// 编译期约束：泛型参数要求 `T: KeyStore`，传入即证明遵循协议。
    private func requireKeyStore<T: KeyStore>(_: T.Type) {}

    /// 编译期约束：`KeyStore` 声明为 `Sendable`，跨 actor 传递前必须成立。
    private func requireSendable<T: Sendable>(_: T.Type) {}

    func testKeychainKeyStoreConformsToKeyStore() {
        requireKeyStore(KeychainKeyStore.self)
    }

    func testKeychainKeyStoreIsSendable() {
        requireSendable(KeychainKeyStore.self)
    }

    func testDefaultIdentifiersMatchAppBundle() {
        // 两个 static let 由编译期常量构成，读取不触发任何钥匙串操作。
        XCTAssertEqual(KeychainKeyStore.defaultService, "com.csc.construction-safety-camera")
        XCTAssertEqual(KeychainKeyStore.defaultAccount, "file-encryption-master-key")
    }
}
