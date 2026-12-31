import ImageIO
import SwiftUI
#if os(macOS)
import AppKit
typealias SiteIconImage = NSImage
#else
import UIKit
typealias SiteIconImage = UIImage
#endif

/// 주소칸을 누르면 펼쳐지는 즐겨찾기 (2026-12-23, 사용자: 맥은 맥 사파리처럼, 아이폰은 아이폰 사파리처럼).
/// 제목 "즐겨찾기" + 둥근 사각 아이콘(사이트 아이콘, 없으면 글자 타일) + 이름 격자. 꾹 누르면(맥은 오른쪽 클릭) 제거
struct WebFavoritesGrid: View {
    /// 아이콘 한 변 (맥 72, 아이폰 60)
    var tile: CGFloat
    let onOpen: (String) -> Void
    @State private var bookmarks = WebBookmarks.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("즐겨찾기")
                .font(.title2.bold())
            if bookmarks.items.isEmpty {
                Text("페이지 메뉴(≡)에서 즐겨찾기를 추가하면 여기에 표시됩니다.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tile + 12, maximum: tile + 28), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 18) {
                    ForEach(bookmarks.items) { item in
                        Button { onOpen(item.url) } label: {
                            VStack(spacing: 6) {
                                SiteIconTile(urlString: item.url, title: item.title, size: tile)
                                Text(item.title.isEmpty ? (URL(string: item.url)?.host() ?? item.url) : item.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .frame(maxWidth: tile + 12)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(item.url)
                        .contextMenu {
                            Button("즐겨찾기 수정", systemImage: "pencil") { bookmarks.editing = item }
                            Button("즐겨찾기 제거", systemImage: "star.slash", role: .destructive) { bookmarks.remove(item.id) }
                        }
                    }
                }
            }
        }
    }
}

/// 즐겨찾기 수정 창: 이름·주소 (2026-12-27, 사용자).
/// 격자가 아니라 웹 탐색 화면에 붙인다 — 창이 뜨면 주소칸이 초점을 잃어 격자가 사라지고, 격자에 붙인 창도 같이 닫힌다
struct BookmarkEditor: ViewModifier {
    @State private var bookmarks = WebBookmarks.shared
    @State private var title = ""
    @State private var url = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: bookmarks.editing?.id) {
                guard let item = bookmarks.editing else { return }
                title = item.title
                url = item.url
            }
            .alert("즐겨찾기 수정", isPresented: Binding(
                get: { bookmarks.editing != nil },
                set: { if !$0 { bookmarks.editing = nil } }
            ), presenting: bookmarks.editing) { item in
                TextField("이름", text: $title)
                TextField("주소", text: $url)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("취소", role: .cancel) {}
                Button("저장") { bookmarks.update(item.id, title: title, url: url) }
                    .disabled(WebBookmarks.address(from: url) == nil)
            }
    }
}

/// 둥근 사각 사이트 아이콘. 사이트의 큰 아이콘(apple-touch-icon 등)이 있으면 그것, 없으면 첫 글자 타일 (사파리처럼)
struct SiteIconTile: View {
    let urlString: String
    let title: String
    let size: CGFloat
    @State private var icons = SiteIcons.shared

    private var host: String { URL(string: urlString)?.host()?.lowercased() ?? urlString }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        Group {
            if let image = icons.image(for: host) {
                #if os(macOS)
                Image(nsImage: image).resizable().interpolation(.high)
                #else
                Image(uiImage: image).resizable().interpolation(.high)
                #endif
            } else {
                (icons.color(for: host) ?? Self.color(for: host))
                    .overlay {
                        Text(letter)
                            .font(.system(size: size * 0.46, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
        .task(id: host) { await icons.load(host: host, page: URL(string: urlString)) }
    }

    /// 이름의 첫 글자 (없으면 사이트 이름 첫 글자)
    private var letter: String {
        let base = title.trimmingCharacters(in: .whitespaces).isEmpty ? host.replacingOccurrences(of: "www.", with: "") : title
        return base.first.map { String($0).uppercased() } ?? "?"
    }

    /// 사이트마다 늘 같은 색
    static func color(for host: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .red, .orange, .teal, .green, .cyan, .brown]
        let sum = host.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[sum % palette.count]
    }
}

/// 사이트 아이콘 가져오기·보관 (Caches/SiteIcons). 즐겨찾기 사이트에 직접 묻는다 (다른 아이콘 서비스에 사이트 이름을 보내지 않는다).
/// 순서: 첫 페이지 HTML 의 `<link rel="apple-touch-icon">`·큰 `rel="icon"` → /apple-touch-icon.png → /favicon.ico.
/// 96px 보다 작으면 그림은 쓰지 않고 글자 타일 — 그 작은 아이콘의 대표색으로 칠한다 (사파리처럼).
/// 못 찾은 사이트는 7일 동안 다시 묻지 않는다
@MainActor
@Observable
final class SiteIcons {
    static let shared = SiteIcons()

    private var images: [String: SiteIconImage] = [:]
    /// 큰 아이콘이 없는 사이트의 글자 타일 색 (작은 아이콘의 대표색, 사파리처럼)
    private var colors: [String: Color] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private let folder = URL.cachesDirectory.appending(path: "SiteIcons", directoryHint: .isDirectory)

    func image(for host: String) -> SiteIconImage? { images[host] }
    func color(for host: String) -> Color? { colors[host] }

    func load(host: String, page: URL?) async {
        guard images[host] == nil, !loading.contains(host), !host.isEmpty else { return }
        let file = folder.appending(path: host + ".png")
        let none = folder.appending(path: host + ".none")
        if let data = try? Data(contentsOf: file), let image = SiteIconImage(data: data) {
            images[host] = image
            return
        }
        if let date = (try? none.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           Date.now.timeIntervalSince(date) < 7 * 86_400 {
            if let hex = try? String(contentsOf: none, encoding: .utf8), let color = Self.color(hex: hex) { colors[host] = color }
            return
        }
        loading.insert(host)
        defer { loading.remove(host) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let found = await Self.fetch(host: host, page: page)
        if let data = found.icon, let image = SiteIconImage(data: data) {
            try? data.write(to: file)
            images[host] = image
        } else {
            // 큰 아이콘이 없으면 작은 아이콘의 대표색을 적어 둔다 (없으면 빈 파일 → 이름으로 정한 색)
            try? (found.color ?? "").write(to: none, atomically: true, encoding: .utf8)
            if let hex = found.color, let color = Self.color(hex: hex) { colors[host] = color }
        }
    }

    /// 큰 아이콘(96px 이상), 없으면 작은 아이콘의 대표색 (#rrggbb)
    nonisolated private static func fetch(host: String, page: URL?) async -> (icon: Data?, color: String?) {
        let base = URL(string: "https://\(host)/")!
        var candidates: [URL] = []
        if let html = await get(page ?? base, limit: 3_000_000).flatMap({ String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) }) {
            candidates += links(in: html, base: page ?? base)
        }
        candidates.append(base.appending(path: "apple-touch-icon.png"))
        candidates.append(base.appending(path: "favicon.ico"))
        var small: Data?
        for url in candidates {
            guard let data = await get(url, limit: 2_000_000), let size = pixelSize(data) else { continue }
            if size >= 96 { return (data, nil) }
            if small == nil { small = data }
        }
        return (nil, small.flatMap(dominantColor))
    }

    /// 그림의 대표색: 투명·흰색·검은색에 가까운 화소를 빼고 평균 (#rrggbb)
    nonisolated private static func dominantColor(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0, let image = CGImageSourceCreateImageAtIndex(source, count - 1, nil) else { return nil }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        // 여러 색 아이콘(구글 G 등)을 평균하면 탁해져서, 비슷한 색끼리 모아 가장 많은 무리의 평균을 쓴다
        var buckets: [Int: (r: Int, g: Int, b: Int, n: Int)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a > 200 else { continue }
            let pr = Int(pixels[i]), pg = Int(pixels[i + 1]), pb = Int(pixels[i + 2])
            let high = max(pr, pg, pb), low = min(pr, pg, pb)
            guard high - low > 40 else { continue }   // 회색·흰색·검은색 빼기
            let key = (pr >> 6) << 4 | (pg >> 6) << 2 | (pb >> 6)
            var bucket = buckets[key] ?? (0, 0, 0, 0)
            bucket.r += pr; bucket.g += pg; bucket.b += pb; bucket.n += 1
            buckets[key] = bucket
        }
        guard let best = buckets.values.max(by: { $0.n < $1.n }), best.n > 0 else { return nil }
        return String(format: "#%02x%02x%02x", best.r / best.n, best.g / best.n, best.b / best.n)
    }

    nonisolated static func color(hex: String) -> Color? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# \n"))
        guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    /// `<link rel=…icon… href=…>` 중 apple-touch-icon 을 먼저, 그다음 sizes 가 큰 것
    nonisolated private static func links(in html: String, base: URL) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        var found: [(url: URL, score: Int)] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            let rel = attribute("rel", in: tag)?.lowercased() ?? ""
            guard rel.contains("icon"), let href = attribute("href", in: tag), let url = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            let sizes = attribute("sizes", in: tag) ?? ""
            let size = Int(sizes.split(separator: "x").first ?? "") ?? 0
            let score = (rel.contains("apple-touch-icon") ? 10_000 : 0) + size
            found.append((url, score))
        }
        return found.sorted { $0.score > $1.score }.map(\.url)
    }

    nonisolated private static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*([\"'])(.*?)\\1", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 2), in: tag) else { return nil }
        return String(tag[range]).replacingOccurrences(of: "&amp;", with: "&")
    }

    nonisolated private static func get(_ url: URL, limit: Int) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else { return nil }
        return data
    }

    /// 그림의 짧은 변 (화소). 그림이 아니면 nil
    nonisolated private static func pixelSize(_ data: Data) -> Int? {
        #if os(macOS)
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        return min(rep.pixelsWide, rep.pixelsHigh)
        #else
        guard let image = UIImage(data: data), let cg = image.cgImage else { return nil }
        return min(cg.width, cg.height)
        #endif
    }
}
