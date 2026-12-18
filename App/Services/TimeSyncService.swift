import CSCore
import Foundation

/// 可信时间校准：HTTP `Date` 响应头 + 多源中位数。
///
/// 原理与 NTP 同源而实现极简：offset_i = 服务器时间 −（请求发起与收到响应时刻的
/// 中点），中点法把单程网络延迟的影响对折；三个相互独立的源并发采样后取中位数，
/// 单一源的时钟偏差或被劫持的响应拉不动结果。至少 2 个有效样本才敢写入——
/// 校准失败是常态而非异常，绝不能让一个坏样本污染旧偏移。
///
/// 无状态类型：结果写在 `TimeSync.offset`（UserDefaults），本类可以并发调用。
final class TimeSyncService: Sendable {

    static let shared = TimeSyncService()
    private init() {}

    private static let endpoints = [
        "https://www.apple.com/library/test/success.html",
        "https://www.baidu.com",
        "https://www.bing.com",
    ]
    private static let requestTimeout: TimeInterval = 6

    /// 并发向三个可信源发 HEAD 请求读 `Date` 头（RFC 1123），有效样本 ≥ 2 时
    /// 把中位数写入 `TimeSync.offset` 并返回 true；否则保留旧偏移返回 false（失败静默）。
    @discardableResult
    func calibrate() async -> Bool {
        let offsets = await withTaskGroup(of: TimeInterval?.self) { group in
            for endpoint in Self.endpoints {
                group.addTask {
                    await Self.sampleOffset(urlString: endpoint)
                }
            }
            var samples: [TimeInterval] = []
            for await offset in group {
                if let offset {
                    samples.append(offset)
                }
            }
            return samples
        }
        guard offsets.count >= 2 else { return false }
        TimeSync.offset = Self.median(of: offsets)
        return true
    }

    /// 单源采样。任何一环不成立（被闸门拦截、非 2xx、缺 Date 头、解析失败、超时）
    /// 都返回 nil，不算有效样本。
    private static func sampleOffset(urlString: String) async -> TimeInterval? {
        guard let rawURL = URL(string: urlString), let url = NetworkGuard.validated(rawURL) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = requestTimeout

        let start = Date()
        do {
            let (_, response) = try await NetworkGuard.session.data(for: request)
            let end = Date()
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let dateText = http.value(forHTTPHeaderField: "Date"),
                  let serverDate = parseRFC1123(dateText) else {
                return nil
            }
            let midpoint = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
            return serverDate.timeIntervalSince(midpoint)
        } catch {
            return nil
        }
    }

    /// RFC 1123（HTTP `Date` 头固定格式）。每次新建 formatter：校准一天没几次，
    /// 正确性（locale/timeZone 不被共享状态污染）比复用的开销重要。
    private static func parseRFC1123(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX") // 星期与月份名必须按英文解析
        formatter.timeZone = TimeZone(identifier: "UTC")     // Date 头恒为 GMT
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }

    private static func median(of values: [TimeInterval]) -> TimeInterval {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1
            ? sorted[middle]
            : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
