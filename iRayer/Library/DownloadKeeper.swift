#if os(iOS)
import CoreLocation

/// 다운로드·파일 작업 중에 앱을 나가도 멈추지 않게 위치를 아주 낮은 정확도로 켜 둔다 (위치 값은 쓰지 않는다, 2026-12-12 사용자).
/// iOS 는 위치를 받는 중인 앱을 백그라운드에서 멈추지 않는다 (iVNC BackgroundKeeper 와 같은 방식).
/// 설정 › 일반 "백그라운드에서 계속하기" 가 켜져 있고 하는 일이 있을 때만 켠다. 그동안 상태 막대에 위치 표시가 보인다.
/// 바뀜 (2026-12-12, 사용자): 파일 작업(복사·이동·삭제·압축 풀기)도 붙잡는다 — 붙잡은 쪽마다 따로 켜고 끈다
final class DownloadKeeper: NSObject, CLLocationManagerDelegate {
    static let shared = DownloadKeeper()
    private let manager = CLLocationManager()
    /// 붙잡은 쪽 (다운로드 · 파일 작업)
    private var holders = Set<String>()
    private var wanted: Bool { !holders.isEmpty }
    private var running = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = CLLocationDistanceMax
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    func set(_ on: Bool, for holder: String = "download") {
        if on { holders.insert(holder) } else { holders.remove(holder) }
        refresh()
    }

    /// 설정이나 받는 상태가 바뀌면 켜거나 끈다
    func refresh() {
        let want = wanted && AppSettings.shared.downloadInBackground
        if want == running { return }
        if want {
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways: begin()
            default: break
            }
        } else {
            running = false
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
        }
    }

    private func begin() {
        running = true
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            let status = self.manager.authorizationStatus
            if !self.running, self.wanted, AppSettings.shared.downloadInBackground,
               status == .authorizedWhenInUse || status == .authorizedAlways { self.begin() }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}
}
#endif
