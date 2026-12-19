import Foundation

// MARK: - DER 基础编码 / 解析（最小子集，RFC 3161 客户端自用）

/// DER 节点（单字节 tag 足够覆盖 RFC 3161 / CMS 所需结构）。
struct DERNode: Equatable {
    let tag: UInt8
    let content: Data
    let raw: Data
    let children: [DERNode]
}

enum DERError: Error, Equatable {
    case truncated
    case invalidLength
    case invalidStructure(String)
}

enum DER {
    static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xff), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func tlv(tag: UInt8, content: Data) -> Data {
        Data([tag]) + length(content.count) + content
    }

    static func sequence(_ content: Data) -> Data { tlv(tag: 0x30, content: content) }

    static func integer(_ value: UInt64) -> Data {
        var bytes: [UInt8] = []
        var remaining = value
        repeat {
            bytes.insert(UInt8(remaining & 0xff), at: 0)
            remaining >>= 8
        } while remaining > 0
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0x00, at: 0)
        }
        return tlv(tag: 0x02, content: Data(bytes))
    }

    static func octetString(_ data: Data) -> Data { tlv(tag: 0x04, content: data) }

    static func boolean(_ value: Bool) -> Data {
        tlv(tag: 0x01, content: Data([value ? 0xff : 0x00]))
    }

    /// 传入完整的 OID 内容字节（含首字节合并弧）。
    static func oid(_ contentBytes: [UInt8]) -> Data {
        tlv(tag: 0x06, content: Data(contentBytes))
    }

    static func null() -> Data { Data([0x05, 0x00]) }
}

enum DERParser {

    static func parse(_ data: Data) throws -> DERNode {
        let nodes = try parseAll(data)
        guard nodes.count == 1 else {
            throw DERError.invalidStructure("顶层应恰有一个 TLV，实际 \(nodes.count) 个")
        }
        return nodes[0]
    }

    static func parseAll(_ data: Data) throws -> [DERNode] {
        let bytes = [UInt8](data)
        var nodes: [DERNode] = []
        var offset = 0
        while offset < bytes.count {
            let (node, next) = try parseNode(bytes, at: offset, depth: 0)
            nodes.append(node)
            offset = next
        }
        return nodes
    }

    private static func parseNode(
        _ bytes: [UInt8],
        at start: Int,
        depth: Int
    ) throws -> (DERNode, Int) {
        guard depth < 64 else { throw DERError.invalidStructure("嵌套过深") }
        guard start < bytes.count else { throw DERError.truncated }
        let tag = bytes[start]
        var index = start + 1
        guard index < bytes.count else { throw DERError.truncated }
        let first = bytes[index]
        index += 1

        var length = 0
        if first < 0x80 {
            length = Int(first)
        } else if first == 0x80 {
            throw DERError.invalidLength
        } else {
            let count = Int(first & 0x7f)
            guard count > 0, count <= 4 else { throw DERError.invalidLength }
            guard index + count <= bytes.count else { throw DERError.truncated }
            for _ in 0..<count {
                length = (length << 8) | Int(bytes[index])
                index += 1
            }
        }
        guard index + length <= bytes.count else { throw DERError.truncated }
        let contentBytes = Array(bytes[index..<(index + length)])
        let rawBytes = Array(bytes[start..<(index + length)])
        let content = Data(contentBytes)
        var children: [DERNode] = []
        if tag & 0x20 != 0 {
            children = try parseAll(content)
        }
        let node = DERNode(tag: tag, content: content, raw: Data(rawBytes), children: children)
        return (node, index + length)
    }

    /// 解码 OID 内容字节为点分字符串。
    static func decodeOID(_ content: Data) -> String? {
        let bytes = [UInt8](content)
        guard !bytes.isEmpty else { return nil }
        var values: [UInt64] = []
        var value: UInt64 = 0
        var inProgress = false
        for byte in bytes {
            if !inProgress {
                value = UInt64(byte & 0x7f)
                inProgress = true
            } else {
                value = (value << 7) | UInt64(byte & 0x7f)
            }
            if byte & 0x80 == 0 {
                values.append(value)
                value = 0
                inProgress = false
            }
        }
        guard !inProgress, let first = values.first else { return nil }
        let head: [UInt64]
        if first < 40 {
            head = [0, first]
        } else if first < 80 {
            head = [1, first - 40]
        } else {
            head = [2, first - 80]
        }
        return (head + values.dropFirst()).map(String.init).joined(separator: ".")
    }

    /// 解码非负 INTEGER 内容为 UInt64（超过 8 字节有效位返回 nil）。
    static func decodeUInt64(_ content: Data) -> UInt64? {
        let bytes = [UInt8](content)
        guard !bytes.isEmpty else { return nil }
        var index = 0
        while index < bytes.count - 1 && bytes[index] == 0 {
            index += 1
        }
        let significant = Array(bytes[index...])
        guard significant.count <= 8 else { return nil }
        if let first = significant.first, first & 0x80 != 0 { return nil }
        var value: UInt64 = 0
        for byte in significant {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    /// 解析 GeneralizedTime（`YYYYMMDDHHMMSS[.fff]Z` 或带 ±hhmm 偏移）。
    static func parseGeneralizedTime(_ raw: String) -> Date? {
        var text = raw
        guard var timeZone = TimeZone(secondsFromGMT: 0) else { return nil }
        if text.hasSuffix("Z") {
            text.removeLast()
        } else {
            let chars = Array(text)
            if let signIndex = chars.lastIndex(where: { $0 == "+" || $0 == "-" }), signIndex >= 14 {
                let sign = chars[signIndex] == "+" ? 1 : -1
                let offsetDigits = String(chars[(signIndex + 1)...])
                guard offsetDigits.count == 4,
                      let hours = Int(offsetDigits.prefix(2)),
                      let minutes = Int(offsetDigits.suffix(2)),
                      hours <= 23, minutes <= 59 else { return nil }
                let offsetSeconds = sign * (hours * 3600 + minutes * 60)
                // 合法时区偏移范围为 ±18 小时；来自网络 TSA 响应的畸形/恶意偏移一律
                // 解析失败返回 nil，不走强制解包（此前 `!` 会让异常响应直接崩溃 App）。
                guard abs(offsetSeconds) <= 18 * 3600,
                      let parsedZone = TimeZone(secondsFromGMT: offsetSeconds) else { return nil }
                timeZone = parsedZone
                text = String(chars[..<signIndex])
            }
        }

        var main = text
        var fractional: TimeInterval = 0
        if let dotIndex = text.firstIndex(of: ".") {
            main = String(text[..<dotIndex])
            let fraction = String(text[text.index(after: dotIndex)...])
            guard !fraction.isEmpty, fraction.allSatisfy(\.isNumber) else { return nil }
            fractional = Double("0." + fraction) ?? 0
        }
        guard main.count == 14, main.allSatisfy(\.isNumber) else { return nil }
        let numbers = Array(main)
        func number(_ range: Range<Int>) -> Int? {
            Int(String(numbers[range]))
        }
        guard let year = number(0..<4),
              let month = number(4..<6),
              let day = number(6..<8),
              let hour = number(8..<10),
              let minute = number(10..<12),
              let second = number(12..<14) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let base = calendar.date(from: components) else { return nil }
        return base.addingTimeInterval(fractional)
    }
}

// MARK: - RFC 3161 请求 / 响应

public enum RFC3161Error: Error, Equatable, LocalizedError {
    case invalidHashLength(Int)
    case invalidTSAURL(String)
    case malformedResponse(String)
    case rejected(status: Int, detail: String)
    case missingToken
    case missingGenTime
    case unsupportedImprintAlgorithm(String)
    case imprintMismatch(expected: String, actual: String)
    case nonceMismatch(expected: UInt64, actual: UInt64)
    case httpError(statusCode: Int)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHashLength(let count):
            return "待签名哈希长度应为 32 字节（SHA-256），实际 \(count) 字节"
        case .invalidTSAURL(let value):
            return "TSA 地址无效：\(value)"
        case .malformedResponse(let detail):
            return "时间戳响应无法解析：\(detail)"
        case .rejected(let status, let detail):
            return detail.isEmpty
                ? "TSA 拒绝签发（状态码 \(status)）"
                : "TSA 拒绝签发（状态码 \(status)）：\(detail)"
        case .missingToken:
            return "时间戳响应缺少时间戳令牌"
        case .missingGenTime:
            return "时间戳令牌缺少 genTime"
        case .unsupportedImprintAlgorithm(let oid):
            return "时间戳令牌摘要算法不是 SHA-256：\(oid)"
        case .imprintMismatch(let expected, let actual):
            return "时间戳令牌 messageImprint 与请求不一致（期望 \(expected)，实际 \(actual)）"
        case .nonceMismatch(let expected, let actual):
            return "时间戳令牌 nonce 与请求不一致（期望 \(expected)，实际 \(actual)）"
        case .httpError(let statusCode):
            return "TSA 服务返回 HTTP \(statusCode)"
        case .transport(let detail):
            return "TSA 网络请求失败：\(detail)"
        }
    }
}

/// 解析后的 TimeStampResp。
public struct TimeStampResponse: Equatable, Sendable {
    /// PKIStatus：0 granted / 1 grantedWithMods / 2 rejection / 3 waiting / 4/5 …
    public var status: Int
    /// statusString 文本（可选）。
    public var statusStrings: [String]
    /// 原始 TimeStampToken（CMS ContentInfo DER 字节）。
    public var tokenDER: Data?
    /// TSTInfo.genTime。
    public var genTime: Date?
    /// TSTInfo.messageImprint.hashedMessage。
    public var messageImprintHash: Data?
    /// TSTInfo.messageImprint.hashAlgorithm.algorithm OID。
    public var messageImprintAlgorithmOID: String?
    /// TSTInfo.serialNumber 原始内容字节。
    public var serialNumber: Data?
    /// TSTInfo.nonce（若 TSA 回显且能放进 UInt64）。
    public var nonce: UInt64?
    /// TSTInfo.policy OID。
    public var policyOID: String?

    public init(
        status: Int,
        statusStrings: [String] = [],
        tokenDER: Data? = nil,
        genTime: Date? = nil,
        messageImprintHash: Data? = nil,
        messageImprintAlgorithmOID: String? = nil,
        serialNumber: Data? = nil,
        nonce: UInt64? = nil,
        policyOID: String? = nil
    ) {
        self.status = status
        self.statusStrings = statusStrings
        self.tokenDER = tokenDER
        self.genTime = genTime
        self.messageImprintHash = messageImprintHash
        self.messageImprintAlgorithmOID = messageImprintAlgorithmOID
        self.serialNumber = serialNumber
        self.nonce = nonce
        self.policyOID = policyOID
    }

    public var isGranted: Bool { status == 0 || status == 1 }
}

/// RFC 3161 DER 编解码（纯函数，可脱离网络单测）。
public enum RFC3161Codec {

    /// SHA-256 OID 内容字节：2.16.840.1.101.3.4.2.1。
    public static let sha256OIDContentBytes: [UInt8] = [
        0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01,
    ]
    public static let sha256OID = "2.16.840.1.101.3.4.2.1"
    public static let signedDataOID = "1.2.840.113549.1.7.2"
    public static let tstInfoOID = "1.2.840.113549.1.9.16.1.4"

    /// 编码 TimeStampReq：
    ///
    ///     TimeStampReq ::= SEQUENCE {
    ///       version INTEGER (1),
    ///       messageImprint SEQUENCE {
    ///         hashAlgorithm AlgorithmIdentifier (SHA-256, NULL),
    ///         hashedMessage OCTET STRING (32 字节)
    ///       },
    ///       nonce INTEGER OPTIONAL,
    ///       certReq BOOLEAN DEFAULT FALSE
    ///     }
    ///
    /// 字节拼接规范：所有字段均为标准 DER（长度短格式/长格式，整数最小字节且正数不省略前导 0）。
    public static func encodeRequest(
        hash: Data,
        nonce: UInt64? = nil,
        certReq: Bool = true
    ) -> Data {
        let algorithm = DER.sequence(DER.oid(sha256OIDContentBytes) + DER.null())
        let imprint = DER.sequence(algorithm + DER.octetString(hash))
        var content = DER.integer(1)
        content += imprint
        if let nonce {
            content += DER.integer(nonce)
        }
        if certReq {
            content += DER.boolean(true)
        }
        return DER.sequence(content)
    }

    /// 解析 TimeStampResp：状态、令牌、genTime、messageImprint 等。
    public static func parseResponse(_ data: Data) throws -> TimeStampResponse {
        let root: DERNode
        do {
            root = try DERParser.parse(data)
        } catch {
            throw RFC3161Error.malformedResponse("DER 解析失败：\(error)")
        }
        guard root.tag == 0x30 else {
            throw RFC3161Error.malformedResponse("TimeStampResp 顶层不是 SEQUENCE")
        }
        guard let statusInfo = root.children.first, statusInfo.tag == 0x30 else {
            throw RFC3161Error.malformedResponse("缺少 PKIStatusInfo")
        }
        guard let statusNode = statusInfo.children.first,
              statusNode.tag == 0x02,
              let statusValue = DERParser.decodeUInt64(statusNode.content) else {
            throw RFC3161Error.malformedResponse("PKIStatus 无法解析")
        }
        var statusStrings: [String] = []
        if statusInfo.children.count > 1, statusInfo.children[1].tag == 0x30 {
            for child in statusInfo.children[1].children {
                if child.tag == 0x0c || child.tag == 0x16 || child.tag == 0x13 {
                    if let text = String(data: child.content, encoding: .utf8) {
                        statusStrings.append(text)
                    }
                }
            }
        }

        var response = TimeStampResponse(status: Int(statusValue), statusStrings: statusStrings)

        guard root.children.count >= 2 else {
            if response.isGranted {
                throw RFC3161Error.missingToken
            }
            return response
        }
        let tokenNode = root.children[1]
        guard tokenNode.tag == 0x30 else {
            throw RFC3161Error.malformedResponse("TimeStampToken 不是 SEQUENCE")
        }
        response.tokenDER = tokenNode.raw

        guard let tstInfo = extractTSTInfo(from: tokenNode) else {
            if response.isGranted {
                throw RFC3161Error.malformedResponse("令牌中未找到 TSTInfo")
            }
            return response
        }
        try parseTSTInfo(tstInfo, into: &response)
        return response
    }

    // MARK: TSTInfo 提取与解析

    /// ContentInfo(SignedData) → encapContentInfo.eContent → TSTInfo。
    private static func extractTSTInfo(from contentInfo: DERNode) -> DERNode? {
        let infoChildren = contentInfo.children
        guard infoChildren.count >= 2,
              infoChildren[0].tag == 0x06,
              let contentType = DERParser.decodeOID(infoChildren[0].content),
              contentType == signedDataOID,
              infoChildren[1].tag == 0xa0,
              let signedData = infoChildren[1].children.first,
              signedData.tag == 0x30,
              signedData.children.count >= 3 else {
            return nil
        }
        let encap = signedData.children[2]
        guard encap.tag == 0x30, encap.children.count >= 2,
              encap.children[0].tag == 0x06,
              let eContentType = DERParser.decodeOID(encap.children[0].content),
              eContentType == tstInfoOID,
              encap.children[1].tag == 0xa0,
              let octet = encap.children[1].children.first,
              octet.tag == 0x04 else {
            return nil
        }
        let bytes = [UInt8](octet.content)
        // eContent 是 EXPLICIT [0] 包裹的 OCTET STRING，其内容是 TSTInfo DER。
        guard let parsed = try? DERParser.parse(Data(bytes)), parsed.tag == 0x30 else {
            return nil
        }
        return parsed
    }

    private static func parseTSTInfo(
        _ node: DERNode,
        into response: inout TimeStampResponse
    ) throws {
        let children = node.children
        guard children.count >= 5 else {
            throw RFC3161Error.malformedResponse("TSTInfo 字段不足")
        }
        // 1: policy OID
        if children[1].tag == 0x06 {
            response.policyOID = DERParser.decodeOID(children[1].content)
        }
        // 2: messageImprint
        let imprint = children[2]
        guard imprint.tag == 0x30, imprint.children.count >= 2 else {
            throw RFC3161Error.malformedResponse("TSTInfo.messageImprint 结构无效")
        }
        let algNode = imprint.children[0]
        if algNode.tag == 0x30, let algOIDNode = algNode.children.first, algOIDNode.tag == 0x06 {
            response.messageImprintAlgorithmOID = DERParser.decodeOID(algOIDNode.content)
        }
        guard imprint.children[1].tag == 0x04 else {
            throw RFC3161Error.malformedResponse("TSTInfo.messageImprint.hashedMessage 不是 OCTET STRING")
        }
        response.messageImprintHash = imprint.children[1].content
        // 3: serialNumber
        if children[3].tag == 0x02 {
            response.serialNumber = children[3].content
        }
        // 4: genTime GeneralizedTime
        guard children[4].tag == 0x18,
              let genTimeText = String(data: children[4].content, encoding: .ascii),
              let genTime = DERParser.parseGeneralizedTime(genTimeText) else {
            throw RFC3161Error.malformedResponse("TSTInfo.genTime 无法解析")
        }
        response.genTime = genTime
        // 可选字段：accuracy / ordering / nonce / tsa / extensions
        for child in children.dropFirst(5) {
            if child.tag == 0x02, response.nonce == nil {
                response.nonce = DERParser.decodeUInt64(child.content)
            }
        }
    }
}

// MARK: - 传输抽象与默认实现

/// TSA 响应（HTTP 状态码 + 原始字节）。
public struct TSAResponse: Equatable, Sendable {
    public var data: Data
    public var statusCode: Int
    public var contentType: String?

    public init(data: Data, statusCode: Int, contentType: String? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.contentType = contentType
    }
}

/// 时间戳请求传输层抽象：测试注入 mock，App 默认走 URLSession。
public protocol TSATransport: Sendable {
    func send(_ requestData: Data, to url: URL) async throws -> TSAResponse
}

/// 默认传输：HTTP POST `application/timestamp-query`，期望 `application/timestamp-reply`。
public struct URLSessionTSATransport: TSATransport {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 20) {
        self.timeout = timeout
    }

    public func send(_ requestData: Data, to url: URL) async throws -> TSAResponse {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        request.httpBody = requestData
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return TSAResponse(
            data: data,
            statusCode: http?.statusCode ?? 0,
            contentType: http?.value(forHTTPHeaderField: "Content-Type")
        )
    }
}

// MARK: - 客户端

/// RFC 3161 可信时间戳客户端。
///
/// 仅做请求编码、HTTP 提交、响应解析与 messageImprint 核对；不校验证书链与 CMS 签名
/// （联调用公开测试服务，正式司法认可服务需商务接入后按 TSA 要求补签名链校验）。
public struct RFC3161Client: Sendable {

    public let transport: any TSATransport

    public init(transport: any TSATransport = URLSessionTSATransport()) {
        self.transport = transport
    }

    /// 随机 nonce（正 63 位整数）。
    public static func randomNonce() -> UInt64 {
        UInt64.random(in: 1...(UInt64.max >> 1))
    }

    /// 提交 SHA-256 哈希（32 字节）获取时间戳。
    public func requestTimestamp(
        hash: Data,
        tsaURL: URL,
        nonce: UInt64? = RFC3161Client.randomNonce(),
        certReq: Bool = true
    ) async throws -> TimeStampResponse {
        guard hash.count == 32 else {
            throw RFC3161Error.invalidHashLength(hash.count)
        }
        guard let scheme = tsaURL.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw RFC3161Error.invalidTSAURL(tsaURL.absoluteString)
        }
        let requestData = RFC3161Codec.encodeRequest(hash: hash, nonce: nonce, certReq: certReq)

        let transportResponse: TSAResponse
        do {
            transportResponse = try await transport.send(requestData, to: tsaURL)
        } catch let error as RFC3161Error {
            throw error
        } catch {
            throw RFC3161Error.transport(error.localizedDescription)
        }
        guard (200..<300).contains(transportResponse.statusCode) else {
            throw RFC3161Error.httpError(statusCode: transportResponse.statusCode)
        }

        let response = try RFC3161Codec.parseResponse(transportResponse.data)
        guard response.isGranted else {
            throw RFC3161Error.rejected(
                status: response.status,
                detail: response.statusStrings.joined(separator: "; ")
            )
        }
        guard response.tokenDER != nil else { throw RFC3161Error.missingToken }
        guard response.genTime != nil else { throw RFC3161Error.missingGenTime }
        if let algorithm = response.messageImprintAlgorithmOID, algorithm != RFC3161Codec.sha256OID {
            throw RFC3161Error.unsupportedImprintAlgorithm(algorithm)
        }
        guard let imprint = response.messageImprintHash else {
            throw RFC3161Error.malformedResponse("令牌缺少 messageImprint")
        }
        guard imprint == hash else {
            throw RFC3161Error.imprintMismatch(
                expected: EvidenceHex.encode(hash),
                actual: EvidenceHex.encode(imprint)
            )
        }
        if let nonce, let responseNonce = response.nonce, responseNonce != nonce {
            throw RFC3161Error.nonceMismatch(expected: nonce, actual: responseNonce)
        }
        return response
    }
}
