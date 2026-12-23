#if os(iOS)
import ActivityKit
import Foundation

/// 다운로드·파일 작업 진행을 라이브 액티비티(다이내믹 아일랜드·잠금 화면)로 보인다 (2026-12-12, 사용자).
/// 작업이 생기면 poke() → 1초마다 진행을 보고 바뀌었을 때만 갱신 → 모두 끝나면 "끝" 을 잠깐 보이고 닫는다.
/// 그리는 쪽은 확장 iRayerActivity (TransferActivityWidget).
final class TransferActivity {
    static let shared = TransferActivity()

    private var activity: Activity<TransferActivityAttributes>?
    private var loop: Task<Void, Never>?
    private var last: TransferActivityAttributes.ContentState?
    /// 이번에 끝난 것이 다운로드였는지 (끝 화면 아이콘)
    private var lastWasDownload = true

    /// 작업이 생겼다: 보고 있지 않으면 보기 시작
    func poke() {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                guard let state = current() else { break }
                await show(state)
                try? await Task.sleep(for: .seconds(1))
            }
            await finish()
            loop = nil
        }
    }

    /// 지금 진행: 다운로드를 먼저, 없으면 파일 작업
    private func current() -> TransferActivityAttributes.ContentState? {
        let downloads = Downloads.shared
        let jobs = downloads.jobs.filter { $0.failure == nil }
        // 파일 작업은 서버와 주고받는 것만 (로컬 작업은 거의 즉시 끝난다, 2026-12-12 사용자)
        let transfers = TransferCenter.shared.tasks.filter { $0.isRunning && $0.usesNetwork }
        // 바뀜 (2026-12-23, 사용자): 웹 탐색에서 바로 받는 파일도 (WebFileDownloads)
        let webFiles = WebFileDownloads.shared.activeItems
        let remaining = jobs.count + transfers.count + webFiles.count
        guard remaining > 0 else { return nil }
        if let job = downloads.running ?? jobs.first {
            lastWasDownload = true
            // 퍼센트를 1% 단위로 (갱신을 줄인다)
            return .init(title: job.video.title, fraction: job.fraction.map { ($0 * 100).rounded(.down) / 100 },
                         remaining: remaining, isDownload: true, finished: false)
        }
        if let file = webFiles.last {
            lastWasDownload = true
            return .init(title: file.name, fraction: file.fraction.map { ($0 * 100).rounded(.down) / 100 },
                         remaining: remaining, isDownload: true, finished: false)
        }
        // 먼저 넣은 것부터 하므로 목록의 끝이 지금 하는 것
        guard let task = transfers.last else { return nil }
        lastWasDownload = false
        return .init(title: task.current.isEmpty ? task.title : task.current,
                     fraction: task.fraction.map { ($0 * 100).rounded(.down) / 100 },
                     remaining: remaining, isDownload: false, finished: false)
    }

    private func show(_ state: TransferActivityAttributes.ContentState) async {
        guard state != last else { return }
        last = state
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity, activity.activityState == .active {
            await activity.update(content)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            // 앱이 앞에 있을 때만 시작할 수 있다 (단추를 누른 직후라 괜찮다)
            activity = try? Activity.request(attributes: TransferActivityAttributes(), content: content)
        }
    }

    private func finish() async {
        guard let activity else { return }
        let state = TransferActivityAttributes.ContentState(title: last?.title ?? "", fraction: 1, remaining: 0,
                                                            isDownload: lastWasDownload, finished: true)
        await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now + 4))
        self.activity = nil
        last = nil
    }
}
#endif
