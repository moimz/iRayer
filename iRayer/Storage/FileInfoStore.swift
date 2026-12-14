import Foundation
import Observation

/// 파일 하나의 정보: 길이·해상도·코덱·오디오/자막 트랙 (2026-12-14, 사용자).
/// 파일마다 하나(키 "#해시|크기")라 어느 라이브러리·폴더·기기에서 읽어도 같은 값이다. iCloud 로 다른 기기에도 간다.
/// - 라이브러리를 훑을 때 파일 앞뒤 64KB(MP4 는 목차)에서 읽어 채운다 (FileProbe, played = false).
/// - 처음 재생할 때 플레이어가 잰 값으로 고친다 (played = true). 그 뒤로는 훑기가 덮어쓰지 않는다.
/// - 전에는 재생 상태(VideoPlaybackState.media·duration)에만 있었다 → 켤 때 그것으로 채운다.
nonisolated struct FileInfo: Codable, Equatable, Sendable {
    nonisolated struct Track: Codable, Equatable, Sendable {
        /// FourCC 비슷한 소문자 이름 (MediaInfo 이름표와 같다: mp4a, a52, dts …, 자막은 srt, ass, pgs …)
        var codec: String
        var channels: Int?
        /// 언어 (ISO 639-2, 예: kor, eng)
        var language: String?
        var name: String?
        var isDefault: Bool?
        var forced: Bool?
    }

    /// 길이 (초)
    var duration: Double?
    var width: Int?
    var height: Int?
    var videoCodec: String?
    /// HDR10 · HLG · DV (돌비 비전)
    var hdr: String?
    var audio: [Track] = []
    var subtitles: [Track] = []
    /// MP4 목차로 잰 소리·영상의 최대 어긋남 (초, 재생할 때 잰다)
    var interleaveSkew: Double?
    /// 재생해서 확인한 값인지 (훑을 때 읽은 값은 TS 길이처럼 대략일 수 있다)
    var played = false
    /// 훑을 때 머리글을 읽어 본 적이 있는지 (못 읽는 형식도 true — 훑을 때마다 다시 읽지 않게, 2026-12-14)
    var probed: Bool?
    var updatedAt = Date.now

    /// 화질 등급 (라이브러리 포스터 뱃지·화질 필터, 2026-12-14 사용자). 파일 줄의 해상도와 같은 기준 (가로·세로 중 큰 쪽)
    nonisolated enum Quality: Int, Comparable, CaseIterable, Sendable {
        case sd = 1, hd, fhd, uhd

        var label: String {
            switch self {
            case .sd: "SD"
            case .hd: "HD"
            case .fhd: "FHD"
            case .uhd: "4K"
            }
        }

        static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
    }

    var quality: Quality? {
        let w = width ?? 0, h = height ?? 0
        guard w > 0 || h > 0 else { return nil }
        if w >= 3800 || h >= 2100 { return .uhd }
        if w >= 1900 || h >= 1060 { return .fhd }
        if w >= 1260 || h >= 700 { return .hd }
        return .sd
    }

    /// 기본 오디오 트랙 (기본 표시가 있는 것, 없으면 첫 트랙)
    var mainAudio: Track? { audio.first { $0.isDefault == true } ?? audio.first }

    /// 화면에 보일 해상도·코덱 (재생 상태의 옛 MediaInfo 와 같은 모양으로)
    var media: MediaInfo? {
        guard width != nil || videoCodec != nil || !audio.isEmpty else { return nil }
        return MediaInfo(width: width ?? 0, height: height ?? 0, videoCodec: videoCodec, audioCodec: mainAudio?.codec,
                         audioChannels: mainAudio?.channels, interleaveSkew: interleaveSkew)
    }
}

/// 파일 정보 저장소 (User.sqlite 의 file_info, 키 "#해시|크기")
@Observable
final class FileInfoStore {
    static let shared = FileInfoStore()

    @ObservationIgnored private var infos: [String: FileInfo] = [:]
    /// 화면이 다시 읽게 하는 신호 (몇 개씩 모아서 올린다)
    private(set) var revision = 0
    @ObservationIgnored private var bumpTask: Task<Void, Never>?

    private init() {
        let rows = (try? AppDatabase.user.query("SELECT key, data FROM file_info")) ?? []
        for row in rows {
            guard let key = row.string("key"), let data = row.string("data"),
                  let info = try? JSONDecoder().decode(FileInfo.self, from: Data(data.utf8)) else { continue }
            infos[key] = info
        }
        migrateFromPlayback()
    }

    /// 파일 정보. 없으면 재생 상태의 옛 정보 (다른 기기의 옛 앱이 올린 것)
    func info(for key: String) -> FileInfo? {
        _ = revision
        if let info = infos[key] { return info }
        return Self.fromPlayback(PlaybackStateStore.shared.state(for: key))
    }

    func has(_ key: String) -> Bool { infos[key] != nil }

    /// 재생해서 잰 정보가 있는지 (있으면 다시 재지 않는다)
    /// 바뀜 (2026-12-14): 해상도·코덱까지 있어야 잰 것으로 본다. 예전 재생 상태에서 옮긴 것 중 길이만 있던 것은 played 인데
    ///   해상도가 없어, 다시 재생해도 채우지 않던 것 (사용자: 재생해도 화질이 안 채워짐)
    func isPlayed(_ key: String) -> Bool {
        guard let info = infos[key], info.played else { return false }
        return (info.width ?? 0) > 0 || info.videoCodec != nil
    }

    var keys: [String] { Array(infos.keys) }

    /// 훑을 때 읽어야 하는지: 정보가 없거나, 해상도·코덱·오디오를 모르는데 아직 읽어 본 적 없는 것
    /// 바뀜 (2026-12-14): 예전 재생 기록에서 길이만 옮겨 온 정보(아이폰 427개)는 있어도 다시 읽는다
    ///   (재생 상태의 media 를 맥이 지운 뒤에 옮겨 길이만 남았고, 맥 것과 시각이 같아 동기화로도 바뀌지 않았다 — 사용자)
    func needsProbe(_ key: String) -> Bool {
        guard let info = infos[key] else { return true }
        return info.probed != true && (info.width ?? 0) == 0 && info.videoCodec == nil && info.audio.isEmpty
    }

    /// 훑을 때 읽은 정보 저장 (이미 해상도 등이 있으면 그대로, 길이만 있던 것은 읽은 값을 합친다)
    func saveProbed(_ info: FileInfo, for key: String) {
        guard needsProbe(key) else { return }
        var merged = info
        merged.probed = true
        if let old = infos[key] {
            merged.played = old.played
            merged.duration = old.played ? (old.duration ?? info.duration) : (info.duration ?? old.duration)
            merged.interleaveSkew = old.interleaveSkew
        }
        set(merged, for: key)
    }

    /// 재생할 때 알아낸 정보로 고친다
    func update(_ key: String, _ change: (inout FileInfo) -> Void) {
        var info = infos[key] ?? FileInfo()
        change(&info)
        set(info, for: key)
    }

    /// 여러 파일의 정보 지우기 (iCloud 데이터 정리, 다른 기기에서도 지워진다)
    func remove(_ keys: [String]) {
        for key in keys where infos[key] != nil {
            infos[key] = nil
            save(key)
            SyncEngine.shared.changed(Self.syncKind, key: key)
        }
        bump()
    }

    private func set(_ info: FileInfo, for key: String) {
        var info = info
        info.updatedAt = .now
        infos[key] = info
        save(key)
        SyncEngine.shared.changed(Self.syncKind, key: key)
        bump()
    }

    /// 화면 갱신은 잠깐 모아서 (훑는 동안 파일마다 다시 그리지 않게)
    private func bump() {
        guard bumpTask == nil else { return }
        bumpTask = Task {
            try? await Task.sleep(for: .seconds(1))
            revision += 1
            bumpTask = nil
        }
    }

    private func save(_ key: String) {
        if let info = infos[key], let data = try? JSONEncoder().encode(info) {
            try? AppDatabase.user.execute(
                "INSERT INTO file_info (key, data, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET data = excluded.data, updated_at = excluded.updated_at",
                [.text(key), .text(String(decoding: data, as: UTF8.self)), .of(info.updatedAt)]
            )
        } else {
            try? AppDatabase.user.execute("DELETE FROM file_info WHERE key = ?", [.text(key)])
        }
    }

    /// 재생 상태에만 있던 해상도·코덱·길이를 파일 정보로 (없는 것만, 켤 때마다 — 다른 기기 옛 앱이 올린 것도)
    private func migrateFromPlayback() {
        // 바뀜 (2026-12-14): "이름|크기" 키(해시 없이 폴더에서 본 파일)도 — 플레이어가 그 키로 파일 정보를 쓰므로
        for key in PlaybackStateStore.shared.keys where infos[key] == nil {
            guard var info = Self.fromPlayback(PlaybackStateStore.shared.state(for: key)) else { continue }
            info.updatedAt = PlaybackStateStore.shared.state(for: key).updatedAt
            infos[key] = info
            save(key)
            SyncEngine.shared.changed(Self.syncKind, key: key)
        }
    }

    private static func fromPlayback(_ state: VideoPlaybackState) -> FileInfo? {
        guard state.media != nil || state.duration > 0 else { return nil }
        var info = FileInfo()
        info.duration = state.duration > 0 ? state.duration : nil
        if let media = state.media {
            info.width = media.width > 0 ? media.width : nil
            info.height = media.height > 0 ? media.height : nil
            info.videoCodec = media.videoCodec
            info.interleaveSkew = media.interleaveSkew
            if let codec = media.audioCodec { info.audio = [FileInfo.Track(codec: codec, channels: media.audioChannels)] }
        }
        info.played = true
        return info
    }
}

// MARK: - 동기화

extension FileInfoStore {
    static let syncKind = "fileinfo"

    var syncKinds: [SyncEngine.Kind] {
        [
        SyncEngine.Kind(name: Self.syncKind) { [unowned self] in
            Array(infos.keys)
        } payload: { [unowned self] key in
            infos[key].flatMap { try? syncEncoder.encode($0) }
        } date: { [unowned self] key in
            infos[key]?.updatedAt
        } apply: { [unowned self] key, data in
            guard let info = try? JSONDecoder().decode(FileInfo.self, from: data) else { return false }
            // 재생해서 확인한 값을 훑어서 읽은 값으로 덮지 않는다 (다른 기기가 나중에 훑었을 때) → 우리 것을 다시 올린다
            if infos[key]?.played == true && !info.played {
                Task { SyncEngine.shared.changed(Self.syncKind, key: key) }
                return true
            }
            infos[key] = info
            save(key)
            bump()
            return true
        } delete: { [unowned self] key in
            infos[key] = nil
            save(key)
            bump()
        }]
    }
}
