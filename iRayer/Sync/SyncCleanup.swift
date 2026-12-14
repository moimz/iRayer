import Foundation

/// iCloud 동기화 데이터 정리 (2026-12-12, 사용자): 라이브러리에서 지워진 영상의 재생 상태(위치·다 본 표시·자막/오디오 싱크·화질 정보)·
/// 이어보기·재생목록 항목을 찾아 지운다. 지우면 다른 기기에서도 지워진다.
/// - 라이브러리 파일(해시 키 "#해시|크기")만 본다. 폴더에서 본 영상(이름|크기)은 라이브러리로 확인할 수 없어 그대로 둔다.
/// - 이 기기의 라이브러리가 모두 한 번 이상 다 훑어졌고 지금 훑는 중이 아닐 때만 (덜 훑은 라이브러리 때문에 멀쩡한 기록을 지우지 않게).
/// - 받아 둔 영상(다운로드)은 라이브러리에서 빠졌어도 볼 수 있으니 남긴다.
enum SyncCleanup {
    struct Plan {
        var playback: [String] = []
        /// 파일 정보 (길이·코덱, 2026-12-14)
        var fileInfo: [String] = []
        var history: Set<String> = []
        /// 재생목록 id → 남길 항목
        var playlists: [String: [Playlists.Item]] = [:]
        var playlistItemCount = 0

        var isEmpty: Bool { playback.isEmpty && fileInfo.isEmpty && history.isEmpty && playlistItemCount == 0 }

        var summary: String {
            var parts: [String] = []
            if !playback.isEmpty { parts.append("재생 상태 \(playback.count)개") }
            if !fileInfo.isEmpty { parts.append("파일 정보 \(fileInfo.count)개") }
            if !history.isEmpty { parts.append("이어보기 \(history.count)개") }
            if playlistItemCount > 0 { parts.append("재생목록 항목 \(playlistItemCount)개") }
            return parts.joined(separator: " · ")
        }
    }

    enum Blocked: Error, LocalizedError {
        case noLibrary, notScanned(String), scanning(String)

        var errorDescription: String? {
            switch self {
            case .noLibrary: "이 기기에 라이브러리가 없어 확인할 수 없습니다."
            case .notScanned(let name): "'\(name)' 라이브러리를 아직 다 훑지 않았습니다. 훑은 뒤에 다시 해 주세요."
            case .scanning(let name): "'\(name)' 라이브러리를 훑는 중입니다. 끝난 뒤에 다시 해 주세요."
            }
        }
    }

    /// 지울 것 찾기 (지우지는 않는다)
    static func plan() throws -> Plan {
        let libraries = LibraryStore.shared.libraries
        guard !libraries.isEmpty else { throw Blocked.noLibrary }
        if let library = libraries.first(where: { LibraryScanner.shared.isRunning($0.id) }) { throw Blocked.scanning(library.name) }
        if let library = libraries.first(where: { $0.scannedAt == nil }) { throw Blocked.notScanned(library.name) }

        // 라이브러리에 있는 파일 (해시 키)
        let rows = (try? AppDatabase.library.query("SELECT DISTINCT hash, size FROM files WHERE hash IS NOT NULL")) ?? []
        var present = Set(rows.compactMap { row -> String? in
            guard let hash = row.string("hash"), let size = row.int("size") else { return nil }
            return "#\(hash)|\(size)"
        })
        present.formUnion(Downloads.shared.records.keys)
        let isGone = { (key: String) in key.hasPrefix("#") && !present.contains(key) }

        var plan = Plan()
        plan.playback = PlaybackStateStore.shared.keys.filter(isGone).sorted()
        plan.fileInfo = FileInfoStore.shared.keys.filter(isGone).sorted()
        plan.history = Set(WatchHistory.shared.entries.map(\.id).filter(isGone))
        for list in Playlists.shared.lists {
            let kept = list.items.filter { !isGone($0.key) }
            if kept.count != list.items.count {
                plan.playlists[list.id] = kept
                plan.playlistItemCount += list.items.count - kept.count
            }
        }
        return plan
    }

    static func apply(_ plan: Plan) {
        PlaybackStateStore.shared.remove(plan.playback)
        FileInfoStore.shared.remove(plan.fileInfo)
        WatchHistory.shared.forget { plan.history.contains($0.stateKey) }
        for (id, items) in plan.playlists { Playlists.shared.setItems(items, of: id) }
    }
}
