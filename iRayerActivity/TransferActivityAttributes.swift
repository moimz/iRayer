#if os(iOS)
import ActivityKit

/// 다운로드·파일 작업 진행을 다이내믹 아일랜드·잠금 화면에 보이는 라이브 액티비티 (2026-12-12, 사용자).
/// 앱(iRayer)과 확장(iRayerActivity)이 같이 쓴다 — 앱에는 프로젝트의 폴더 예외로 들어간다.
struct TransferActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 지금 하는 것 (받는 영상 제목, 복사하는 파일 이름)
        var title: String
        /// 지금 것의 진행률 (모르면 nil)
        var fraction: Double?
        /// 남은 작업 수 (지금 것 포함)
        var remaining: Int
        /// 다운로드면 true, 파일 작업(복사·이동·삭제·압축 풀기)이면 false
        var isDownload: Bool
        /// 모두 끝남 (잠깐 보이고 사라진다)
        var finished: Bool
    }
}
#endif
