import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// 다운로드 (2026-12-12, 사용자): 라이브러리 영상을 기기에 받아 두고 서버 없이 본다.
/// - 받는 곳: 아이폰·아이패드는 앱 전용 폴더(Application Support/iRayer/Downloads)/작품 제목/파일 — 파일 앱·탐색에 안 보이고 설정의 다운로드 목록에서만 본다.
///   맥은 ~/Movies/iRayer/작품 제목/파일 (맥의 이 기기 "동영상" 에 내 영상과 섞이지 않게)
///   바뀜 (2026-12-12, 사용자): 아이폰·아이패드는 처음에 이 기기(Documents)에 받았다가 파일 앱에서 안 보이는 곳으로 옮김
/// - 같은 파일인지는 해시+크기(라이브러리 files, OpenSubtitles 해시). 재생 위치 키도 해시+크기라 받은 파일로 봐도 이어보기가 이어진다.
/// - 목록은 기기마다 (iCloud 로 맞추지 않음). 받는 중에는 ".part" 에 쓰고, 끊기면 다음에 이어 받는다.
@Observable
final class Downloads {
    static let shared = Downloads()

    /// 받아 둔 파일 하나
    struct Record: Codable, Identifiable {
        let hash: String
        let size: Int64
        /// 받는 폴더 기준 경로 ("작품/파일.mkv")
        var path: String
        /// 같이 받은 자막 (받는 폴더 기준 경로)
        var subtitles: [String] = []
        /// 원래 라이브러리 파일 주소와 서버 (이어보기 기록에는 이 주소를 남긴다)
        let remote: URL
        let serverID: UUID?
        var title: String?
        var addedAt: Date

        var id: String { Downloads.key(hash, size) }
    }

    /// 받는 중이거나 기다리는 것
    @Observable
    final class Job: Identifiable {
        let video: VideoFile
        let folderName: String
        var done: Int64 = 0
        var failure: String?
        @ObservationIgnored fileprivate var work: Task<Void, Never>?

        init(video: VideoFile, folderName: String) {
            self.video = video
            self.folderName = folderName
        }

        var id: String { Downloads.key(video.hash ?? "", video.size) }
        var fraction: Double? { video.size > 0 && done > 0 ? min(Double(done) / Double(video.size), 1) : nil }
    }

    enum Status: Equatable {
        case none
        /// 기다리는 중 (앞의 것을 받는 중)
        case queued
        case downloading(Double?)
        case failed(String)
        case done
    }

    private(set) var records: [String: Record] = [:]
    /// 받는 순서 (한 번에 하나: NAS 를 덜 괴롭히게)
    private(set) var jobs: [Job] = []
    /// 지금 받는 것
    private(set) var running: Job?

    @ObservationIgnored private let listURL = AppPaths.support.appending(path: "Downloads.json")
    @ObservationIgnored private var runner: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    /// 받는 폴더
    static var folder: URL {
        #if os(macOS)
        URL.moviesDirectory.appending(path: "iRayer", directoryHint: .isDirectory)
        #else
        AppPaths.support.appending(path: "Downloads", directoryHint: .isDirectory)
        #endif
    }

    static func key(_ hash: String, _ size: Int64) -> String { "#\(hash)|\(size)" }

    private init() {
        if let data = try? Data(contentsOf: listURL),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            records = Dictionary(saved.records.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            // 앱이 꺼지기 전에 받던 것은 이어 받는다 (.part 에 받은 만큼은 건너뛴다)
            jobs = saved.pending.map { Job(video: $0.video, folderName: $0.folderName) }
        }
        #if os(iOS)
        moveOutOfDocuments()
        Self.setExcludedFromBackup(Self.folder, true)
        #endif
        prune()
        if !jobs.isEmpty { Task { self.start() } }
    }

    #if os(iOS)
    /// 받는 폴더는 iCloud 백업에서 뺀다 (받은 영상이 백업 용량을 채우지 않게, 사용자)
    private static func setExcludedFromBackup(_ url: URL, _ excluded: Bool) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? url.setResourceValues(values)
    }

    /// 한 번만 (2026-12-12): 이 기기(Documents)에 받았던 작품 폴더를 앱 전용 폴더로 옮기고, Documents 백업 제외를 푼다
    private func moveOutOfDocuments() {
        let flag = "downloadsMovedOutOfDocuments"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let fileManager = FileManager.default
        let old = URL.documentsDirectory
        try? fileManager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        // 받은 것·받던 것(.part)의 작품 폴더
        var names = Set(records.values.compactMap { $0.path.split(separator: "/").first.map(String.init) })
        for job in jobs { names.insert(Self.directory(for: job).lastPathComponent) }
        for name in names {
            let source = old.appending(path: name, directoryHint: .isDirectory)
            let target = Self.folder.appending(path: name, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: source.path(percentEncoded: false)),
                  !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else { continue }
            try? fileManager.moveItem(at: source, to: target)
        }
        Self.setExcludedFromBackup(old, false)
    }
    #endif

    // MARK: - 찾기

    func status(of video: VideoFile) -> Status {
        guard let hash = video.hash else { return .none }
        let key = Self.key(hash, video.size)
        if records[key] != nil { return .done }
        guard let job = jobs.first(where: { $0.id == key }) else { return .none }
        if let failure = job.failure { return .failed(failure) }
        return job === running ? .downloading(job.fraction) : .queued
    }

    /// 받아 둔 로컬 파일 (원래 파일 정보·해시는 그대로, 주소만 로컬). 파일이 없어졌으면 목록에서 빼고 nil.
    func local(for video: VideoFile) -> VideoFile? {
        guard let hash = video.hash, let record = records[Self.key(hash, video.size)] else { return nil }
        let url = Self.folder.appending(path: record.path)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            prune()
            return nil
        }
        var local = VideoFile(url: url, size: video.size, modifiedAt: video.modifiedAt, displayTitle: video.displayTitle)
        local.hash = hash
        local.subtitles = record.subtitles.map { Self.folder.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        return local
    }

    /// 받은 로컬 파일이면 원래 라이브러리 파일 (탐색에서 직접 열어도 이어보기에 원래 주소를 남기게)
    func origin(of video: VideoFile) -> VideoFile? {
        guard let record = record(forLocal: video.url) else { return nil }
        var origin = VideoFile(url: record.remote, size: record.size, modifiedAt: video.modifiedAt, serverID: record.serverID,
                               displayTitle: video.displayTitle ?? record.title)
        origin.hash = record.hash
        return origin
    }

    /// 로컬 파일 주소 → 받은 기록
    func record(forLocal url: URL) -> Record? {
        guard url.isFileURL, let relative = Self.relativePath(url) else { return nil }
        return records.values.first { $0.path == relative }
    }

    /// 받는 폴더 안이면 그 기준 경로
    static func relativePath(_ url: URL) -> String? {
        let root = canonical(folder)
        let path = canonical(url)
        guard path.hasPrefix(root + "/") else { return nil }
        return String(path.dropFirst(root.count + 1))
    }

    /// 받는 폴더 안인지 (이 기기 폴더를 라이브러리·폴더로 넣지 못하게, 홈·검색 색인에서 빼게)
    static func isInside(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let root = canonical(folder)
        let path = canonical(url)
        return path == root || path.hasPrefix(root + "/")
    }

    private static func canonical(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// 받은 파일 전체 크기
    var totalSize: Int64 { records.values.reduce(0) { $0 + $1.size } }

    // MARK: - 받기

    /// 라이브러리 파일을 받는다 (해시가 있어야 한다). folderName: 작품 제목 (그 이름의 폴더에 넣는다)
    func download(_ video: VideoFile, folderName: String) {
        guard let hash = video.hash, video.url.scheme != "file" else { return }
        let key = Self.key(hash, video.size)
        guard records[key] == nil else { return }
        if let job = jobs.first(where: { $0.id == key }) {
            // 실패한 것은 다시
            if job.failure != nil { job.failure = nil; start() }
            return
        }
        jobs.append(Job(video: video, folderName: folderName))
        save()
        start()
    }

    /// 실패한 것 다시 받기 (앱으로 돌아올 때: 백그라운드에서 멈췄다 끊긴 것)
    func retryFailed() {
        guard jobs.contains(where: { $0.failure != nil }) else { return }
        for job in jobs { job.failure = nil }
        start()
    }

    /// 받는 중·기다리는 것 그만두기 (받다 만 파일은 지운다)
    func cancel(_ video: VideoFile) {
        guard let hash = video.hash, let index = jobs.firstIndex(where: { $0.id == Self.key(hash, video.size) }) else { return }
        let job = jobs.remove(at: index)
        job.work?.cancel()
        let part = Self.partURL(for: job)
        try? FileManager.default.removeItem(at: part)
        save()
        start()
    }

    /// 받은 파일 지우기 (자막과, 비게 된 작품 폴더도)
    func remove(_ video: VideoFile) {
        guard let hash = video.hash, let record = records[Self.key(hash, video.size)] else { return }
        delete(record)
        save()
    }

    /// 받은 기록 하나 지우기 (설정의 다운로드 목록)
    func remove(_ record: Record) {
        guard records[record.id] != nil else { return }
        delete(record)
        save()
    }

    /// 받은 영상이 든 라이브러리 작품 화면 (시리즈면 그 시즌). 라이브러리에서 빠졌으면 nil
    static func route(of record: Record) -> BrowseItemRoute? {
        guard let file = LibraryData.files(withHash: record.hash, size: record.size).first(where: { $0.itemKey != nil }),
              let key = file.itemKey else { return nil }
        return BrowseItemRoute(libraryID: file.libraryID, key: key, season: file.season)
    }

    /// 모두 지우기 (설정 › iCloud·저장 공간)
    func removeAll() {
        for job in jobs { job.work?.cancel() }
        jobs.removeAll()
        running = nil
        for record in records.values { delete(record) }
        save()
    }

    private func delete(_ record: Record) {
        let fileManager = FileManager.default
        let url = Self.folder.appending(path: record.path)
        try? fileManager.removeItem(at: url)
        for subtitle in record.subtitles { try? fileManager.removeItem(at: Self.folder.appending(path: subtitle)) }
        let directory = url.deletingLastPathComponent()
        if Self.canonical(directory) != Self.canonical(Self.folder),
           (try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))?.isEmpty == true {
            try? fileManager.removeItem(at: directory)
        }
        records[record.id] = nil
    }

    /// 파일이 없어진 기록을 뺀다 (탐색·파일 앱에서 지운 것)
    func prune() {
        let gone = records.values.filter { !FileManager.default.fileExists(atPath: Self.folder.appending(path: $0.path).path(percentEncoded: false)) }
        guard !gone.isEmpty else { return }
        for record in gone { records[record.id] = nil }
        save()
    }

    /// 저장 형식: 받은 것 + 받을 것
    private struct Saved: Codable {
        struct Pending: Codable {
            let video: VideoFile
            let folderName: String
        }
        var records: [Record]
        var pending: [Pending]
    }

    private func save() {
        try? FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        let saved = Saved(records: Array(records.values), pending: jobs.map { Saved.Pending(video: $0.video, folderName: $0.folderName) })
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: listURL, options: .atomic)
        }
    }

    // MARK: - 받는 줄

    /// 기다리는 것이 있으면 하나씩 받는다
    private func start() {
        guard runner == nil else { return }
        guard let job = jobs.first(where: { $0.failure == nil }) else {
            keepAlive(false)
            return
        }
        keepAlive(true)
        #if os(iOS)
        TransferActivity.shared.poke()  // 다이내믹 아일랜드·잠금 화면에 진행 (2026-12-12)
        #endif
        running = job
        runner = Task {
            let work = Task { await self.run(job) }
            job.work = work
            await work.value
            self.running = nil
            self.runner = nil
            self.start()
        }
    }

    private func run(_ job: Job) async {
        do {
            let record = try await fetch(job)
            jobs.removeAll { $0 === job }
            records[record.id] = record
            save()
        } catch is CancellationError {
            // cancel() 이 목록에서 뺐다
        } catch {
            if Task.isCancelled { return }
            job.failure = error.localizedDescription
        }
    }

    /// 작품 폴더 (파일 이름에 못 쓰는 글자는 바꾼다)
    private static func directory(for job: Job) -> URL {
        let name = job.folderName.replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folder.appending(path: name.isEmpty ? "다운로드" : name, directoryHint: .isDirectory)
    }

    private static func partURL(for job: Job) -> URL {
        directory(for: job).appending(path: job.video.name + ".part")
    }

    /// 4MB 씩 받아 .part 뒤에 붙인다. 이미 받은 만큼은 건너뛴다(이어 받기). 다 받으면 이름을 바꾸고 같은 이름의 자막도 받는다.
    private func fetch(_ job: Job) async throws -> Record {
        let video = job.video
        let fileManager = FileManager.default
        let directory = Self.directory(for: job)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let part = Self.partURL(for: job)
        if !fileManager.fileExists(atPath: part.path(percentEncoded: false)) {
            fileManager.createFile(atPath: part.path(percentEncoded: false), contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        if offset > video.size {
            try handle.truncate(atOffset: 0)
            offset = 0
        }
        job.done = offset
        let chunk: Int64 = 4 << 20
        while offset < video.size {
            try Task.checkCancellation()
            let data = try await FileOperations.read(video.url, range: offset..<min(offset + chunk, video.size), serverID: video.serverID)
            guard !data.isEmpty else { throw RemoteAccess.AccessError.unreachable }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            job.done = offset
        }
        try handle.close()

        // 같은 이름이 있으면 "이름 (2)"
        let destination = Self.available(directory.appending(path: video.name))
        try fileManager.moveItem(at: part, to: destination)

        var subtitles: [String] = []
        if let siblings = try? await DirectoryLister.items(in: video.url.deletingLastPathComponent(), serverID: video.serverID) {
            let sidecars = SubtitleLoader.sidecars(for: video.url, in: siblings.filter { !$0.isDirectory }.map(\.url))
            for item in siblings where sidecars.contains(item.url) && item.size > 0 && item.size < 50 << 20 {
                guard let data = try? await FileOperations.read(item.url, range: 0..<item.size, serverID: video.serverID) else { continue }
                // 자막 이름은 받은 영상 이름에 맞춘다 (영상이 "이름 (2)" 가 되었을 때도 짝이 맞게)
                let base = (destination.lastPathComponent as NSString).deletingPathExtension
                let suffix = String(item.url.lastPathComponent.dropFirst((video.name as NSString).deletingPathExtension.count))
                let target = Self.available(directory.appending(path: base + suffix))
                if (try? data.write(to: target)) != nil, let relative = Self.relativePath(target) {
                    subtitles.append(relative)
                }
            }
        }

        guard let relative = Self.relativePath(destination), let hash = video.hash else { throw RemoteAccess.AccessError.unsupported }
        return Record(hash: hash, size: video.size, path: relative, subtitles: subtitles, remote: video.url,
                      serverID: video.serverID, title: video.displayTitle, addedAt: .now)
    }

    private static func available(_ url: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path(percentEncoded: false)) else { return url }
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var number = 2
        while true {
            let candidate = directory.appending(path: ext.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(ext)")
            if !fileManager.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
            number += 1
        }
    }

    // MARK: - 백그라운드

    /// 받는 동안 앱을 나가도 멈추지 않게: 위치를 켜 두고(설정 › 일반, iVNC 와 같은 방식), 잠깐 더 시간도 받는다
    private func keepAlive(_ on: Bool) {
        #if os(iOS)
        DownloadKeeper.shared.set(on)
        if on, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "다운로드") { [weak self] in
                guard let self else { return }
                UIApplication.shared.endBackgroundTask(self.backgroundTask)
                self.backgroundTask = .invalid
            }
        } else if !on, backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        #endif
    }
}
