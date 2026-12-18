import CSCore
import Foundation

/// OSM 瓦片下载与磁盘缓存（详情页小地图底图）。
///
/// OSM 瓦片使用政策要求请求带可识别的 User-Agent，默认 URLSession 的 UA 不满足，
/// 必须显式声明，否则瓦片服务器会拒绝。缓存放在 Caches 下，系统磁盘吃紧时可以
/// 整体回收——丢了只是小地图暂时没有底图，不影响任何取证数据。
final class MapTileService: Sendable {

    static let shared = MapTileService()
    private init() {}

    private static let zoom = 16
    private static let userAgent = "ConstructionSafetyCamera/0.1 (iOS)"
    private static let requestTimeout: TimeInterval = 6

    /// 取指定坐标所在瓦片的字节：在线直接下载并落缓存；离线（或下载失败）
    /// 命中磁盘缓存则返回缓存，否则 nil。
    func tileData(lat: Double, lng: Double) async -> Data? {
        guard let tile = MapLink.tileXY(lat: lat, lng: lng, zoom: Self.zoom) else { return nil }
        guard let rawURL = URL(string: "https://tile.openstreetmap.org/\(Self.zoom)/\(tile.x)/\(tile.y).png"),
              let url = NetworkGuard.validated(rawURL) else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = Self.requestTimeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await NetworkGuard.session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                // 非 2xx 走缓存兜底：瓦片服务器偶发拒绝不该让小地图变空白。
                return Self.cachedTile(x: tile.x, y: tile.y)
            }
            Self.store(data, x: tile.x, y: tile.y)
            return data
        } catch {
            return Self.cachedTile(x: tile.x, y: tile.y)
        }
    }

    // MARK: - 磁盘缓存

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("maptiles", isDirectory: true)
    }

    private static func tileURL(x: Int, y: Int) -> URL {
        cacheDirectory.appendingPathComponent("\(zoom)_\(x)_\(y).png")
    }

    private static func store(_ data: Data, x: Int, y: Int) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: tileURL(x: x, y: y), options: .atomic)
        } catch {
            // 缓存写失败不影响本次返回：瓦片只是底图，磁盘满时静默放弃。
        }
    }

    private static func cachedTile(x: Int, y: Int) -> Data? {
        try? Data(contentsOf: tileURL(x: x, y: y))
    }
}
