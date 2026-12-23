import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 웹 탐색 주소칸 왼쪽 페이지 메뉴의 항목 (2026-12-23, 사용자: 맥과 아이폰을 같게).
/// 즐겨찾기 추가·제거 · 차단한 팝업 · 이 사이트 팝업 허용 · (아이폰·아이패드) 데스크톱 웹사이트 요청 · 공유 · 주소 복사.
/// 즐겨찾기 목록은 주소칸을 누르면 사파리처럼 펼쳐진다 (WebFavoritesGrid)
struct WebPageMenuItems: View {
    let url: URL?
    let title: String?
    let popupGuard: WebPopupGuard
    let togglePopups: () -> Void
    let openBlocked: (WebPopupGuard.Entry) -> Void
    /// 데스크톱 웹사이트 요청 (아이폰·아이패드만, 맥은 nil)
    var desktop: (isOn: Bool, toggle: () -> Void)?
    @State private var bookmarks = WebBookmarks.shared

    var body: some View {
        if let url {
            let saved = bookmarks.bookmark(for: url)
            Section {
                Button(saved == nil ? "즐겨찾기 추가" : "즐겨찾기 제거", systemImage: saved == nil ? "star" : "star.slash") {
                    if let saved { bookmarks.remove(saved.id) } else { bookmarks.add(title: title ?? "", url: url) }
                }
            }
            Section {
                let blocked = popupGuard.blocked
                Menu("차단한 팝업 \(blocked.count)개", systemImage: "rectangle.on.rectangle.slash") {
                    ForEach(blocked) { entry in
                        Button(WebPopupGuard.label(entry)) { openBlocked(entry) }
                    }
                    Divider()
                    Button("목록 삭제", systemImage: "trash") { popupGuard.clear() }
                }
                .disabled(blocked.isEmpty)
                Toggle("이 사이트 팝업 허용", systemImage: "rectangle.on.rectangle",
                       isOn: Binding(get: { WebPopupGuard.siteAllowed(url) }, set: { _ in togglePopups() }))
            }
            if let desktop {
                Section {
                    Button(desktop.isOn ? "모바일 웹사이트 요청" : "데스크톱 웹사이트 요청",
                           systemImage: desktop.isOn ? "iphone" : "desktopcomputer") { desktop.toggle() }
                }
            }
            Section {
                ShareLink(item: url, subject: Text(title ?? "")) { Label("공유", systemImage: "square.and.arrow.up") }
                Button("주소 복사", systemImage: "doc.on.doc") {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    #else
                    UIPasteboard.general.url = url
                    #endif
                }
            }
        }
    }
}
