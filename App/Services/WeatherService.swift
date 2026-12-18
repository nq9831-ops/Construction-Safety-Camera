import Foundation

/// 天气水印：Open-Meteo 公共接口，免费、无需任何密钥。
///
/// 水印宁缺毋滥：天气主请求失败就整体返回 nil（不编造、不显示半截文案）；
/// 空气质量是锦上添花，拿不到只省略 PM2.5 一段。内存缓存 10 分钟、按 0.01°
/// （约 1 公里）网格取整作键——同一场巡查里相邻几张照片共享一次结果，
/// 请求量与水印新鲜度都在合理区间。
final class WeatherService: @unchecked Sendable {

    static let shared = WeatherService()
    private init() {}

    /// 字段全部 Optional：Open-Meteo 少给一个字段不该让整包解码失败，
    /// 缺哪段就省略哪段。
    private struct ForecastResponse: Decodable {
        let current: Current?
        struct Current: Decodable {
            let temperature_2m: Double?
            let relative_humidity_2m: Double?
            let wind_speed_10m: Double?
            let wind_direction_10m: Double?
            let weather_code: Int?
        }
    }

    private struct AirQualityResponse: Decodable {
        let current: Current?
        struct Current: Decodable {
            let pm2_5: Double?
        }
    }

    private struct CacheEntry {
        let text: String
        let at: Date
    }

    private static let cacheLifetime: TimeInterval = 600 // 10 分钟
    private static let requestTimeout: TimeInterval = 6

    /// NSLock 而非 actor：调用方不是 @MainActor，天气请求不该被绑到主线程上排队。
    private let lock = NSLock()
    private var cache: [String: CacheEntry] = [:]

    /// 形如「多云 29度 湿度68% 东北风3级 PM2.5 35」。天气请求失败整体返回 nil。
    func weatherText(lat: Double, lng: Double) async -> String? {
        guard lat.isFinite, lng.isFinite,
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lng) else {
            return nil
        }
        let key = "\(Int((lat * 100).rounded())),\(Int((lng * 100).rounded()))"
        if let entry = readCache(key), Date().timeIntervalSince(entry.at) < Self.cacheLifetime {
            return entry.text
        }

        // 两个请求并发：串行的话现场弱网下等待翻倍。
        async let forecast = Self.fetch(Self.forecastURL(lat: lat, lng: lng), as: ForecastResponse.self)
        async let airQuality = Self.fetch(Self.airQualityURL(lat: lat, lng: lng), as: AirQualityResponse.self)

        guard let current = await forecast?.current else { return nil }
        let air = await airQuality

        var segments: [String] = []
        if let code = current.weather_code, let name = Self.weatherName(ofCode: code) {
            segments.append(name)
        }
        if let temperature = current.temperature_2m {
            // 文案与水印栏约定保持一致（「29度」而非「29°」），全角可读性在施工现场更强。
            segments.append("\(Int(temperature.rounded()))度")
        }
        if let humidity = current.relative_humidity_2m {
            segments.append("湿度\(Int(humidity.rounded()))%")
        }
        if let speed = current.wind_speed_10m, let direction = current.wind_direction_10m {
            segments.append("\(Self.windName(ofDegrees: direction))\(Self.beaufortLevel(kmh: speed))级")
        }
        if let pm25 = air?.current?.pm2_5 {
            segments.append("PM2.5 \(Int(pm25.rounded()))")
        }
        guard !segments.isEmpty else { return nil }

        let text = segments.joined(separator: " ")
        writeCache(key, text)
        return text
    }

    // MARK: - 请求

    private static func forecastURL(lat: Double, lng: Double) -> URL? {
        guard var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", lat)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", lng)),
            URLQueryItem(
                name: "current",
                value: "temperature_2m,relative_humidity_2m,wind_speed_10m,wind_direction_10m,weather_code"
            ),
        ]
        guard let url = components.url else { return nil }
        return NetworkGuard.validated(url)
    }

    private static func airQualityURL(lat: Double, lng: Double) -> URL? {
        guard var components = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", lat)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", lng)),
            URLQueryItem(name: "current", value: "pm2_5"),
        ]
        guard let url = components.url else { return nil }
        return NetworkGuard.validated(url)
    }

    /// 字段缺失容错到底：HTTP 非 2xx、解码失败、超时统统等价于「没有数据」。
    private static func fetch<T: Decodable>(_ url: URL?, as type: T.Type) async -> T? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        do {
            let (data, response) = try await NetworkGuard.session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(T.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - WMO 天气码 / 风向 / 风级

    /// WMO 天气码 → 中文。范围外的码返回 nil（宁可不显示这一段，不猜）。
    private static func weatherName(ofCode code: Int) -> String? {
        switch code {
        case 0: return "晴"
        case 1, 2: return "多云"
        case 3: return "阴"
        case 45, 48: return "雾"
        case 51...57: return "毛毛雨"
        case 61...67: return "雨"
        case 71...77: return "雪"
        case 80...82: return "阵雨"
        case 95...99: return "雷暴"
        default: return nil
        }
    }

    /// 风向 8 方位，每 45° 一档、22.5° 为界：350° 与 0° 都归北风，
    /// 不能让风向在正北两侧抖动。
    private static func windName(ofDegrees degrees: Double) -> String {
        let names = ["北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"]
        let normalized = degrees.truncatingRemainder(dividingBy: 360)
        let positive = normalized < 0 ? normalized + 360 : normalized
        let index = Int((positive + 22.5) / 45) % 8
        return names[index]
    }

    /// 蒲福风级（km/h 边界：0 级 <1，1 级 1–5，2 级 6–11，3 级 12–19 … 12 级 ≥118）。
    /// Open-Meteo 的 `wind_speed_10m` 默认单位就是 km/h，不额外换算 m/s。
    private static func beaufortLevel(kmh: Double) -> Int {
        let thresholds: [Double] = [1, 6, 12, 20, 29, 39, 50, 62, 75, 89, 103, 118]
        var level = 0
        for threshold in thresholds where kmh >= threshold {
            level += 1
        }
        return level
    }

    // MARK: - 缓存

    private func readCache(_ key: String) -> CacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private func writeCache(_ key: String, _ text: String) {
        lock.lock()
        defer { lock.unlock() }
        // 顺手清掉过期项：一场巡查可能跨几十个网格，字典不该只增不减。
        let cutoff = Date().addingTimeInterval(-Self.cacheLifetime)
        cache = cache.filter { $0.value.at > cutoff }
        cache[key] = CacheEntry(text: text, at: Date())
    }
}
