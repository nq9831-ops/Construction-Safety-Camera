import XCTest
@testable import CSCore

/// 备份密码封装/解封主密钥：正确密码成功、错误密码失败、两次封装密文不同。
///
/// 迭代次数用生产默认值（600,000）：测试与生产走完全相同的参数，
/// 不给「测试里弱参数」留成为默认值的机会。单次 wrap/unwrap 亚秒级，总量可控。
final class BackupKeyWrapTests: XCTestCase {

    private let masterKey = FileCrypto.generateKeyData()
    private let password = "工地备份2026!"

    /// 正确密码：解封应完整还原主密钥。
    func testUnwrapWithCorrectPasswordReturnsMasterKey() throws {
        let envelope = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)
        let unwrapped = try BackupKeyWrapper.unwrap(envelope, password: password)
        XCTAssertEqual(unwrapped, masterKey)
    }

    /// 错误密码：GCM 认证失败，统一抛 wrongPassword。
    func testUnwrapWithWrongPasswordFails() throws {
        let envelope = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)
        XCTAssertThrowsError(try BackupKeyWrapper.unwrap(envelope, password: "别的密码")) { error in
            XCTAssertEqual(error as? BackupKeyError, .wrongPassword)
        }
    }

    /// 空密码拒绝（派生前置检查）。
    func testEmptyPasswordRejected() {
        XCTAssertThrowsError(
            try BackupKeyWrapper.deriveWrapKey(password: "", salt: Data(repeating: 1, count: 32), iterations: 1000)
        )
    }

    /// 两次封装的密文必须不同：每次生成新随机盐，杜绝「同密码同盐」重放。
    func testTwoWrapsProduceDifferentCiphertexts() throws {
        let first = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)
        let second = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)

        XCTAssertNotEqual(first.salt, second.salt, "盐必须是每次随机的")
        XCTAssertNotEqual(first.wrapped, second.wrapped, "同一密钥两次封装的密文不应相同")
        // 尽管密文不同，两个信封都能用同一密码解出同一主密钥。
        XCTAssertEqual(try BackupKeyWrapper.unwrap(first, password: password), masterKey)
        XCTAssertEqual(try BackupKeyWrapper.unwrap(second, password: password), masterKey)
    }

    /// 密文被翻转一个字节 → 认证失败，按 wrongPassword 处理（不泄露篡改细节）。
    func testTamperedEnvelopeFails() throws {
        var envelope = try BackupKeyWrapper.wrap(masterKey: masterKey, password: password)
        // 翻转密文最后一个字节（GCM tag 区）。
        let last = envelope.wrapped.count - 1
        envelope.wrapped[last] ^= 0xFF
        XCTAssertThrowsError(try BackupKeyWrapper.unwrap(envelope, password: password)) { error in
            XCTAssertEqual(error as? BackupKeyError, .wrongPassword)
        }
    }

    /// 用现成封装密钥封装（自动备份链路）：盐与迭代由调用方持有，密码不出场。
    func testWrapWithCachedWrapKeyRoundTrips() throws {
        let salt = Data((0..<32).map { UInt8($0) })
        let wrapKey = try BackupKeyWrapper.deriveWrapKey(
            password: password, salt: salt, iterations: BackupKeyWrapper.defaultIterations
        )
        let envelope = try BackupKeyWrapper.wrap(
            masterKey: masterKey, wrapKey: wrapKey, salt: salt, iterations: BackupKeyWrapper.defaultIterations
        )
        // 两条路径等价：现成封装密钥解封，或用密码重新派生后解封，结果一致。
        XCTAssertEqual(try BackupKeyWrapper.unwrap(envelope, wrapKey: wrapKey), masterKey)
        XCTAssertEqual(try BackupKeyWrapper.unwrap(envelope, password: password), masterKey)
    }

    /// 封装时主密钥长度不符要拒绝，不做静默截断。
    func testWrapRejectsShortMasterKey() {
        let shortKey = Data(repeating: 1, count: 16)
        XCTAssertThrowsError(try BackupKeyWrapper.wrap(masterKey: shortKey, password: password)) { error in
            XCTAssertEqual(error as? BackupKeyError, .invalidMasterKeyLength(16))
        }
    }

    /// 盐过短拒绝：盐是防彩虹表的第一道闸，不能妥协。
    func testDeriveRejectsShortSalt() {
        XCTAssertThrowsError(
            try BackupKeyWrapper.deriveWrapKey(password: "x", salt: Data(repeating: 1, count: 8), iterations: 1000)
        ) { error in
            XCTAssertEqual(error as? BackupKeyError, .saltTooShort(8))
        }
    }
}
