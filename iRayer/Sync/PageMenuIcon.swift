import SwiftUI

/// 웹 탐색 주소칸 왼쪽의 페이지 메뉴 아이콘 (2026-12-23, 사용자: 아이폰 사파리와 같은 모양으로).
/// 사파리 것은 공개 SF Symbol 에 없어(line.3.horizontal 은 세 줄 길이가 같다) 같은 비율로 그린다:
/// 왼쪽 정렬 세 줄, 위 두 줄은 같은 길이, 맨 아래 줄은 2/3. 줄 두께 : 줄 사이(중심) : 길이 = 1 : 3.3 : 10 (사파리 화면을 재어 맞춤)
/// 메뉴 단추는 직접 그린 뷰를 흐린 색으로 칠해서, 템플릿 이미지로 만들어 시스템 아이콘처럼 쓴다 (다른 단추와 같은 색·눌림 표시)
enum PageMenuIcon {
    /// width: 아이콘 폭, thickness: 줄 두께 (pt). 바뀜 (2026-12-23, 사용자: 아이콘이 연하다) — 폭의 1/9 이던 줄을 굵게
    @MainActor
    static func image(width: CGFloat, thickness: CGFloat) -> Image {
        let key = "\(width)-\(thickness)"
        if let cached = cache[key] { return cached }
        let renderer = ImageRenderer(content: shape(width: width, thickness: thickness))
        renderer.scale = 3
        #if os(macOS)
        guard let nsImage = renderer.nsImage else { return Image(systemName: "line.3.horizontal") }
        nsImage.isTemplate = true
        let image = Image(nsImage: nsImage)
        #else
        guard let uiImage = renderer.uiImage?.withRenderingMode(.alwaysTemplate) else { return Image(systemName: "line.3.horizontal") }
        let image = Image(uiImage: uiImage)
        #endif
        cache[key] = image
        return image
    }

    @MainActor private static var cache: [String: Image] = [:]

    private static func shape(width: CGFloat, thickness: CGFloat) -> some View {
        let gap = width / 3 - thickness
        return VStack(alignment: .leading, spacing: gap) {
            Capsule().frame(width: width, height: thickness)
            Capsule().frame(width: width, height: thickness)
            Capsule().frame(width: width * 2 / 3, height: thickness)
        }
        .frame(width: width, alignment: .leading)
        .foregroundStyle(.black)
    }
}
