import Foundation

/// 拍摄上下文缓存：进相机页与每 30 秒刷新一次。
///
/// 为什么用缓存而不是快门时刻现取：取证相机的第一原则是「拍到」——
/// 快门按下时如果还在等定位 / 天气 / 瓦片的网络往返，用户会错过现场瞬间。
/// 缓存里略旧的地址 / 天气远比「拍不到」可取，水印会如实标注精度，
/// 拿不到定位时落 `0, 0` 由水印层写「定位不可用」，绝不编造位置。
struct CaptureContextSnapshot: Equatable {
    var lat: Double = 0
    var lng: Double = 0
    var altitude: Double?
    var heading: Double?
    /// 水平定位精度（米）。定位失败时为 `nil`，水印行如实省略。
    var accuracy: Double?
    var address: String?
    var weatherText: String?
    /// 定位小地图瓦片（PNG），拍摄时刻的快照，重烧时还原。
    var mapTile: Data?

    /// 坐标是否可信：`LocationFix` 拿不到时保持 `0, 0`，水印层据此降级。
    var hasLocation: Bool { lat != 0 || lng != 0 }
}
