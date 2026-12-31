import Foundation

/// 파일 이름 길이 맞추기 (2026-12-27, 사용자: 제목이 긴 페이지의 영상이 받기 시작도 못 하고 실패했다).
/// 맥·아이폰(APFS)은 자모를 나눈 UTF-16 으로 255 (재 봄: 가 127자, 닭 85자), NAS(ext4 등)는 보통 UTF-8 로 255바이트까지다.
/// 옮겨도 되게 둘 다 넘지 않도록, 뒤에 붙는 것(" 2", ".irayer", ".part")의 자리를 남기고 줄인다
nonisolated enum FileName {
    static let limit = 230

    /// 확장자는 그대로 두고 앞부분만 줄인다
    static func shortened(_ name: String) -> String {
        guard length(name) > limit else { return name }
        let ext = (name as NSString).pathExtension
        // 제목 안의 마침표 뒤가 길게 잡힌 것은 확장자가 아니다
        guard !ext.isEmpty, length(ext) <= 10 else { return cut(name, to: limit) }
        return cut((name as NSString).deletingPathExtension, to: limit - length(ext) - 1) + "." + ext
    }

    /// 글자 중간이 잘리지 않게 앞에서부터 담는다
    private static func cut(_ text: String, to limit: Int) -> String {
        var used = 0
        let kept = text.prefix { character in
            used += length(String(character))
            return used <= limit
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }

    /// 두 한도 중 더 많이 차지하는 쪽
    private static func length(_ text: String) -> Int {
        max(text.precomposedStringWithCanonicalMapping.utf8.count, text.decomposedStringWithCanonicalMapping.utf16.count)
    }
}
