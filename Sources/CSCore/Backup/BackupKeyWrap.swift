import CommonCrypto
import CryptoKit
import Foundation
import Security

// MARK: - 错误

/// 密钥封装/解封错误。
public enum BackupKeyError: Error, Equatable {
    /// key.wrap 的 KDF 标识不是本实现写出的那种。参数为实际读到的标识。
    case unsupportedKDF(String)
    /// 盐长度不满足最低安全要求（< 16 字节）。
    case saltTooShort(Int)
    /// 迭代次数非法（≤ 0）。
    case invalidIterations(Int)
    /// GCM 认证失败：密码不对，或 key.wrap 被篡改。二者对外统一按「密码不对」处理，
    /// 不区分细节——攻击者也无法借区分结果探测密文内容。
    case wrongPassword
    /// CommonCrypto 的 PBKDF2 返回非 0 状态码。
    case pbkdf2Failed
    /// 待封装的主密钥不是 32 字节。参数为实际字节数。
    case invalidMasterKeyLength(Int)
}

// MARK: - 信封

/// `key.wrap` 文件的内容：用「备份密码派生的封装密钥」把主密钥包起来。
///
/// 密码本身**绝不落盘、不写日志**——落盘的只有 KDF 参数（盐、迭代次数）与密文。
/// 盐与迭代次数随信封一起写进备份包，新手机上只需要密码就能解封，
/// 不依赖本机任何 Keychain 条目。
public struct KeyWrapEnvelope: Codable, Equatable, Sendable {

    /// 信封结构版本。将来改字段必须递增并在解码端兼容。
    public static let currentVersion = 1

    /// 结构版本号。
    public var version: Int
    /// KDF 标识，本实现固定为 `BackupKeyWrapper.kdfIdentifier`。
    public var kdf: String
    /// PBKDF2 迭代次数。
    public var iterations: Int
    /// 随机盐。JSON 编码为 base64。
    public var salt: Data
    /// 被封装的主密钥密文（AES-GCM combined：nonce 12 | 密文 32 | tag 16）。
    public var wrapped: Data

    public init(iterations: Int, salt: Data, wrapped: Data) {
        self.version = KeyWrapEnvelope.currentVersion
        self.kdf = BackupKeyWrapper.kdfIdentifier
        self.iterations = iterations
        self.salt = salt
        self.wrapped = wrapped
    }

    /// 编码为 key.wrap 的字节。
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// 从字节解码信封并校验结构与 KDF 标识。
    public static func decode(from data: Data) throws -> KeyWrapEnvelope {
        do {
            let envelope = try JSONDecoder().decode(KeyWrapEnvelope.self, from: data)
            guard envelope.version == currentVersion else {
                throw BackupFormatError.unsupportedKeyWrapVersion(envelope.version)
            }
            guard envelope.kdf == BackupKeyWrapper.kdfIdentifier else {
                throw BackupKeyError.unsupportedKDF(envelope.kdf)
            }
            return envelope
        } catch let error as BackupFormatError {
            throw error
        } catch let error as BackupKeyError {
            throw error
        } catch {
            throw BackupFormatError.malformed("key.wrap 无法解析：\(error.localizedDescription)")
        }
    }
}

// MARK: - 封装器

/// 主密钥的密码封装（wrap）与解封（unwrap）。
///
/// 派生链路：备份密码 + 随机盐 → PBKDF2-HMAC-SHA256（≥ 600,000 迭代）→ 32 字节封装密钥
/// → AES-GCM 封装 32 字节主密钥 → `key.wrap`。
///
/// 600,000 次迭代是刻意的：把离线穷举的每次尝试成本抬高到毫秒级，
/// 弱密码才有实际意义的防护。代价是每次 wrap/unwrap 约 0.1–0.5 秒 CPU，
/// 封装发生在后台执行器上，不占主线程。
///
/// 两条不变量：
/// - 密码与派生出的封装密钥**不写日志、不落盘**（封装密钥可由本机 Keychain 暂存，
///   那是同一安全边界内的介质，见 App 层 `CloudBackupStore`）；
/// - 解封失败统一抛 `wrongPassword`，GCM 认证失败（篡改）与密码错误不可区分。
public enum BackupKeyWrapper {

    /// KDF 标识。写进信封，读取端据此拒绝不认识算法的信封。
    public static let kdfIdentifier = "PBKDF2-HMAC-SHA256"

    /// 生产封装使用的迭代次数（≥ 600,000）。
    public static let defaultIterations = 600_000

    /// 派生密钥长度（字节）= 主密钥长度（AES-256）。
    private static let derivedKeyLength = 32

    /// 随机盐字节数。32 字节让「同密码 + 不同盐」的碰撞概率可以忽略。
    private static let saltLength = 32

    // MARK: 派生

    /// PBKDF2-HMAC-SHA256 派生 32 字节封装密钥。
    ///
    /// 走 CommonCrypto 的 `CCKeyDerivationPBKDF`（Apple 官方推荐的等价做法），
    /// 而不是自己拼 HMAC 链：官方实现经过充分审查，且迭代在 C 层完成，无额外开销。
    public static func deriveWrapKey(
        password: String,
        salt: Data,
        iterations: Int
    ) throws -> Data {
        guard !password.isEmpty else { throw BackupKeyError.wrongPassword }
        guard salt.count >= 16 else { throw BackupKeyError.saltTooShort(salt.count) }
        guard iterations > 0 else { throw BackupKeyError.invalidIterations(iterations) }

        let passwordBytes = Array(password.utf8)
        let saltBytes = Array(salt)
        var derived = Data(repeating: 0, count: derivedKeyLength)

        let status = derived.withUnsafeMutableBytes { (derivedRaw: UnsafeMutableRawBufferPointer) in
            saltBytes.withUnsafeBufferPointer { saltPtr in
                passwordBytes.withUnsafeBufferPointer { passwordPtr in
                    // 密码按 CChar（Int8）传入：UTF-8 字节 > 127 时位型不变，
                    // PBKDF2 只按字节长度取用，不做字符串解析。
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        UnsafeRawPointer(passwordPtr.baseAddress!).assumingMemoryBound(to: CChar.self),
                        passwordBytes.count,
                        UnsafeRawPointer(saltPtr.baseAddress!).assumingMemoryBound(to: UInt8.self),
                        saltBytes.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        derivedKeyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw BackupKeyError.pbkdf2Failed }
        return derived
    }

    // MARK: 封装（备份方向）

    /// 用备份密码封装主密钥：生成随机盐，派生封装密钥，AES-GCM 加密主密钥。
    ///
    /// 每次调用都生成**新的随机盐**，因此同一密码、同一主密钥两次封装得到的
    /// 信封密文不同（测试据此验证「不重用盐」）。
    public static func wrap(
        masterKey: Data,
        password: String,
        iterations: Int = defaultIterations
    ) throws -> KeyWrapEnvelope {
        let salt = randomSalt()
        let wrapKey = try deriveWrapKey(password: password, salt: salt, iterations: iterations)
        return try seal(masterKey: masterKey, wrapKey: wrapKey, salt: salt, iterations: iterations)
    }

    /// 用现成的封装密钥封装主密钥（盐与迭代次数由调用方持有）。
    ///
    /// 存在的理由：自动备份没有明文密码可用——本机 Keychain 里暂存的是
    /// 上次「设置密码」时派生出的封装密钥（同一安全边界内的介质）。
    /// 每轮备份都要重写 key.wrap（主密钥可能轮换），有它就不需要用户重新输密码。
    public static func wrap(
        masterKey: Data,
        wrapKey: Data,
        salt: Data,
        iterations: Int
    ) throws -> KeyWrapEnvelope {
        guard salt.count >= 16 else { throw BackupKeyError.saltTooShort(salt.count) }
        guard iterations > 0 else { throw BackupKeyError.invalidIterations(iterations) }
        return try seal(masterKey: masterKey, wrapKey: wrapKey, salt: salt, iterations: iterations)
    }

    /// AES-GCM 封装主密钥并装配信封。
    private static func seal(
        masterKey: Data,
        wrapKey: Data,
        salt: Data,
        iterations: Int
    ) throws -> KeyWrapEnvelope {
        guard masterKey.count == FileCrypto.keyByteCount else {
            throw BackupKeyError.invalidMasterKeyLength(masterKey.count)
        }
        let sealed = try AES.GCM.seal(
            masterKey,
            using: SymmetricKey(data: wrapKey)
        )
        guard let combined = sealed.combined else {
            // CryptoKit 正常路径必然给出 combined（nonce 与密文同串），到不了这里。
            throw BackupKeyError.pbkdf2Failed
        }
        return KeyWrapEnvelope(iterations: iterations, salt: salt, wrapped: combined)
    }

    // MARK: 解封（恢复方向）

    /// 用备份密码解封主密钥。密码不对或密文被篡改时抛 `wrongPassword`。
    public static func unwrap(_ envelope: KeyWrapEnvelope, password: String) throws -> Data {
        let wrapKey = try deriveWrapKey(
            password: password,
            salt: envelope.salt,
            iterations: envelope.iterations
        )
        return try open(envelope, wrapKey: wrapKey)
    }

    /// 用现成的封装密钥解封（本机自动备份链路使用）。
    public static func unwrap(_ envelope: KeyWrapEnvelope, wrapKey: Data) throws -> Data {
        try open(envelope, wrapKey: wrapKey)
    }

    /// GCM 开封。认证失败统一折叠成 `wrongPassword`，不向外泄露失败细节。
    private static func open(_ envelope: KeyWrapEnvelope, wrapKey: Data) throws -> Data {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: envelope.wrapped)
            let masterKey = try AES.GCM.open(sealedBox, using: SymmetricKey(data: wrapKey))
            guard masterKey.count == FileCrypto.keyByteCount else {
                throw BackupKeyError.invalidMasterKeyLength(masterKey.count)
            }
            return masterKey
        } catch is CryptoKitError {
            throw BackupKeyError.wrongPassword
        } catch let error as BackupKeyError {
            throw error
        } catch {
            // 结构之外的异常按密码错误处理：对外语义保持单一。
            throw BackupKeyError.wrongPassword
        }
    }

    /// SecRandomCopyBytes 生成随机盐（系统密码学随机源）。
    /// 暴露给调用方：App 层「设置备份密码」时生成的盐要与封装密钥一起保管。
    public static func randomSalt() -> Data {
        let length = saltLength
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        if status != errSecSuccess {
            // 系统随机源不可用是异常环境（正常路径不会发生）：退到 CryptoKit 随机数。
            let key = SymmetricKey(size: .bits256)
            return key.withUnsafeBytes { Data($0) }
        }
        return Data(bytes)
    }
}
