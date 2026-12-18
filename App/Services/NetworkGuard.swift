import Foundation

/// 网络安全闸门：主机白名单 + 本地/保留地址拦截 + 统一会话。
///
/// 取证相机的立场：**网络只是增强，不是依赖**。天气、空气、瓦片、时间校准这些
/// 联网能力全部走这里放行的会话，任何 URL——包括响应数据里构造出来的——都要过
/// 闸门：scheme 必须是 https，host 必须在白名单内，localhost、环回、私网、
/// 链路本地、保留地址（IPv4 与 IPv6 字面量都查）一律拒绝。这样即使数据里混入
/// 攻击者构造的地址（SSRF 场景），请求也出不了白名单。
enum NetworkGuard {

    /// 允许联网的主机白名单。全部是无密钥的公共接口；新增主机必须逐个评审，
    /// 宁可少一个增强功能，也不给应用开一个任意外联的口子。
    static let allowedHosts: Set<String> = [
        "api.open-meteo.com",              // 天气
        "air-quality-api.open-meteo.com",  // 空气质量
        "tile.openstreetmap.org",          // 瓦片地图
        "www.apple.com",                   // 可信时间校准源
        "www.baidu.com",                   // 可信时间校准源
        "www.bing.com",                    // 可信时间校准源
    ]

    /// 通过校验则原样返回 URL，否则 nil。校验：scheme 为 https、
    /// host 在白名单、host 不是 IP 字面量中的本地/私有/保留地址、不是 localhost。
    ///
    /// 明文 http 一律拒绝：取证影像的完整性诉求下，「加密降级」本身就是攻击面，
    /// 这里不靠调用方自律，闸门直接关死。
    static func validated(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return nil
        }
        guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else {
            return nil
        }
        guard !Self.isBlockedHostname(host) else { return nil }
        guard !Self.isBlockedIPLiteral(host) else { return nil }
        guard allowedHosts.contains(host) else { return nil }
        return url
    }

    /// 供 URLSession 重定向代理使用：目标 host 不合法时返回 nil（阻止跟随）。
    ///
    /// 重定向是最容易被忽略的逃逸口：白名单域返回 302 跳到跟踪域，不复审的话
    /// 整个白名单形同虚设。阻止跟随时会话把 3xx 响应当终态，调用方按状态码
    /// 走静默降级（如时间校准直接丢掉该样本）。
    static func allowRedirect(to url: URL?) -> URLRequest? {
        guard let url, let validated = Self.validated(url) else { return nil }
        return URLRequest(url: validated)
    }

    /// 统一的会话：短超时、不等待网络、重定向校验。
    ///
    /// `waitsForConnectivity = false` 是刻意为之：取证相机绝不排队等网，离线
    /// 立刻失败、立刻降级，拍摄主链路永远不等网络。
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    // MARK: - 闸门实现

    /// 主机名形态的本地地址：localhost 与 .local（mDNS 链路本地命名）系后缀。
    private static func isBlockedHostname(_ host: String) -> Bool {
        host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".localdomain")
    }

    /// host 是 IP 字面量且落在本地/私有/保留段时返回 true；
    /// 公网 IP 或不是 IP 字面量（交给白名单把关）返回 false。
    private static func isBlockedIPLiteral(_ host: String) -> Bool {
        // IPv6 字面量的 host 形态可能保留方括号（[::1]），inet_pton 不认括号，先剥掉。
        let literal = host.hasPrefix("[") && host.hasSuffix("]")
            ? String(host.dropFirst().dropLast())
            : host
        if let bytes = Self.ipv4Bytes(of: literal) { return ipv4Blocked(bytes) }
        if let bytes = Self.ipv6Bytes(of: literal) { return ipv6Blocked(bytes) }
        return false
    }

    /// IPv4 私网/保留段判定。逐段列出而不是只查 10/8、172.16/12、192.168/16：
    /// 环回、链路本地、组播、文档与基准测试网段同样不该被本 App 访问。
    private static func ipv4Blocked(_ b: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        switch b.0 {
        case 0: return true                                        // 0.0.0.0/8 本网络
        case 10: return true                                       // 10.0.0.0/8 私网
        case 127: return true                                      // 127.0.0.0/8 环回
        case 100 where (64...127).contains(Int(b.1)): return true  // 100.64.0.0/10 运营商级 NAT
        case 169 where b.1 == 254: return true                     // 169.254.0.0/16 链路本地
        case 172 where (16...31).contains(Int(b.1)): return true   // 172.16.0.0/12 私网
        case 192 where b.1 == 0 && b.2 == 0: return true           // 192.0.0.0/24 IETF 保留
        case 192 where b.1 == 0 && b.2 == 2: return true           // 192.0.2.0/24 文档
        case 192 where b.1 == 168: return true                     // 192.168.0.0/16 私网
        case 198 where b.1 == 18 || b.1 == 19: return true         // 198.18.0.0/15 基准测试
        case 198 where b.1 == 51 && b.2 == 100: return true        // 198.51.100.0/24 文档
        case 203 where b.1 == 0 && b.2 == 113: return true         // 203.0.113.0/24 文档
        case 224...239: return true                                // 组播
        case 240...255: return true                                // 保留（含 255.255.255.255 广播）
        default: return false
        }
    }

    /// IPv6 本地/保留段判定。内嵌 IPv4 的形态（映射、兼容、NAT64、6to4）
    /// 递归按 IPv4 规则判，防止「用 IPv6 语义包一层私网地址」绕过闸门。
    private static func ipv6Blocked(_ b: [UInt8]) -> Bool {
        if b.allSatisfy({ $0 == 0 }) { return true }                     // ::/128 未指定
        if b[0...14].allSatisfy({ $0 == 0 }), b[15] == 1 { return true } // ::1/128 环回
        if b[0...9].allSatisfy({ $0 == 0 }) {
            if b[10] == 0xff, b[11] == 0xff {                            // ::ffff:0:0/96 IPv4 映射
                return ipv4Blocked((b[12], b[13], b[14], b[15]))
            }
            if b[10] == 0, b[11] == 0, b[12...15].contains(where: { $0 != 0 }) { // ::a.b.c.d 兼容（已废弃仍拦截）
                return ipv4Blocked((b[12], b[13], b[14], b[15]))
            }
        }
        if b[0] == 0x00, b[1] == 0x64, b[2] == 0xff, b[3] == 0x9b,       // 64:ff9b::/96 NAT64 内嵌 IPv4
           b[4...11].allSatisfy({ $0 == 0 }) {
            return ipv4Blocked((b[12], b[13], b[14], b[15]))
        }
        if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return true }             // fe80::/10 链路本地
        if b[0] & 0xfe == 0xfc { return true }                           // fc00::/7 唯一本地
        if b[0] == 0xff { return true }                                  // ff00::/8 组播
        if b[0] == 0x20, b[1] == 0x01 {
            if b[2] == 0x0d, b[3] == 0xb8 { return true }                // 2001:db8::/32 文档
            if b[2] == 0x00, b[3] == 0x00 { return true }                // 2001:0::/32 Teredo 通道
        }
        if b[0] == 0x20, b[1] == 0x02 {                                  // 2002::/16 6to4 内嵌 IPv4
            return ipv4Blocked((b[2], b[3], b[4], b[5]))
        }
        return false
    }

    private static func ipv4Bytes(of literal: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        var addr = in_addr()
        guard literal.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { ($0[0], $0[1], $0[2], $0[3]) }
    }

    private static func ipv6Bytes(of literal: String) -> [UInt8]? {
        var addr = in6_addr()
        guard literal.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    /// 重定向复审：每次跳转的目标都重新过闸门，白名单外的域一律不跟。
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(NetworkGuard.allowRedirect(to: request.url))
        }
    }
}
