import Foundation
import XCTest
import os

import CSCore

/// 测试专用内存 KeyStore——不触碰真实 Keychain，测试可反复运行不污染系统钥匙串。
private final class MemoryKeyStore: KeyStore {
    private let storage = OSAllocatedUnfairLock<Data?>(initialState: nil)

    func loadKey() throws -> Data {
        guard let key = storage.withLock({ $0 }) else {
            throw KeyStoreError.itemNotFound
        }
        return key
    }

    func store(_ key: Data) throws {
        storage.withLock { $0 = key }
    }

    func delete() throws {
        storage.withLock { $0 = nil }
    }

    /// 只给测试看的窥视口：判断密钥是否已写入。
    var hasKey: Bool {
        storage.withLock { $0 != nil }
    }
}

final class CryptoTests: XCTestCase {

    private var sandboxRoot: URL!
    private var fileStore: FileStore!
    private var keyStore: MemoryKeyStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandboxRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("CryptoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
        fileStore = FileStore(root: sandboxRoot)
        keyStore = MemoryKeyStore()
    }

    override func tearDownWithError() throws {
        if let sandboxRoot {
            try? FileManager.default.removeItem(at: sandboxRoot)
        }
        sandboxRoot = nil
        fileStore = nil
        keyStore = nil
        try super.tearDownWithError()
    }

    private func makeCrypto(keyData: Data = FileCrypto.generateKeyData()) throws -> FileCrypto {
        try keyStore.store(keyData)
        return try FileCrypto(keyData: try keyStore.loadKey())
    }

    // MARK: - 加解密

    /// 明文本地加密后再解密，必须逐字节还原。
    func testEncryptThenDecryptRoundTrips() throws {
        let crypto = try makeCrypto()
        let plaintext = Data("现场照片原始字节，含中文与换行\n第二行".utf8)

        let ciphertext = try crypto.encrypt(plaintext)
        let restored = try crypto.decrypt(ciphertext)

        XCTAssertEqual(restored, plaintext, "解密结果应与明文完全一致")
    }

    /// 空内容也要能往返：没有照片数据的边界情况不应崩。
    func testEncryptThenDecryptRoundTripsEmptyPayload() throws {
        let crypto = try makeCrypto()

        let ciphertext = try crypto.encrypt(Data())
        let restored = try crypto.decrypt(ciphertext)

        XCTAssertEqual(restored, Data(), "空明文的解密结果应为空")
    }

    /// 密文必须不等于明文，且不得把明文原样夹带在结果里。
    func testCiphertextDiffersFromPlaintext() throws {
        let crypto = try makeCrypto()
        let plaintext = Data(repeating: 0x41, count: 512)

        let ciphertext = try crypto.encrypt(plaintext)

        XCTAssertNotEqual(ciphertext, plaintext, "密文应与明文不同")
        XCTAssertNil(ciphertext.range(of: plaintext), "密文不应原样包含明文片段")
        XCTAssertGreaterThan(ciphertext.count, plaintext.count, "密文应比明文多出 nonce 与 tag 的长度")
    }

    /// 同一明文连续两次加密必须产出不同密文——nonce 随机，否则泄露「两文件内容相同」。
    func testSamePlaintextEncryptsToDifferentCiphertexts() throws {
        let crypto = try makeCrypto()
        let plaintext = Data("同一张照片".utf8)

        let first = try crypto.encrypt(plaintext)
        let second = try crypto.encrypt(plaintext)

        XCTAssertNotEqual(first, second, "同明文两次加密应因随机 nonce 而不同")
        XCTAssertEqual(try crypto.decrypt(first), plaintext)
        XCTAssertEqual(try crypto.decrypt(second), plaintext)
    }

    /// 翻转密文末字节（GCM tag 区）必须解密失败——这是防篡改链的判据。
    func testTamperedCiphertextThrows() throws {
        let crypto = try makeCrypto()
        var ciphertext = try crypto.encrypt(Data("需要防篡改的内容".utf8))
        XCTAssertFalse(ciphertext.isEmpty, "密文不应为空")

        ciphertext[ciphertext.count - 1] ^= 0xFF

        XCTAssertThrowsError(try crypto.decrypt(ciphertext), "被翻转末字节的密文应解密失败")
    }

    /// 换一把密钥解同一份密文必须失败，而不是解出垃圾数据。
    func testDecryptWithWrongKeyThrows() throws {
        let writer = try makeCrypto()
        let reader = try FileCrypto(keyData: FileCrypto.generateKeyData())
        let ciphertext = try writer.encrypt(Data("只应被原密钥解开".utf8))

        XCTAssertThrowsError(try reader.decrypt(ciphertext), "密钥不符时应抛错")
    }

    /// 密钥长度不是 32 字节必须拒绝构造，不做静默补齐。
    func testInvalidKeyLengthIsRejected() {
        XCTAssertThrowsError(try FileCrypto(keyData: Data(repeating: 1, count: 16))) { error in
            XCTAssertEqual(error as? FileCryptoError, .invalidKeyLength(16))
        }
        XCTAssertThrowsError(try FileCrypto(keyData: Data()), "空密钥应被拒绝")
        XCTAssertNoThrow(try FileCrypto(keyData: Data(repeating: 1, count: 32)), "32 字节密钥应被接受")
    }

    // MARK: - 密钥保管

    /// 内存 KeyStore 曲线：未写入时读要抛 notFound，写入后可读，删除后回到 notFound。
    func testKeyStoreStoreLoadDeleteCycle() throws {
        XCTAssertFalse(keyStore.hasKey, "初始状态不应有密钥")
        XCTAssertThrowsError(try keyStore.loadKey()) { error in
            XCTAssertEqual(error as? KeyStoreError, .itemNotFound)
        }

        let keyData = FileCrypto.generateKeyData()
        try keyStore.store(keyData)
        XCTAssertEqual(try keyStore.loadKey(), keyData, "写回的密钥应与存入的一致")

        try keyStore.delete()
        XCTAssertThrowsError(try keyStore.loadKey(), "删除后读取应失败")
    }

    // MARK: - 文件存取

    /// 写入再读回，且中间目录自动创建。
    func testFileStoreSaveThenLoadRoundTrips() throws {
        let payload = Data("photo-bytes".utf8)
        let relativePath = "original/2026/06/a.heic"

        try fileStore.save(payload, relativePath: relativePath)

        XCTAssertTrue(try fileStore.exists(relativePath: relativePath), "写入后文件应存在")
        XCTAssertEqual(try fileStore.load(relativePath: relativePath), payload, "读回内容应与写入一致")
    }

    /// 覆盖写后内容更新，且目录内不残留 tmp 文件。
    func testOverwriteLeavesNoTemporaryFile() throws {
        let relativePath = "watermarked/b.jpg"
        try fileStore.save(Data("first-version".utf8), relativePath: relativePath)

        let updated = Data("second-version-longer".utf8)
        try fileStore.save(updated, relativePath: relativePath)

        XCTAssertEqual(try fileStore.load(relativePath: relativePath), updated, "覆盖后应为新内容")

        let directory = sandboxRoot.appendingPathComponent("watermarked", isDirectory: true)
        let leftover = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains(".tmp-") }
        XCTAssertTrue(leftover.isEmpty, "不应残留临时文件，实际残留：\(leftover)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["b.jpg"],
                       "覆盖写后目录内应只有目标文件")
    }

    /// 越界路径必须被拒绝，避免相对路径逃出沙盒根目录。
    func testFileStoreRejectsPathsEscapingRoot() {
        XCTAssertThrowsError(try fileStore.save(Data(), relativePath: "../escape.dat"))
        XCTAssertThrowsError(try fileStore.save(Data(), relativePath: "/etc/hosts"))
        XCTAssertThrowsError(try fileStore.save(Data(), relativePath: ""))
        XCTAssertThrowsError(try fileStore.load(relativePath: "../escape.dat"))
    }

    /// 读取不存在的文件应给出明确错误，而不是返回空数据。
    func testLoadMissingFileThrows() {
        XCTAssertThrowsError(try fileStore.load(relativePath: "original/missing.heic")) { error in
            XCTAssertEqual(error as? FileStoreError, .fileNotFound("original/missing.heic"))
        }
    }

    // MARK: - 全链路

    /// 加密 → 落盘 → 读回 → 解密，等价于 Wave 3 的「写入并读回」验收口径。
    func testEncryptedFileSurvivesSaveAndLoad() throws {
        let crypto = try makeCrypto()
        let plaintext = Data(repeating: 0x5A, count: 4096)
        let relativePath = "original/full-chain.heic"

        try fileStore.save(try crypto.encrypt(plaintext), relativePath: relativePath)
        let restored = try crypto.decrypt(try fileStore.load(relativePath: relativePath))

        XCTAssertEqual(restored, plaintext, "落盘往返后应还原出原始字节")
        XCTAssertNotEqual(try fileStore.load(relativePath: relativePath), plaintext, "磁盘上的内容应为密文")
    }
}
