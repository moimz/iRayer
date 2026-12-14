import SwiftUI

/// 작품 포스터 카드: 작품만 넘기면 연도·재생 시간·화질·편수를 스스로 구한다.
/// 라이브러리 목록·홈·검색·장르/컬렉션/인물·작품 화면 아래 줄이 같은 모양이 되게 (2026-12-14 사용자: 라이브러리 목록에만 시간이 보임)
/// 시리즈는 편수를 포스터 안 뱃지로 (폰에서 "연도 · 편수 · 시간" 이 줄바꿈돼서, 2026-12-14 사용자)
struct ItemPosterCard: View {
    let item: LibraryData.ItemSummary
    /// 연도 줄 끝 아이콘. 없으면 Apple TV 구입작 표시만
    var badges: [String]?
    @State private var index = ItemFileIndex.shared

    var body: some View {
        let keys = index.fileKeys(for: item)
        let subtitle = [item.year.map(String.init), FileInfoStore.totalDuration(keys).map(LibraryItemsView.totalTimeText)]
            .compactMap { $0 }.joined(separator: " · ")
        LibraryPosterCard(title: item.title, subtitle: subtitle, poster: item.poster,
                          badges: badges ?? (item.appleTV ? ["appletv.fill"] : []),
                          quality: item.isSeries ? nil : FileInfoStore.bestQuality(keys),
                          episodes: item.isSeries && item.files > 0 ? item.files : nil)
    }
}

/// 작품마다 파일 정보 키 (모든 라이브러리). 훑기가 끝나 작품·파일이 바뀌면 다시 읽는다
@Observable
final class ItemFileIndex {
    static let shared = ItemFileIndex()

    @ObservationIgnored private var files: [String: [(libraryID: String, key: String?, size: Int64)]] = [:]
    @ObservationIgnored private var loadedRevision = -1

    /// 작품의 파일 정보 키 (작품이 든 라이브러리를 알면 그 라이브러리 것만). 키가 없는 파일은 nil 로 남겨 "모름" 으로 센다
    func fileKeys(for item: LibraryData.ItemSummary) -> [String?] {
        let revision = LibraryScanner.shared.revision
        if revision != loadedRevision {
            files = LibraryData.allItemFiles()
            loadedRevision = revision
        }
        let all = files[item.key] ?? []
        let inLibrary = all.filter { $0.libraryID == item.libraryID }
        return (inLibrary.isEmpty ? all : inLibrary).map(\.key)
    }
}

extension FileInfoStore {
    /// 파일들의 재생 시간 합 (모든 파일의 길이를 알 때만)
    static func totalDuration(_ keys: [String?]) -> Double? {
        let durations = keys.map { key in key.flatMap { shared.info(for: $0)?.duration } ?? 0 }
        guard !durations.isEmpty, durations.allSatisfy({ $0 > 0 }) else { return nil }
        return durations.reduce(0, +)
    }

    /// 파일들 중 가장 좋은 화질
    static func bestQuality(_ keys: [String?]) -> FileInfo.Quality? {
        keys.compactMap { key in key.flatMap { shared.info(for: $0)?.quality } }.max()
    }
}
