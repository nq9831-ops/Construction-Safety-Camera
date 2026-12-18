import CoreLocation
import Foundation

/// 逆地理编码：坐标 → 中文地址（水印地点栏）。
///
/// 联网增强之一，失败静默降级：离线、超限、无结果都返回 nil，水印省略地点栏。
/// 结果按 5 位小数（约 1 米网格）缓存进 UserDefaults——同一条街上反复拍摄
/// 不必一次次联网，缓存天然跨启动存活。
///
/// 无状态类型：地理编码器按 Apple 建议每次请求新建实例，缓存走全局 UserDefaults，
/// 因此可以安全地 Sendable 并发调用。
final class GeocodeService: Sendable {

    static let shared = GeocodeService()
    private init() {}

    /// 取坐标对应的简洁中文地址（大 → 小：省 / 市 / 区 / 街道）。
    func address(lat: Double, lng: Double) async -> String? {
        guard lat.isFinite, lng.isFinite,
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lng) else {
            return nil
        }
        let key = String(format: "cscamera.geocode.%.5f,%.5f", lat, lng)
        if let cached = UserDefaults.standard.string(forKey: key), !cached.isEmpty {
            return cached
        }

        let geocoder = CLGeocoder()
        let placemarks: [CLPlacemark]
        do {
            placemarks = try await geocoder.reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lng))
        } catch {
            // 离线 / 服务不可用 / 用户取消：静默降级，不缓存失败结果。
            return nil
        }
        guard let placemark = placemarks.first, let address = Self.formattedAddress(placemark) else {
            return nil
        }
        UserDefaults.standard.set(address, forKey: key)
        return address
    }

    /// 大 → 小拼接，重复段去重（`name` 常与 `thoroughfare` 同文，
    /// 去重后的地址才不会出现「望京街道望京街道」这种重复）。
    private static func formattedAddress(_ placemark: CLPlacemark) -> String? {
        var parts: [String] = []
        var seen = Set<String>()
        let ordered = [
            placemark.administrativeArea,
            placemark.locality,
            placemark.subLocality,
            placemark.thoroughfare ?? placemark.name,
        ]
        for part in ordered {
            guard let part, !part.isEmpty, seen.insert(part).inserted else { continue }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined()
    }
}
