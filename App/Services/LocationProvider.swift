import Combine
import CoreLocation
import Foundation

/// 一次定位快照。纯值 + Sendable：可以在隔离边界之间自由传递，
/// UI 与水印管线不需要接触任何 CoreLocation 类型。
struct LocationFix: Equatable, Sendable {
    var lat: Double
    var lng: Double
    var altitude: Double?
    /// 米；负值视为无效。
    var horizontalAccuracy: Double
    /// 度，0 = 正北。真北不可得时退回磁北。
    var heading: Double?
    var timestamp: Date
}

/// 定位提供者。水印里的地点栏是「有则显示、无则留空」——定位失败永远不阻塞拍摄，
/// 调用方拿到 nil 就直接省略该栏。
///
/// 隔离设计：CLLocationManager 必须生活在带 RunLoop 的线程上，因此整类 @MainActor；
/// 系统回调落在任意队列，先在回调里提取纯值（坐标、精度这些 Double/Date）再跳回
/// 主线程，CoreLocation 对象本身从不过隔离边界。
@MainActor
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {

    static let shared = LocationProvider()

    /// 最近一次定位快照。有效性交给 `isUsable` 判断，调用方不要自己拿 accuracy 猜。
    @Published private(set) var last: LocationFix?

    @Published private(set) var authorization: CLAuthorizationStatus

    /// 60 秒内的定位才算「新鲜」：施工巡查走几十米后，旧坐标已经不代表现场。
    private static let freshInterval: TimeInterval = 60

    private let manager = CLLocationManager()
    /// 用户是否要求过持续采集（start/stop 语义）；`current` 的临时补启动不改这个标志。
    private var wantsUpdates = false
    private var latestHeading: Double?
    private var pendingWaiters: [FixWaiter] = []

    private override init() {
        authorization = CLLocationManager.authorizationStatus()
        super.init()
        manager.delegate = self
    }

    // MARK: - 采集开关

    func start() {
        wantsUpdates = true
        authorization = manager.authorizationStatus
        switch manager.authorizationStatus {
        case .notDetermined:
            // 授权弹窗只在用户明确 start 时出现；被拒后不反复打扰，水印静默降级。
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            activateUpdates()
        default:
            break
        }
    }

    func stop() {
        wantsUpdates = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// 最近一次定位在 60 秒内且有效则直接返回；否则等到一次新定位，
    /// 最多等 timeout 秒，超时返回 nil。
    func current(timeout: TimeInterval = 3) async -> LocationFix? {
        if let fix = last, Self.isUsable(fix) { return fix }
        // 调用方没走过 start() 但授权已具备：补一次采集，否则「等新定位」必然白等。
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            activateUpdates()
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<LocationFix?, Never>) in
            let waiter = FixWaiter(continuation: continuation)
            pendingWaiters.append(waiter)
            let nanoseconds = UInt64(max(0, timeout) * 1_000_000_000)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                self?.fulfill(waiter, with: nil)
            }
        }
    }

    // MARK: - 私有：采集与唤醒

    private func activateUpdates() {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    /// 完成一个等待者。resolved 标记保证「超时」与「新定位」不会双重 resume。
    private func fulfill(_ waiter: FixWaiter, with fix: LocationFix?) {
        if waiter.fulfill(with: fix) {
            pendingWaiters.removeAll { $0 === waiter }
        }
    }

    private func ingest(_ samples: [(lat: Double, lng: Double, altitude: Double, accuracy: Double, timestamp: Date)]) {
        // 多个样本取精度最好的一个；全负精度照样落 last，让 isUsable 去判无效。
        guard let best = samples.min(by: { $0.accuracy < $1.accuracy }) else { return }
        let fix = LocationFix(
            lat: best.lat,
            lng: best.lng,
            altitude: best.altitude.isFinite ? best.altitude : nil,
            horizontalAccuracy: best.accuracy,
            heading: latestHeading,
            timestamp: best.timestamp
        )
        last = fix
        let waiters = pendingWaiters
        pendingWaiters = []
        for waiter in waiters {
            waiter.fulfill(with: fix)
        }
    }

    private static func isUsable(_ fix: LocationFix) -> Bool {
        guard fix.horizontalAccuracy >= 0, fix.lat.isFinite, fix.lng.isFinite else { return false }
        let age = Date().timeIntervalSince(fix.timestamp)
        return age >= -5 && age <= freshInterval
    }

    // MARK: - CLLocationManagerDelegate（任意线程回调，只提取纯值再回主线程）

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.wantsUpdates,
               status == .authorizedWhenInUse || status == .authorizedAlways {
                self.activateUpdates()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let samples: [(lat: Double, lng: Double, altitude: Double, accuracy: Double, timestamp: Date)] = locations.map {
            ($0.coordinate.latitude, $0.coordinate.longitude, $0.altitude, $0.horizontalAccuracy, $0.timestamp)
        }
        Task { @MainActor in
            self.ingest(samples)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in
            self.latestHeading = heading
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 刻意留空：单次定位失败静默降级，水印省略地点栏，绝不打扰拍摄。
    }

    /// 一次「等待新定位」的挂起请求。
    private final class FixWaiter {
        private let continuation: CheckedContinuation<LocationFix?, Never>
        private var resolved = false

        init(continuation: CheckedContinuation<LocationFix?, Never>) {
            self.continuation = continuation
        }

        /// 返回是否由本次完成（首次）。只在主线程调用。
        func fulfill(with fix: LocationFix?) -> Bool {
            guard !resolved else { return false }
            resolved = true
            continuation.resume(returning: fix)
            return true
        }
    }
}
