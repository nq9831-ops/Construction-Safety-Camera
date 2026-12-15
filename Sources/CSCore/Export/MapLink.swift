import Foundation

/// 地图跳转链接构造。
///
/// 不依赖 Maps/UIKit，只生成 `maps://` URL，由调用方决定是否 `open`。
public enum MapLink {

    /// 生成 `maps://?ll=<lat>,<lng>&q=<label>` 形式的链接。
    ///
    /// 坐标先做有限性检查再比范围：`NaN < 90` 与 `NaN > -90` 同为 false，
    /// 只写范围比较会让 NaN 穿透成一条无效链接。
    ///
    /// - Returns: 坐标非法（NaN/无穷/越界）时返回 nil。
    public static func url(lat: Double, lng: Double, label: String) -> URL? {
        guard lat.isFinite, lng.isFinite else { return nil }
        guard (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lng) else { return nil }

        // 只保留 RFC 3986 unreserved：`.urlQueryAllowed` 会放过 `&`、`=`、`+`，
        // 标签里带一个 `&ll=0,0` 就能改写整条 query。
        let encodedLabel = label.addingPercentEncoding(withAllowedCharacters: Self.labelAllowed) ?? ""
        return URL(string: "maps://?ll=\(lat),\(lng)&q=\(encodedLabel)")
    }

    /// Slippy map 瓦片号（OSM 约定）：经度均分、纬度按墨卡托。
    /// 返回 `nil` = 坐标非法（NaN/越界）或 zoom 不在 0…19。
    public static func tileXY(lat: Double, lng: Double, zoom: Int) -> (x: Int, y: Int)? {
        guard zoom >= 0, zoom <= 19,
              lat.isFinite, lng.isFinite,
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lng) else { return nil }
        let n = pow(2.0, Double(zoom))
        let x = Int(floor((lng + 180) / 360 * n))
        let latRad = lat * .pi / 180
        let y = Int(floor((1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n))
        let maxIndex = Int(n) - 1
        guard x >= 0, x <= maxIndex, y >= 0, y <= maxIndex else { return nil }
        return (x, y)
    }

    /// label 的百分号编码白名单（RFC 3986 unreserved）。
    private static let labelAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()
}
