import CryptoKit
import Foundation

/// 文件加解密错误。密钥长度不符、平台未产出 combined 形态时抛出。
public enum FileCryptoError: Error, Equatable {
    /// 密钥长度不是 256 位（32 字节）。参数为实际字节数。
    case invalidKeyLength(Int)
    /// 系统未能给出 combined 形态的 sealed box（正常路径不会发生）。
    case sealFailed
}

/// AES-GCM 文件加解密器。
///
/// 与密钥来源解耦：构造时注入 256 位对称密钥，`KeyStore` 只负责保管原始字节，
/// 因此可在测试中用内存 KeyStore 复现全部路径，无需触碰真实 Keychain。
///
/// 密文形态固定为 CryptoKit 的 combined：`nonce(12) | 密文 | tag(16)`，
/// 一次落盘即自带解密所需的全部参数，不存在「nonce 与密文分家」的丢失风险。
public struct FileCrypto: Sendable {
    /// 密钥字节数。AES-GCM 取 256 位强度。
    public static let keyByteCount = 32

    private let key: SymmetricKey

    /// 用原始密钥字节构造。长度不是 32 字节即抛错，不做静默截断或补零。
    public init(keyData: Data) throws {
        guard keyData.count == FileCrypto.keyByteCount else {
            throw FileCryptoError.invalidKeyLength(keyData.count)
        }
        self.key = SymmetricKey(data: keyData)
    }

    /// 用现成的 `SymmetricKey` 构造。非 256 位即抛错。
    public init(key: SymmetricKey) throws {
        guard key.bitCount == FileCrypto.keyByteCount * 8 else {
            throw FileCryptoError.invalidKeyLength(key.bitCount / 8)
        }
        self.key = key
    }

    /// 生成一枚新的 256 位随机密钥字节，供首次初始化写入 Keychain 使用。
    public static func generateKeyData() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// 加密明文，返回可直接落盘的 combined 密文。
    public func encrypt(_ plaintext: Data) throws -> Data {
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw FileCryptoError.sealFailed
        }
        return combined
    }

    /// 解密 `encrypt(_:)` 产出的 combined 密文。
    /// 密文被截断、被翻转任一字节，或密钥不符时抛错——这是防篡改的依据。
    public func decrypt(_ ciphertext: Data) throws -> Data {
        let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(sealedBox, using: key)
    }
}
