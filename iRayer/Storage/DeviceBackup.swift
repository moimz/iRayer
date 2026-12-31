#if os(iOS)
import Foundation

/// "이 기기" 폴더의 파일을 기기 백업(iCloud·Finder)에 넣을지 (2026-12-31, 사용자: 필요할 때만 백업하게). 기기마다 따로, 처음에는 백업한다.
/// 끄면 폴더와 그 안의 모든 것에 백업 제외 표시를 붙이고, 켜면 뗀다.
/// 파일을 바꾸거나 새로 넣으면 표시가 없을 수 있어 앱을 열고 나갈 때, 웹 다운로드가 끝날 때 다시 붙인다
nonisolated enum DeviceBackup {
    static let key = "backsUpDeviceFiles"
    /// 바꾼 뒤 끝까지 적용하지 못한 채 앱이 꺼졌는지
    private static let pendingKey = "deviceBackupPending"
    /// 켜고 끄기를 빨리 반복해도 차례로 하나씩, 그때의 설정대로 한다
    private static let queue = DispatchQueue(label: "irayer.devicebackup", qos: .utility)

    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// 설정을 바꿨을 때
    static func changed() {
        UserDefaults.standard.set(true, forKey: pendingKey)
        refresh()
    }

    /// 백업하는 동안은 할 일이 없다 (막 켰을 때만 표시를 뗀다)
    static func refresh() {
        queue.async {
            let defaults = UserDefaults.standard
            let excluded = !isOn
            guard excluded || defaults.bool(forKey: pendingKey) else { return }
            mark(URL.documentsDirectory, excluded: excluded)
            if isOn == !excluded { defaults.removeObject(forKey: pendingKey) }
        }
    }

    private static func mark(_ root: URL, excluded: Bool) {
        set(root, excluded)
        let keys: [URLResourceKey] = [.isExcludedFromBackupKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return }
        for case let url as URL in files { set(url, excluded) }
    }

    /// 이미 그 상태면 건드리지 않는다
    private static func set(_ url: URL, _ excluded: Bool) {
        if let now = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, now == excluded { return }
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? url.setResourceValues(values)
    }
}
#endif
