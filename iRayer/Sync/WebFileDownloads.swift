import Foundation
import Observation
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 웹 탐색에서 바로 받는 파일 (2026-12-23, 사용자: 사파리는 받다가 앱을 나가면 멈춘다 —
/// 스트리밍 영상은 지금처럼 맥이 받고, 바로 받아지는 파일은 아이폰이 받아 이 기기에 둔다).
/// 바뀜 (2026-12-23, 사용자): 맥도 같게 — 맥은 웹 탐색 다운로드 폴더에 받고 Dock 진행률(DockProgress)·다운로드 화면에,
/// 아이폰은 다이내믹 아일랜드·잠금 화면(TransferActivity)에 진행률. (옛 이름 PhoneDownloads)
/// - WKDownload 로 받는다: 웹뷰와 같은 세션이라 로그인 쿠키·POST 로 받는 파일·페이지가 만든 파일(blob)도 그대로 받는다.
/// - 받는 곳: 아이폰·아이패드는 이 기기(파일 앱의 iRayer 폴더)/다운로드, 맥은 웹 탐색 다운로드 폴더(WebDownloadSettings). 받는 중에는 "이름.part" 에 쓰고 다 받으면 이름을 바꾼다
///   (받다 만 영상이 탐색·라이브러리에 섞이지 않게).
/// - 아이폰은 받는 동안 DownloadKeeper(위치 켜 두기, 설정 › 일반 "백그라운드 실행")로 앱을 나가도 계속한다. 끊기면 이어받기 데이터로 다시 시작.
/// - 바뀜 (2026-12-27, 사용자: 다운로드 화면과 합침): 아이폰·아이패드는 목록을 적어 두어 앱을 다시 켜도 남는다. 받는 중에 앱이 꺼진 것은 "앱 종료로 중지됨".
///   맥은 WebDownloadStatus 가 기록으로 남기고 iCloud 로 올린다.
@MainActor
@Observable
final class WebFileDownloads: NSObject, WKDownloadDelegate {
    static let shared = WebFileDownloads()

    enum State: Equatable {
        case running
        case done
        case failed(String)
        case cancelled
    }

    struct Item: Identifiable {
        var id = UUID()
        var name: String
        let source: URL?
        var state: State = .running
        var received: Int64 = 0
        /// 전체 크기 (서버가 알려 주지 않으면 0)
        var expected: Int64 = 0
        /// 다 받은 파일
        var file: URL?
        /// 이어받기 데이터 (실패했을 때)
        var resumeData: Data?
        var since = Date()
        /// 받는 중에 덧붙일 말 ("연결 끊김, 재시도 중")
        var note: String?

        var fraction: Double? { expected > 0 ? min(Double(received) / Double(expected), 1) : nil }
    }

    private(set) var items: [Item] = []
    var activeCount: Int { items.filter { $0.state == .running }.count }
    /// 새로 받기 시작했을 때 받기 목록을 띄우라는 신호 (웹 탐색 화면이 본다)
    var showRequest = 0

    @ObservationIgnored private var downloads: [UUID: WKDownload] = [:]
    @ObservationIgnored private var observations: [UUID: NSKeyValueObservation] = [:]
    /// 받는 중 파일 (.part) 과 이름 붙일 최종 파일
    @ObservationIgnored private var partFiles: [UUID: (part: URL, final: URL)] = [:]
    /// 받기를 시작한 웹뷰 (다시 받을 때 쓴다)
    @ObservationIgnored private var webViews: [UUID: WeakWebView] = [:]
    /// 끊긴 뒤 저절로 이어받기 (2026-12-27, 사용자): 이어진 실패 횟수·끊긴 자리·기다리는 일
    @ObservationIgnored private var drops: [UUID: (count: Int, at: Int64)] = [:]
    @ObservationIgnored private var waiting: [UUID: Task<Void, Never>] = [:]
    /// 이어받은 것은 처음에 들은 크기와 맞는지 확인한다 (주소가 만료되면 오류 글이 대신 올 수 있다)
    @ObservationIgnored private var fullSizes: [UUID: Int64] = [:]
    @ObservationIgnored private var resumed: Set<UUID> = []
    #if os(iOS)
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    private final class WeakWebView {
        weak var value: WKWebView?
        init(_ value: WKWebView?) { self.value = value }
    }

    /// 받는 곳: 아이폰·아이패드는 이 기기/다운로드, 맥은 웹 탐색 다운로드 폴더
    static var folder: URL {
        #if os(iOS)
        LocationStore.shared.documentsURL.appending(path: "다운로드", directoryHint: .isDirectory)
        #else
        WebDownloadSettings.shared.folder
        #endif
    }

    var activeItems: [Item] { items.filter { $0.state == .running } }

    #if os(iOS)
    // MARK: - 목록 저장 (아이폰·아이패드)

    /// 폴더 경로는 앱을 다시 설치하면 바뀌어서 파일은 이름만 적는다
    private struct Saved: Codable {
        var id: UUID
        var name: String
        var source: URL?
        var received: Int64
        var expected: Int64
        var since: Date
        /// 다 받은 파일 이름 (있으면 완료)
        var file: String?
        /// 받다 만 파일 이름
        var part: String?
        /// 실패한 까닭 (멈춤·받는 중이면 없음)
        var failure: String?
        var cancelled = false
    }

    private static let storeKey = "webFileDownloads"

    private override init() {
        super.init()
        guard let data = UserDefaults.standard.data(forKey: Self.storeKey),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        for entry in saved {
            var item = Item(id: entry.id, name: entry.name, source: entry.source, received: entry.received, expected: entry.expected, since: entry.since)
            if let file = entry.file {
                item.state = .done
                item.file = Self.folder.appending(path: file)
            } else {
                item.state = entry.cancelled ? .cancelled : .failed(entry.failure ?? "앱 종료로 중지됨")
                if let part = entry.part { partFiles[entry.id] = (Self.folder.appending(path: part), Self.folder.appending(path: entry.name)) }
            }
            items.append(item)
        }
        dropMissing()
    }

    /// 탐색·파일 앱에서 지우거나 옮긴 파일은 목록에서 뺀다
    func dropMissing() {
        let gone = items.filter { item in
            guard item.state == .done, let file = item.file else { return false }
            return !FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        }
        for item in gone { remove(item.id) }
    }
    #endif

    private func save() {
        #if os(iOS)
        let saved = items.map { item in
            var entry = Saved(id: item.id, name: item.name, source: item.source, received: item.received, expected: item.expected, since: item.since)
            switch item.state {
            case .running: break
            case .done: entry.file = item.file?.lastPathComponent
            case .failed(let message): entry.failure = message
            case .cancelled: entry.cancelled = true
            }
            if item.state != .done { entry.part = partFiles[item.id]?.part.lastPathComponent }
            return entry
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.storeKey)
        #endif
    }

    // MARK: - 시작

    /// 웹뷰가 받기로 바꾼 것을 넘겨받는다
    func adopt(_ download: WKDownload) {
        let source = download.originalRequest?.url
        var item = Item(name: source?.lastPathComponent.removingPercentEncoding ?? "다운로드", source: source)
        if item.name.isEmpty || item.name == "/" { item.name = source?.host() ?? "다운로드" }
        items.insert(item, at: 0)
        webViews[item.id] = WeakWebView(download.webView)
        attach(download, to: item.id)
        showRequest += 1
        updateKeepAlive()
        save()
    }

    private func attach(_ download: WKDownload, to id: UUID) {
        download.delegate = self
        downloads[id] = download
        observations[id] = download.progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self] progress, _ in
            let done = progress.completedUnitCount
            let total = progress.totalUnitCount
            Task { @MainActor [weak self] in
                self?.update(id) {
                    $0.received = done
                    if total > 0 { $0.expected = total }
                    if done > 0 { $0.note = nil }
                }
            }
        }
    }

    // MARK: - WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let id = id(of: download) else { return completionHandler(nil) }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let name = Self.cleanName(suggestedFilename)
        let final = Self.available(Self.folder.appending(path: name))
        let part = Self.available(Self.folder.appending(path: final.lastPathComponent + ".part"))
        partFiles[id] = (part, final)
        fullSizes[id] = response.expectedContentLength
        update(id) {
            $0.name = final.lastPathComponent
            if response.expectedContentLength > 0 { $0.expected = response.expectedContentLength }
        }
        save()
        completionHandler(part)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = id(of: download) else { return }
        var file: URL?
        if resumed.contains(id), let full = fullSizes[id], full > 0, let part = partFiles[id]?.part,
           let size = (try? FileManager.default.attributesOfItem(atPath: part.path(percentEncoded: false)))?[.size] as? Int64, size != full {
            return finish(id) {
                $0.resumeData = nil
                $0.state = .failed("이어받지 못했습니다. 다시 누르면 처음부터 다운로드합니다.")
            }
        }
        if let paths = partFiles[id] {
            // 받는 사이에 같은 이름이 생겼을 수 있어 다시 고른다
            let final = Self.available(paths.final)
            do {
                try FileManager.default.moveItem(at: paths.part, to: final)
                file = final
            } catch {
                file = paths.part
            }
        }
        finish(id) {
            $0.state = .done
            $0.file = file
            if let file { $0.name = file.lastPathComponent }
            if $0.expected > 0 { $0.received = $0.expected }
        }
        #if os(iOS)
        DeviceBackup.refresh()
        #endif
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let id = id(of: download) else { return }
        let cancelled = (error as NSError).code == NSURLErrorCancelled
        keep(resumeData, for: id)
        guard let item = items.first(where: { $0.id == id }) else { return }
        let dropped = item.state == .running && Self.isConnectionLoss(error)
        if dropped, item.resumeData != nil, waitAndResume(id, received: item.received) { return }
        finish(id) {
            guard $0.state != .cancelled else { return }
            // 받던 중에 끊겼는데 이어받기 데이터가 없으면 서버가 이어받기를 지원하지 않는 것이다
            let reason = dropped && $0.resumeData == nil && $0.received > 0
                ? "연결 끊김. 이 사이트는 이어받기를 지원하지 않습니다. 다시 누르면 처음부터 다운로드합니다." : error.localizedDescription
            $0.state = cancelled ? .cancelled : .failed(reason)
            // 이어받기를 서버가 받아 주지 않았으면 다음에는 처음부터
            if !cancelled, !dropped, resumed.contains(id) { $0.resumeData = nil }
        }
    }

    // MARK: - 끊기면 저절로 이어받기

    /// 잠깐 끊긴 것 (주소가 틀렸거나 저장 공간이 없는 것 등은 다시 해도 같다)
    private static func isConnectionLoss(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return error.domain == NSPOSIXErrorDomain }
        return [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed,
                NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorSecureConnectionFailed].contains(error.code)
    }

    /// 이어받기 데이터는 처음 것을 계속 쓴다. 이어받던 것이 또 끊길 때 주는 데이터에는 앞 요청의 Range 가 남아 있어,
    /// 시스템이 거기에 파일 크기를 또 더해 엉뚱한 자리부터 달라고 한다. 처음 것은 늘 지금 파일 끝부터 받는다 (2026-12-27 시험으로 확인)
    private func keep(_ data: Data?, for id: UUID) {
        update(id) { $0.resumeData = $0.resumeData ?? data }
    }

    /// 조금 기다렸다 이어받는다 (2·4·8·16·30초…). 조금도 못 받고 8번 이어서 끊기면 그만두고 false
    private func waitAndResume(_ id: UUID, received: Int64) -> Bool {
        let last = drops[id]
        let count = last.map { received > $0.at ? 1 : $0.count + 1 } ?? 1
        guard count <= 8, webView(for: id) != nil else { return false }
        drops[id] = (count, max(received, last?.at ?? 0))
        downloads[id] = nil
        observations[id] = nil
        update(id) { $0.note = "연결 끊김, 재시도 중" }
        save()
        waiting[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(30, 1 << count)))
            guard !Task.isCancelled, let self else { return }
            waiting[id] = nil
            begin(id)
        }
        return true
    }

    /// 받기를 시작한 웹뷰. 아이폰은 앱을 다시 켜면 없으므로 하나뿐인 웹뷰로
    private func webView(for id: UUID) -> WKWebView? {
        #if os(iOS)
        webViews[id]?.value ?? PhoneBrowser.shared.webView
        #else
        webViews[id]?.value
        #endif
    }

    /// 이어받기 데이터가 있으면 이어서, 없으면 처음부터
    private func begin(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), item.state == .running else { return }
        guard let webView = webView(for: id) else {
            return finish(id) { $0.state = .failed("다운로드를 시작한 탭이 닫혔습니다.") }
        }
        let attach: @MainActor (WKDownload) -> Void = { [weak self] download in
            guard let self else { return }
            // 시작되는 사이에 멈췄거나 목록에서 뺐으면 받지 않는다
            guard items.contains(where: { $0.id == id && $0.state == .running }) else { return download.cancel { _ in } }
            self.attach(download, to: id)
        }
        if let data = item.resumeData {
            resumed.insert(id)
            webView.resumeDownload(fromResumeData: data) { download in Task { @MainActor in attach(download) } }
        } else if let source = item.source {
            resumed.remove(id)
            webView.startDownload(using: URLRequest(url: source)) { download in Task { @MainActor in attach(download) } }
        }
    }

    /// 서버가 다른 곳으로 보내면 따라간다
    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(.allow)
    }

    // MARK: - 사용자 동작

    func cancel(_ id: UUID) {
        // 다시 이어받으려고 기다리는 중
        if let task = waiting.removeValue(forKey: id) {
            task.cancel()
            return finish(id) { $0.state = .cancelled }
        }
        guard let download = downloads[id] else { return }
        update(id) { $0.state = .cancelled }
        download.cancel { [weak self] data in
            Task { @MainActor in self?.keep(data, for: id) }
        }
    }

    /// 실패·취소한 것을 다시: 이어받기 데이터가 있으면 이어서, 없으면 처음부터 (받기를 시작한 웹뷰로)
    func retry(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard webView(for: id) != nil else { return }
        drops[id] = nil
        if item.resumeData == nil {
            guard item.source != nil else { return }
            // 처음부터 받으니 받다 만 파일은 지운다 (전에는 .part 가 폴더에 남았다)
            if let part = partFiles.removeValue(forKey: id)?.part { try? FileManager.default.removeItem(at: part) }
            update(id) { $0.received = 0 }
        }
        update(id) { $0.state = .running }
        updateKeepAlive()
        begin(id)
    }

    /// 목록에서 뺀다 (받은 파일은 남는다. 받다 만 .part 는 지운다)
    func remove(_ id: UUID) { remove(id, publish: true) }

    /// publish: 맥이 iCloud 목록에서도 뺄지 (다른 기기에서 지운 것을 받은 때는 이미 빠져 있다)
    private func remove(_ id: UUID, publish: Bool) {
        if let paths = partFiles[id], items.first(where: { $0.id == id })?.state != .done {
            try? FileManager.default.removeItem(at: paths.part)
        }
        if items.first(where: { $0.id == id })?.state == .running { cancel(id) }
        cleanUp(id)
        webViews[id] = nil
        items.removeAll { $0.id == id }
        updateKeepAlive()
        save()
        #if os(macOS)
        if publish { WebDownloadStatus.shared.forget(id) }
        #endif
    }

    /// 다 받았거나 멈춘 것을 목록에서 뺀다 (받은 파일은 남는다)
    func clearFinished() {
        for item in items where item.state != .running { remove(item.id) }
    }

    #if os(macOS)
    /// 다른 기기에서 목록을 지웠을 때 (받는 중이면 둔다)
    func removeFinished(id: UUID) {
        guard let item = items.first(where: { $0.id == id }), item.state != .running else { return }
        remove(id, publish: false)
    }
    #endif

    // MARK: - 안쪽

    private func id(of download: WKDownload) -> UUID? {
        downloads.first { $0.value === download }?.key
    }

    private func update(_ id: UUID, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    private func finish(_ id: UUID, _ change: (inout Item) -> Void) {
        update(id, change)
        update(id) { $0.note = nil }
        downloads[id] = nil
        observations[id] = nil
        updateKeepAlive()
        save()
    }

    private func cleanUp(_ id: UUID) {
        downloads[id] = nil
        observations[id] = nil
        partFiles[id] = nil
        waiting.removeValue(forKey: id)?.cancel()
        drops[id] = nil
        fullSizes[id] = nil
        resumed.remove(id)
    }

    /// 받는 동안 앱을 나가도 멈추지 않게 (NAS 다운로드와 같은 스위치), 다이내믹 아일랜드에 진행률. 맥은 할 일 없음 (Dock 은 DockProgress 가 본다)
    private func updateKeepAlive() {
        #if os(iOS)
        let on = activeCount > 0
        if on { TransferActivity.shared.poke() }
        DownloadKeeper.shared.set(on, for: "web")
        if on, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "웹 다운로드") { [weak self] in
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

    /// 파일 이름에 못 쓰는 글자를 바꾼다
    private static func cleanName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "다운로드" : FileName.shortened(cleaned)
    }

    /// 같은 이름이 있으면 "이름 (2).확장자"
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
}

/// 웹에서 받는 파일 한 줄 (맥·아이폰): 이름 · 진행 · 상태, 오른쪽에 멈춤 / 다시, 맥은 다 받으면 Finder 에서 보기
struct WebFileDownloadRow: View {
    let item: WebFileDownloads.Item

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.state == .done ? "checkmark.circle" : "doc")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(text: item.name)
                if item.state == .running {
                    if let fraction = item.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                }
                Text(status)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
            }
            switch item.state {
            case .running:
                Button("멈춤", systemImage: "xmark.circle.fill") { WebFileDownloads.shared.cancel(item.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.title3)
            case .failed, .cancelled:
                Button("다시", systemImage: "arrow.clockwise.circle.fill") { WebFileDownloads.shared.retry(item.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title3)
            case .done:
                #if os(macOS)
                if let file = item.file {
                    Button("Finder 에서 보기", systemImage: "magnifyingglass.circle.fill") {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title3)
                    .help("Finder 에서 보기")
                }
                #endif
            }
        }
        .padding(.vertical, 2)
    }

    private var isFailed: Bool {
        if case .failed = item.state { return true }
        return false
    }

    private var status: String {
        let size = ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file)
        switch item.state {
        case .running:
            if let note = item.note { return "\(size) · \(note)" }
            if item.expected > 0 {
                return "\(size) / \(ByteCountFormatter.string(fromByteCount: item.expected, countStyle: .file))"
            }
            return size
        case .done: return "완료 · \(size)"
        case .failed(let message): return "실패: \(message)" + (item.resumeData != nil ? " (다시 누르면 이어 받습니다)" : "")
        case .cancelled: return "멈춤 · \(size)" + (item.resumeData != nil ? " (다시 누르면 이어 받습니다)" : "")
        }
    }
}

