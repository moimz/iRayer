import SwiftUI

/// 라이브러리 파일의 다운로드 단추 (2026-12-12, 사용자): 다운로드 → 진행 원(누르면 그만두기) → 다운로드됨(누르면 삭제 확인)
struct DownloadButton: View {
    let video: VideoFile
    /// 받을 폴더 이름 (작품 제목)
    let folderName: String
    var size: CGFloat = 22

    @State private var downloads = Downloads.shared
    @State private var confirmingDelete = false

    var body: some View {
        let status = downloads.status(of: video)
        Button {
            switch status {
            case .none, .failed: downloads.download(video, folderName: folderName)
            case .queued, .downloading: downloads.cancel(video)
            case .done: confirmingDelete = true
            }
        } label: {
            icon(status)
                .frame(width: size, height: size)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(Self.title(status))
        .accessibilityLabel(Self.title(status))
        .disabled(video.hash == nil)
        .confirmationDialog("받은 영상을 지울까요?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("다운로드 삭제", role: .destructive) { downloads.remove(video) }
        } message: {
            Text("서버의 원래 파일은 그대로입니다.")
        }
    }

    @ViewBuilder
    private func icon(_ status: Downloads.Status) -> some View {
        switch status {
        case .none:
            Image(systemName: "arrow.down.circle").resizable().scaledToFit().foregroundStyle(.tint)
        case .queued:
            ZStack {
                Circle().stroke(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                Image(systemName: "stop.fill").resizable().scaledToFit().padding(size * 0.32).foregroundStyle(.secondary)
            }
        case .downloading(let fraction):
            ZStack {
                Circle().stroke(.secondary.opacity(0.3), lineWidth: 2)
                if let fraction {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.2), value: fraction)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Image(systemName: "stop.fill").resizable().scaledToFit().padding(size * 0.32).foregroundStyle(.tint)
            }
        case .failed:
            Image(systemName: "exclamationmark.arrow.circlepath").resizable().scaledToFit().foregroundStyle(.orange)
        case .done:
            Image(systemName: "checkmark.circle.fill").resizable().scaledToFit().foregroundStyle(.green)
        }
    }

    static func title(_ status: Downloads.Status) -> String {
        switch status {
        case .none: "다운로드"
        case .queued: "다운로드 대기 중 (누르면 그만두기)"
        case .downloading(let fraction): fraction.map { "다운로드 중 \(Int($0 * 100))% (누르면 그만두기)" } ?? "다운로드 중 (누르면 그만두기)"
        case .failed(let message): "다운로드 실패: \(message) (누르면 다시)"
        case .done: "다운로드됨"
        }
    }
}
