import CryptoKit
import Foundation
import XCTest
@testable import CSCore

/// 模拟 TSA 传输：不触网，记录请求并按注入 handler 返回响应。
actor MockTSATransport: TSATransport {
    private var handler: @Sendable (Data, URL) throws -> TSAResponse
    private var captured: [(data: Data, url: URL)] = []

    init(handler: @escaping @Sendable (Data, URL) throws -> TSAResponse) {
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (Data, URL) throws -> TSAResponse) {
        self.handler = handler
    }

    func send(_ requestData: Data, to url: URL) async throws -> TSAResponse {
        captured.append((requestData, url))
        return try handler(requestData, url)
    }

    func requests() -> [(data: Data, url: URL)] {
        captured
    }
}

/// RFC 3161 时间戳客户端与持久化队列测试（全 mock，不依赖真实网络）。
final class EvidenceTimestampTests: XCTestCase {

    // 固定样本：hash = SHA-256("abc")，nonce = 0x0102030405060708。
    private static let hashHex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private static let nonce: UInt64 = 0x0102030405060708
    private static let requestHex = "30430201013031300d060960864801650304020105000420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad020801020304050607080101ff"
    private static let responseHex = "3081a0301502010030100c0e4f7065726174696f6e204f6b617930818606092a864886f70d010702a07930770201013100306e060b2a864886f70d0109100104a05f045d305b02010106042a0304013031300d060960864801650304020105000420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad02021234180f32303236313231393036303030305a020801020304050607083100"
    private static let rejectedHex = "30143012020102300d0c0b6261642072657175657374"

    private var hashData: Data {
        Data(hexString: Self.hashHex)
    }

    // MARK: - 请求编码

    func testEncodeRequestMatchesFixedExpectedDER() {
        let encoded = RFC3161Codec.encodeRequest(
            hash: hashData,
            nonce: Self.nonce,
            certReq: true
        )
        XCTAssertEqual(
            encoded.hexString,
            Self.requestHex,
            "TimeStampReq 的 DER 字节应与固定期望逐字节一致"
        )
    }

    func testEncodeRequestWithoutOptionalFields() {
        let encoded = RFC3161Codec.encodeRequest(hash: hashData, nonce: nil, certReq: false)
        let expected = "30360201013031300d060960864801650304020105000420" + Self.hashHex
        XCTAssertEqual(encoded.hexString, expected)
    }

    func testEncodeRequestNonceWithHighBitAddsLeadingZero() {
        // 0x80... 最高位为 1，DER 正整数必须补一个前导 0x00。
        let encoded = RFC3161Codec.encodeRequest(hash: hashData, nonce: 0x80, certReq: false)
        XCTAssertTrue(encoded.hexString.hasSuffix("02020080"), "实际：\(encoded.hexString)")
    }

    // MARK: - 响应解析

    func testParseGrantedResponseSample() throws {
        let response = try RFC3161Codec.parseResponse(Data(hexString: Self.responseHex))
        XCTAssertEqual(response.status, 0)
        XCTAssertTrue(response.isGranted)
        XCTAssertEqual(response.statusStrings, ["Operation Okay"])
        XCTAssertNotNil(response.tokenDER)
        XCTAssertEqual(response.genTime, Date(timeIntervalSince1970: 1_797_660_000))
        XCTAssertEqual(response.messageImprintHash, hashData)
        XCTAssertEqual(response.messageImprintAlgorithmOID, RFC3161Codec.sha256OID)
        XCTAssertEqual(response.serialNumber, Data([0x12, 0x34]))
        XCTAssertEqual(response.nonce, Self.nonce)
        XCTAssertEqual(response.policyOID, "1.2.3.4.1")
    }

    func testParseRejectedResponseSample() throws {
        let response = try RFC3161Codec.parseResponse(Data(hexString: Self.rejectedHex))
        XCTAssertEqual(response.status, 2)
        XCTAssertFalse(response.isGranted)
        XCTAssertEqual(response.statusStrings, ["bad request"])
        XCTAssertNil(response.tokenDER)
        XCTAssertNil(response.genTime)
    }

    func testParseMalformedResponseThrows() {
        XCTAssertThrowsError(try RFC3161Codec.parseResponse(Data("not-der".utf8))) { error in
            guard case RFC3161Error.malformedResponse = error else {
                return XCTFail("应报 malformedResponse，实际：\(error)")
            }
        }
        // 截断的样本
        let truncated = Data(hexString: String(Self.responseHex.prefix(40)))
        XCTAssertThrowsError(try RFC3161Codec.parseResponse(truncated))
    }

    // MARK: - 客户端（mock transport）

    func testClientPostsRequestAndVerifiesResponse() async throws {
        let transport = MockTSATransport { _, _ in
            TSAResponse(data: Data(hexString: Self.responseHex), statusCode: 200, contentType: "application/timestamp-reply")
        }
        let client = RFC3161Client(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))

        let response = try await client.requestTimestamp(
            hash: hashData,
            tsaURL: url,
            nonce: Self.nonce,
            certReq: true
        )
        XCTAssertEqual(response.genTime, Date(timeIntervalSince1970: 1_797_660_000))
        XCTAssertEqual(response.messageImprintHash, hashData)
        XCTAssertNotNil(response.tokenDER)

        let requests = await transport.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url, url)
        XCTAssertEqual(requests[0].data.hexString, Self.requestHex, "客户端应发送固定期望的 DER 请求")
    }

    func testClientRejectsImprintMismatch() async throws {
        // 把样本里的 32 字节 imprint 换成全 0，模拟 TSA 回显了别的哈希。
        let tamperedHex = Self.responseHex.replacingOccurrences(
            of: Self.hashHex,
            with: String(repeating: "00", count: 32)
        )
        let transport = MockTSATransport { _, _ in
            TSAResponse(data: Data(hexString: tamperedHex), statusCode: 200)
        }
        let client = RFC3161Client(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))
        do {
            _ = try await client.requestTimestamp(hash: hashData, tsaURL: url, nonce: Self.nonce)
            XCTFail("imprint 不一致应抛错")
        } catch let error as RFC3161Error {
            guard case .imprintMismatch = error else {
                return XCTFail("应报 imprintMismatch，实际：\(error)")
            }
        }
    }

    func testClientRejectsRejectedStatus() async throws {
        let transport = MockTSATransport { _, _ in
            TSAResponse(data: Data(hexString: Self.rejectedHex), statusCode: 200)
        }
        let client = RFC3161Client(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))
        do {
            _ = try await client.requestTimestamp(hash: hashData, tsaURL: url, nonce: Self.nonce)
            XCTFail("拒绝状态应抛错")
        } catch let error as RFC3161Error {
            XCTAssertEqual(error, .rejected(status: 2, detail: "bad request"))
        }
    }

    func testClientRejectsNonceMismatch() async throws {
        let transport = MockTSATransport { _, _ in
            TSAResponse(data: Data(hexString: Self.responseHex), statusCode: 200)
        }
        let client = RFC3161Client(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))
        do {
            _ = try await client.requestTimestamp(hash: hashData, tsaURL: url, nonce: Self.nonce + 1)
            XCTFail("nonce 不一致应抛错")
        } catch let error as RFC3161Error {
            XCTAssertEqual(error, .nonceMismatch(expected: Self.nonce + 1, actual: Self.nonce))
        }
    }

    func testClientRejectsHTTPErrorAndInvalidHashAndURL() async throws {
        let transport = MockTSATransport { _, _ in TSAResponse(data: Data(), statusCode: 503) }
        let client = RFC3161Client(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))

        do {
            _ = try await client.requestTimestamp(hash: hashData, tsaURL: url, nonce: Self.nonce)
            XCTFail("HTTP 503 应抛错")
        } catch let error as RFC3161Error {
            XCTAssertEqual(error, .httpError(statusCode: 503))
        }

        do {
            _ = try await client.requestTimestamp(hash: Data([1, 2, 3]), tsaURL: url, nonce: Self.nonce)
            XCTFail("哈希长度不对应抛错")
        } catch let error as RFC3161Error {
            XCTAssertEqual(error, .invalidHashLength(3))
        }

        let badURL = try XCTUnwrap(URL(string: "ftp://tsa.example.invalid/tsr"))
        do {
            _ = try await client.requestTimestamp(hash: hashData, tsaURL: badURL, nonce: Self.nonce)
            XCTFail("非 http(s) 地址应抛错")
        } catch let error as RFC3161Error {
            XCTAssertEqual(error, .invalidTSAURL("ftp://tsa.example.invalid/tsr"))
        }
    }

    // MARK: - 持久化队列

    private func makeTempStore() throws -> (store: FileStore, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tsa-queue-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (FileStore(rootURL: root), root)
    }

    func testQueuePersistsAcrossReloadAndDeduplicates() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let queueStore = TimestampQueueStore(store: store)
        let hashA = EvidenceChainHasher.sha256Hex("abc")
        let hashB = EvidenceChainHasher.sha256Hex("def")
        let stamp = Date(timeIntervalSince1970: 1_797_660_000)

        let entryA = try queueStore.enqueue(hashHex: hashA.uppercased(), label: "chain-head", now: stamp)
        XCTAssertEqual(entryA.hashHex, hashA, "哈希应规范化为小写")
        let duplicate = try queueStore.enqueue(hashHex: hashA, label: "again", now: stamp.addingTimeInterval(10))
        XCTAssertEqual(duplicate.id, entryA.id, "同哈希待办不应重复入队")
        try queueStore.enqueue(hashHex: hashB, label: nil, now: stamp.addingTimeInterval(20))

        // 新实例从磁盘重读
        let reloaded = try TimestampQueueStore(store: store).load()
        XCTAssertEqual(reloaded.version, TimestampQueue.currentVersion)
        XCTAssertEqual(reloaded.pending.count, 2)
        XCTAssertEqual(reloaded.pending[0].hashHex, hashA)
        XCTAssertEqual(reloaded.pending[0].label, "chain-head")
        XCTAssertEqual(reloaded.pending[0].createdAt, stamp)
        XCTAssertEqual(reloaded.pending[0].attempts, 0)
        XCTAssertTrue(reloaded.receipts.isEmpty)

        let status = try queueStore.status()
        XCTAssertEqual(status.pendingCount, 2)
        XCTAssertEqual(status.receiptCount, 0)
        XCTAssertEqual(status.oldestPendingAt, stamp)

        XCTAssertThrowsError(try queueStore.enqueue(hashHex: "not-a-hash")) { error in
            guard case TimestampQueueError.invalidHash = error else {
                return XCTFail("应报 invalidHash，实际：\(error)")
            }
        }
    }

    func testProcessPendingSucceedsAndStoresReceipt() async throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let queueStore = TimestampQueueStore(store: store)
        let hash = EvidenceChainHasher.sha256Hex("abc")
        let stamp = Date(timeIntervalSince1970: 1_797_660_100)
        try queueStore.enqueue(hashHex: hash, label: "chain-head", now: stamp)

        let transport = MockTSATransport { request, _ in
            guard let parsed = Self.parseRequest(request) else {
                return TSAResponse(data: Data(), statusCode: 400)
            }
            return TSAResponse(
                data: Self.makeResponse(hash: parsed.hash, nonce: parsed.nonce),
                statusCode: 200
            )
        }
        let service = TimestampQueueService(queueStore: queueStore, client: RFC3161Client(transport: transport))
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))
        let result = await service.processPending(tsaURL: url, now: stamp.addingTimeInterval(5))

        XCTAssertEqual(result.submitted.count, 1)
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(result.remainingPending, 0)
        XCTAssertNil(result.lastError)

        let receipt = try XCTUnwrap(result.submitted.first)
        XCTAssertEqual(receipt.hashHex, hash)
        XCTAssertEqual(receipt.label, "chain-head")
        XCTAssertEqual(receipt.genTime, Date(timeIntervalSince1970: 1_797_660_000))
        XCTAssertEqual(receipt.tsaURL, url.absoluteString)
        XCTAssertEqual(receipt.serialHex, "1234")
        XCTAssertFalse(receipt.tokenBase64.isEmpty)
        XCTAssertEqual(receipt.submittedAt, stamp.addingTimeInterval(5))

        let reloaded = try TimestampQueueStore(store: store).load()
        XCTAssertTrue(reloaded.pending.isEmpty)
        XCTAssertEqual(reloaded.receipts, [receipt])
        let status = try queueStore.status()
        XCTAssertEqual(status.pendingCount, 0)
        XCTAssertEqual(status.receiptCount, 1)
        XCTAssertEqual(status.latestReceipt, receipt)

        // 已有回执的哈希再次入队应被拒绝。
        XCTAssertThrowsError(try queueStore.enqueue(hashHex: hash, now: stamp)) { error in
            guard case TimestampQueueError.alreadyCompleted = error else {
                return XCTFail("应报 alreadyCompleted，实际：\(error)")
            }
        }
    }

    func testProcessPendingKeepsFailedEntryForRetry() async throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let queueStore = TimestampQueueStore(store: store)
        let hashA = EvidenceChainHasher.sha256Hex("abc")
        let hashB = EvidenceChainHasher.sha256Hex("def")
        let stamp = Date(timeIntervalSince1970: 1_797_660_200)
        try queueStore.enqueue(hashHex: hashA, label: "ok", now: stamp)
        try queueStore.enqueue(hashHex: hashB, label: "fail", now: stamp)

        // 第一轮：A 成功，B 因「断网」失败 → B 留在队列等待补交。
        let hashAData = Data(hexString: hashA)
        let transport = MockTSATransport { request, _ in
            guard let parsed = Self.parseRequest(request) else {
                return TSAResponse(data: Data(), statusCode: 400)
            }
            if parsed.hash == hashAData {
                return TSAResponse(data: Self.makeResponse(hash: parsed.hash, nonce: parsed.nonce), statusCode: 200)
            }
            throw URLError(.notConnectedToInternet)
        }
        let url = try XCTUnwrap(URL(string: "https://tsa.example.invalid/tsr"))
        let service = TimestampQueueService(queueStore: queueStore, client: RFC3161Client(transport: transport))
        let first = await service.processPending(tsaURL: url, now: stamp.addingTimeInterval(5))

        XCTAssertEqual(first.submitted.map { $0.hashHex }, [hashA])
        XCTAssertEqual(first.failed.map { $0.hashHex }, [hashB])
        XCTAssertEqual(first.remainingPending, 1)
        XCTAssertNotNil(first.lastError)

        let afterFirst = try queueStore.load()
        XCTAssertEqual(afterFirst.pending.count, 1)
        XCTAssertEqual(afterFirst.pending[0].hashHex, hashB)
        XCTAssertEqual(afterFirst.pending[0].attempts, 1)
        XCTAssertNotNil(afterFirst.pending[0].lastAttemptAt)
        XCTAssertNotNil(afterFirst.pending[0].lastError)
        XCTAssertEqual(afterFirst.receipts.count, 1)

        // 第二轮：有网补交成功。
        await transport.setHandler { request, _ in
            guard let parsed = Self.parseRequest(request) else {
                return TSAResponse(data: Data(), statusCode: 400)
            }
            return TSAResponse(data: Self.makeResponse(hash: parsed.hash, nonce: parsed.nonce), statusCode: 200)
        }
        let second = await service.processPending(tsaURL: url, now: stamp.addingTimeInterval(60))
        XCTAssertEqual(second.submitted.map { $0.hashHex }, [hashB])
        XCTAssertEqual(second.remainingPending, 0)
        let finalQueue = try queueStore.load()
        XCTAssertTrue(finalQueue.pending.isEmpty)
        XCTAssertEqual(finalQueue.receipts.count, 2)
    }

    func testQueueHandlesCorruptedFile() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.write(Data("not-json".utf8), to: TimestampQueueStore.relPath)
        XCTAssertThrowsError(try TimestampQueueStore(store: store).load()) { error in
            guard case TimestampQueueError.corrupted = error else {
                return XCTFail("应报 corrupted，实际：\(error)")
            }
        }
    }

    func testTimestampSettingsDefaultsAndCustomURL() throws {
        let suiteName = "tsa-settings-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(EvidenceTimestampSettings.isEnabled(defaults: defaults))
        XCTAssertEqual(
            EvidenceTimestampSettings.configuredURLString(defaults: defaults),
            "https://freetsa.org/tsr"
        )
        XCTAssertEqual(
            EvidenceTimestampSettings.configuredURLString(defaults: defaults),
            EvidenceTimestampSettings.defaultTSAURLString
        )
        defaults.set("https://tsa.example.invalid/tsr", forKey: EvidenceTimestampSettings.urlKey)
        defaults.set(true, forKey: EvidenceTimestampSettings.enabledKey)
        XCTAssertTrue(EvidenceTimestampSettings.isEnabled(defaults: defaults))
        XCTAssertEqual(
            EvidenceTimestampSettings.configuredURL(defaults: defaults)?.absoluteString,
            "https://tsa.example.invalid/tsr"
        )
        XCTAssertTrue(EvidenceTimestampSettings.disclaimer.contains("仅供联调"))
    }

    // MARK: - 测试用 DER 构造 / 解析

    /// 从 TimeStampReq 中取出 messageImprint 哈希与 nonce。
    private static func parseRequest(_ data: Data) -> (hash: Data, nonce: UInt64?)? {
        guard let root = try? DERParser.parse(data), root.tag == 0x30 else { return nil }
        guard root.children.count >= 2,
              root.children[1].tag == 0x30,
              root.children[1].children.count >= 2,
              root.children[1].children[1].tag == 0x04 else { return nil }
        let hash = root.children[1].children[1].content
        var nonce: UInt64?
        for child in root.children.dropFirst(2) where child.tag == 0x02 {
            nonce = DERParser.decodeUInt64(child.content)
        }
        return (hash, nonce)
    }

    /// 按给定哈希构造合法的 TimeStampResp（granted + 最小 CMS SignedData 包裹 TSTInfo）。
    private static func makeResponse(
        hash: Data,
        nonce: UInt64?,
        genTime: String = "20261219060000Z",
        status: Int = 0
    ) -> Data {
        let algorithm = DER.sequence(DER.oid(RFC3161Codec.sha256OIDContentBytes) + DER.null())
        let imprint = DER.sequence(algorithm + DER.octetString(hash))
        var tstContent = DER.integer(1)
        tstContent += DER.oid([0x2a, 0x03, 0x04, 0x01])
        tstContent += imprint
        tstContent += DER.integer(0x1234)
        tstContent += DER.tlv(tag: 0x18, content: Data(genTime.utf8))
        if let nonce {
            tstContent += DER.integer(nonce)
        }
        let tstInfo = DER.sequence(tstContent)
        let encap = DER.sequence(
            DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x10, 0x01, 0x04])
                + DER.tlv(tag: 0xa0, content: DER.octetString(tstInfo))
        )
        let signedData = DER.sequence(
            DER.integer(1)
                + DER.tlv(tag: 0x31, content: Data())
                + encap
                + DER.tlv(tag: 0x31, content: Data())
        )
        let contentInfo = DER.sequence(
            DER.oid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02])
                + DER.tlv(tag: 0xa0, content: signedData)
        )
        let statusInfo = DER.sequence(
            DER.integer(UInt64(status))
                + DER.sequence(DER.tlv(tag: 0x0c, content: Data("Operation Okay".utf8)))
        )
        return DER.sequence(statusInfo + contentInfo)
    }
}

// MARK: - 测试辅助

private extension Data {
    init(hexString: String) {
        var bytes: [UInt8] = []
        let chars = Array(hexString.utf8)
        var index = 0
        while index + 1 < chars.count {
            let high = Data.nibble(chars[index])
            let low = Data.nibble(chars[index + 1])
            bytes.append(high << 4 | low)
            index += 2
        }
        self.init(bytes)
    }

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    private static func nibble(_ byte: UInt8) -> UInt8 {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x61 + 10
        case 0x41...0x46: return byte - 0x41 + 10
        default: return 0
        }
    }
}
