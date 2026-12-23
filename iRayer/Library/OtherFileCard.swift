import SwiftUI
import UniformTypeIdentifiers

/// 그 밖의 파일 카드 (2026-12-23, 사용자: 이 기기 폴더는 모든 파일이 보이게). 누르면 미리보기(Quick Look), 꾹 누르면 파일 메뉴(삭제 등)
struct OtherFileCover: View {
    let url: URL

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: Self.symbol(for: url))
                        .font(.system(size: 30))
                    if !url.pathExtension.isEmpty {
                        Text(url.pathExtension.uppercased())
                            .font(.caption2.weight(.semibold))
                    }
                }
                .foregroundStyle(.secondary)
            }
    }

    /// 형식에 맞는 그림 (모르면 문서)
    static func symbol(for url: URL) -> String {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audio) { return "music.note" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return "doc.text" }
        return "doc"
    }
}

/// 썸네일형 폴더의 그 밖의 파일 카드 (16:9) — TextCard 와 같은 모양
struct OtherFileCard: View {
    let file: VideoFile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { OtherFileCover(url: file.url) }
                .clipShape(.rect(cornerRadius: 8))
                .returnHighlightBorder(cornerRadius: 8)
            MarqueeText(text: file.name)
                .cardTitleFont()
            Text(file.size.fileSizeText)
                .cardSubtitleFont()
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}
