import ActivityKit
import SwiftUI
import WidgetKit

@main
struct IRayerActivityBundle: WidgetBundle {
    var body: some Widget {
        TransferActivityWidget()
    }
}

/// 다운로드·파일 작업 진행 (2026-12-12, 사용자): 아일랜드에는 아이콘과 진행 원, 잠금 화면에는 제목·막대·남은 개수
struct TransferActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AppLogo(size: 36)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(Self.trailingText(state)).font(.headline.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.title).font(.subheadline).lineLimit(1)
                        if state.finished {
                            ProgressView(value: 1)
                        } else if let fraction = state.fraction {
                            ProgressView(value: fraction)
                        } else {
                            ProgressView(value: 0)
                        }
                    }
                }
            } compactLeading: {
                // 바뀜 (2026-12-12, 사용자): 왼쪽은 앱 아이콘
                AppLogo(size: 22)
            } compactTrailing: {
                Ring(state: state).frame(width: 20, height: 20).padding(.trailing, 1)
            } minimal: {
                Ring(state: state).frame(width: 20, height: 20)
            }
        }
    }

    static func trailingText(_ state: TransferActivityAttributes.ContentState) -> String {
        if state.finished { return "끝" }
        let percent = state.fraction.map { "\(Int($0 * 100))%" } ?? ""
        return state.remaining > 1 ? "\(percent) · \(state.remaining)개" : percent
    }
}

private struct Ring: View {
    let state: TransferActivityAttributes.ContentState

    var body: some View {
        if state.finished {
            Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.green)
        } else {
            // 바뀜 (2026-12-12, 사용자): 선이 틀 밖으로 반쯤 나가 아일랜드 가장자리에서 잘리던 것 → 선 굵기 절반만큼 안으로
            ZStack {
                Circle().inset(by: 1.5).stroke(.white.opacity(0.25), lineWidth: 3)
                Circle().inset(by: 1.5).trim(from: 0, to: state.fraction ?? 0)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

private struct LockScreenView: View {
    let state: TransferActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            AppLogo(size: 44)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(state.finished ? (state.isDownload ? "다운로드 완료" : "파일 작업 완료") : (state.isDownload ? "다운로드 중" : "파일 작업 중"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(TransferActivityWidget.trailingText(state)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(state.title).font(.headline).lineLimit(1)
                ProgressView(value: state.finished ? 1 : (state.fraction ?? 0))
            }
        }
        .foregroundStyle(.white)
    }
}

/// 앱 아이콘 (확장의 Assets 에 작게 넣은 것)
private struct AppLogo: View {
    let size: CGFloat

    var body: some View {
        Image("AppLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
    }
}
