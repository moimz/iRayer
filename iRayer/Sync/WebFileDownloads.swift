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
/// - 목록은 앱이 켜져 있는 동안만 (받은 파일은 이 기기 폴더에 남는다).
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
        let id = UUID()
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
        let since = Date()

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
    }

    private func attach(_ download: WKDownload, to id: UUID) {
        download.delegate = self
        downloads[id] = download
        observations[id] = download.progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self] progress, _ in
            let done = progress.completedUnitCount
            let total = progress.totalUnitCount
            Task { @MainActor in self?.update(id) { $0.received = done; if total > 0 { $0.expected = total } } }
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
        update(id) {
            $0.name = final.lastPathComponent
            if response.expectedContentLength > 0 { $0.expected = response.expectedContentLength }
        }
        completionHandler(part)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = id(of: download) else { return }
        var file: URL?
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
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let id = id(of: download) else { return }
        let cancelled = (error as NSError).code == NSURLErrorCancelled
        finish(id) {
            if let resumeData { $0.resumeData = resumeData }
            if $0.state != .cancelled { $0.state = cancelled ? .cancelled : .failed(error.localizedDescription) }
        }
    }

    /// 서버가 다른 곳으로 보내면 따라간다
    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(.allow)
    }

    // MARK: - 사용자 동작

    func cancel(_ id: UUID) {
        guard let download = downloads[id] else { return }
        update(id) { $0.state = .cancelled }
        download.cancel { [weak self] data in
            Task { @MainActor in self?.update(id) { $0.resumeData = data } }
        }
    }

    /// 실패·취소한 것을 다시: 이어받기 데이터가 있으면 이어서, 없으면 처음부터 (받기를 시작한 웹뷰로)
    func retry(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), let webView = webViews[id]?.value else { return }
        update(id) { $0.state = .running }
        updateKeepAlive()
        if let data = item.resumeData {
            webView.resumeDownload(fromResumeData: data) { [weak self] download in
                Task { @MainActor in self?.attach(download, to: id) }
            }
        } else if let source = item.source {
            webView.startDownload(using: URLRequest(url: source)) { [weak self] download in
                Task { @MainActor in self?.attach(download, to: id) }
            }
        }
    }

    /// 목록에서 뺀다 (받은 파일은 남는다. 받다 만 .part 는 지운다)
    func remove(_ id: UUID) {
        if let paths = partFiles[id], items.first(where: { $0.id == id })?.state != .done {
            try? FileManager.default.removeItem(at: paths.part)
        }
        if items.first(where: { $0.id == id })?.state == .running { cancel(id) }
        cleanUp(id)
        webViews[id] = nil
        items.removeAll { $0.id == id }
        updateKeepAlive()
    }

    /// 다 받았거나 멈춘 것을 목록에서 뺀다 (받은 파일은 남는다)
    func clearFinished() {
        for item in items where item.state != .running { remove(item.id) }
    }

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
        downloads[id] = nil
        observations[id] = nil
        updateKeepAlive()
    }

    private func cleanUp(_ id: UUID) {
        downloads[id] = nil
        observations[id] = nil
        partFiles[id] = nil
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
        return cleaned.isEmpty ? "다운로드" : cleaned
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

