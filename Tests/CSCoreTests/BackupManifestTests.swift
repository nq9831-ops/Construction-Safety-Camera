import XCTest
@testable import CSCore

/// 清单（manifest.json）的编解码往返与版本校验。
final class BackupManifestTests: XCTestCase {

    private func makeManifest() -> BackupManifest {
        BackupManifest(
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            deviceName: "iPhone 王工",
            appVersion: "0.1.0 (1)",
            recordCount: 12,
            files: [
                BackupFileEntry(path: "Photos/original/a.enc", byteCount: 1024, sha256: String(repeating: "a", count: 64)),
                BackupFileEntry(path: "Videos/b.enc", byteCount: 2_048, sha256: String(repeating: "b", count: 64)),
            ]
        )
    }

    /// 编码 → 解码应完整还原全部字段（格式版本、设备、条目）。
    func testManifestRoundTrip() throws {
        let manifest = makeManifest()
        let data = try manifest.encoded()
        let decoded = try BackupManifest.decode(from: data)

        XCTAssertEqual(decoded, manifest)
        XCTAssertEqual(decoded.formatVersion, BackupManifest.currentFormatVersion)
        XCTAssertEqual(decoded.files.count, 2)
    }

    /// 不认识的格式版本必须明确报错，绝不带病解析。
    func testManifestRejectsUnknownVersion() throws {
        let data = try makeManifest().encoded()
        // 把版本号改成 999（模拟未来版本的包），其余结构不动。
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["formatVersion"] = 999
        let futureData = try JSONSerialization.data(withJSONObject: object)

        XCTAssertThrowsError(try BackupManifest.decode(from: futureData)) { error in
            XCTAssertEqual(error as? BackupFormatError, .unsupportedFormatVersion(999))
        }
    }

    /// 结构损坏（不是 JSON）按 malformed 报错。
    func testManifestRejectsGarbage() {
        let garbage = Data("这不是 JSON".utf8)
        XCTAssertThrowsError(try BackupManifest.decode(from: garbage)) { error in
            guard case BackupFormatError.malformed = error else {
                return XCTFail("应报 malformed，实际：\(error)")
            }
        }
    }

    /// 媒体文件总字节数按条目求和，供恢复前预估体积。
    func testTotalByteCountSumsEntries() {
        XCTAssertEqual(makeManifest().totalByteCount, 1024 + 2048)
    }
}

/// key.wrap 信封的编解码与结构校验。
final class KeyWrapEnvelopeTests: XCTestCase {

    /// 信封往返应保留 KDF 参数与密文。
    func testEnvelopeRoundTrip() throws {
        let envelope = KeyWrapEnvelope(
            iterations: BackupKeyWrapper.defaultIterations,
            salt: Data(repeating: 7, count: 32),
            wrapped: Data(repeating: 9, count: 60)
        )
        let decoded = try KeyWrapEnvelope.decode(from: try envelope.encoded())
        XCTAssertEqual(decoded, envelope)
    }

    /// KDF 标识不是本实现写出的那种 → 明确报错。
    func testEnvelopeRejectsUnknownKDF() throws {
        var envelope = KeyWrapEnvelope(
            iterations: BackupKeyWrapper.defaultIterations,
            salt: Data(repeating: 7, count: 32),
            wrapped: Data(repeating: 9, count: 60)
        )
        envelope.kdf = "argon2"
        let data = try envelope.encoded()

        XCTAssertThrowsError(try KeyWrapEnvelope.decode(from: data)) { error in
            XCTAssertEqual(error as? BackupKeyError, .unsupportedKDF("argon2"))
        }
    }

    /// 结构版本不认识 → 明确报错。
    func testEnvelopeRejectsUnknownVersion() throws {
        var envelope = KeyWrapEnvelope(
            iterations: BackupKeyWrapper.defaultIterations,
            salt: Data(repeating: 7, count: 32),
            wrapped: Data(repeating: 9, count: 60)
        )
        envelope.version = 42
        let data = try envelope.encoded()

        XCTAssertThrowsError(try KeyWrapEnvelope.decode(from: data)) { error in
            XCTAssertEqual(error as? BackupFormatError, .unsupportedKeyWrapVersion(42))
        }
    }
}
