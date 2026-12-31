import SwiftUI
#if os(iOS)
import QuickLook

/// 아이폰·아이패드 [다운로드] (탐색 › 웹): 이 기기가 웹에서 바로 받은 파일과 맥들이 받은 것.
/// 바뀜 (2026-12-27, 사용자): 전에는 맥이 받는 것만 보였다 — 웹 탐색의 ↓ 단추 시트와 똑같은 목록(DownloadsList)을 보인다.
/// 끝난 항목은 [완료된 항목 삭제] 를 누를 때까지 남는다 (맥 것은 어느 기기에서 지우든 모두 지워진다. 파일은 그대로)
struct MacDownloadsView: View {
    var body: some View {
        DownloadsList()
            .navigationTitle("다운로드")
    }
}

/// 이 기기 + 맥마다 묶은 다운로드 목록 (다운로드 화면 · 웹 탐색 ↓ 단추 시트가 같이 쓴다, 2026-12-27).
/// 2026-12-27, 사용자: 다 받은 것은 누르면 재생, 꾹 누르면 파일 이동·파일 삭제·목록에서 삭제. 맥이 받은 것은 맥의 iRayer 에서 바로 읽는다 (MacFiles)
struct DownloadsList: View {
    @State private var macs = MacDownloads.shared
    @State private var files = WebFileDownloads.shared
    @State private var center = TransferCenter.shared
    @State private var actions = FileActionsModel()
    /// 맥에 연결하는 중인 항목
    @State private var connecting: String?
    /// 삭제할지 묻는 중
    @State private var deleting: Target?
    /// 파일 여럿 중 무엇을 재생할지 묻는 중
    @State private var choosing: [FileItem] = []
    /// 맥에서 옮기는 중 (다 옮기면 목록에서 뺀다)
    @State private var moving: [String: [FileItem]] = [:]
    @State private var preview: URL?
    @State private var message: String?
    @State private var openedAt = Date.now

    /// 목록의 다 받은 항목 하나
    private enum Target {
        case phone(UUID, URL)
        case mac(String, MacDownloadEntry)

        var name: String {
            switch self {
            case .phone(_, let file): file.lastPathComponent
            case .mac(_, let entry): entry.title
            }
        }
    }

    var body: some View {
        list
            .modifier(FileActionsPresentations(model: actions, folder: nil) {})
            .quickLookPreview($preview)
            .alert("‘\(deleting?.name ?? "")’ 을(를) 삭제할까요?", isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { target in
                Button("취소", role: .cancel) {}
                Button("삭제", role: .destructive) { Task { await delete(target) } }
            } message: { target in
                if case .mac(_, let entry) = target {
                    Text("‘\(entry.macName)’의 휴지통으로 이동합니다.")
                } else {
                    Text("삭제하면 되돌릴 수 없습니다.")
                }
            }
            .alert("재생할 파일", isPresented: Binding(
                get: { !choosing.isEmpty },
                set: { if !$0 { choosing = [] } }
            )) {
                ForEach(choosing) { item in
                    Button(item.name) { play(item) }
                }
                Button("취소", role: .cancel) {}
            }
            .alert("작업 실패", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .onChange(of: center.revision) {
                files.dropMissing()
                Task { await dropMoved() }
            }
    }

    private var list: some View {
        Group {
            if macs.entries.isEmpty && files.items.isEmpty {
                ContentUnavailableView("다운로드한 항목 없음", systemImage: "arrow.down.circle",
                                       description: Text("웹 탐색에서 이 기기나 맥으로 다운로드한 항목이 여기에 표시됩니다."))
            } else {
                List {
                    // 이동 진행 (시트에 가려 화면 아래 진행 표시가 안 보인다)
                    if !transfers.isEmpty {
                        Section("파일 작업") {
                            ForEach(transfers) { TransferRow(task: $0) }
                        }
                    }
                    if !files.items.isEmpty {
                        Section {
                            ForEach(files.items) { item in
                                row(item)
                                    .swipeActions {
                                        Button(item.state == .running ? "취소" : "목록에서 제거", role: .destructive) { files.remove(item.id) }
                                    }
                            }
                        } header: {
                            Text(UIDevice.current.userInterfaceIdiom == .pad ? "이 아이패드" : "이 아이폰")
                        } footer: {
                            Text("파일 앱 › iRayer › 다운로드 에 저장됩니다.")
                        }
                    }
                    ForEach(macs.groups, id: \.mac) { group in
                        Section(group.mac) {
                            ForEach(group.entries, id: \.key) { row in
                                self.row(row.key, row.entry)
                            }
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // 목록에서만 지우고 파일은 그대로
                Button("완료된 항목 삭제", systemImage: "trash") {
                    files.clearFinished()
                    macs.clearFinished()
                }
                .disabled(!macs.hasFinished && !files.items.contains { $0.state != .running })
            }
        }
        .onAppear { files.dropMissing() }
        // 당겨서·열 때 바로 받아 온다 (iCloud 알림이 늦을 때)
        .refreshable { await SyncEngine.shared.syncNow() }
        .task { await SyncEngine.shared.syncNow() }
    }

    /// 도는 작업과, 이 목록을 연 뒤 실패한 작업
    private var transfers: [TransferTask] {
        center.tasks.filter { task in
            if case .failed = task.state { return (task.finishedAt ?? .distantPast) > openedAt }
            return task.isRunning
        }
    }

    @ViewBuilder
    private func row(_ item: WebFileDownloads.Item) -> some View {
        if item.state == .done, let file = item.file {
            Button { open(file) } label: { WebFileDownloadRow(item: item).contentShape(.rect) }
                .buttonStyle(.plain)
                .contextMenu { menu(.phone(item.id, file)) }
        } else {
            WebFileDownloadRow(item: item)
                .contextMenu {
                    if item.state != .running {
                        Button("목록에서 삭제", systemImage: "minus.circle") { files.remove(item.id) }
                    }
                }
        }
    }

    @ViewBuilder
    private func row(_ key: String, _ entry: MacDownloadEntry) -> some View {
        if entry.active {
            MacDownloadRow(entry: entry)
        } else if entry.isDone {
            Button { Task { await play(key, entry) } } label: {
                HStack {
                    MacDownloadRow(entry: entry)
                    if connecting == key { ProgressView() }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(connecting != nil)
            .contextMenu { menu(.mac(key, entry)) }
            .swipeActions { Button("목록에서 제거", role: .destructive) { macs.remove(key) } }
        } else {
            MacDownloadRow(entry: entry)
                .contextMenu { Button("목록에서 삭제", systemImage: "minus.circle") { macs.remove(key) } }
                .swipeActions { Button("목록에서 제거", role: .destructive) { macs.remove(key) } }
        }
    }

    @ViewBuilder
    private func menu(_ target: Target) -> some View {
        Button("파일 이동", systemImage: "folder") { Task { await move(target) } }
        Button("파일 삭제", systemImage: "trash", role: .destructive) { deleting = target }
        Divider()
        // 파일은 그대로 둔다 (맥에 연결되지 않아도 된다)
        Button("목록에서 삭제", systemImage: "minus.circle") {
            switch target {
            case .phone(let id, _): files.remove(id)
            case .mac(let key, _): macs.remove(key)
            }
        }
    }

    // MARK: 재생

    /// 이 기기의 파일: 영상은 재생, 나머지는 미리 보기
    private func open(_ file: URL) {
        guard let item = existing(file) else { return }
        if VideoFile.isVideo(file) { play(item) } else { preview = file }
    }

    private func play(_ key: String, _ entry: MacDownloadEntry) async {
        guard let items = await connect(key, entry) else { return }
        let videos = items.filter { VideoFile.isVideo($0.url) }
        switch videos.count {
        case 0: message = "재생할 수 있는 영상이 아닙니다. 파일 이동으로 이 기기에 옮긴 뒤 여세요."
        case 1: play(videos[0])
        default: choosing = videos
        }
    }

    private func play(_ item: FileItem) {
        PlayerHost.shared.play(VideoFile(url: item.url, size: item.size, modifiedAt: .now), resume: true)
    }

    // MARK: 이동·삭제

    private func move(_ target: Target) async {
        switch target {
        case .phone(_, let file):
            guard let item = existing(file) else { return }
            actions.pending = .init(items: [item], move: true)
        case .mac(let key, let entry):
            // 고르기 전에 먼저 연결해 본다 (다 고른 뒤에 안 된다고 하지 않게)
            guard let items = await connect(key, entry) else { return }
            moving[key] = items
            actions.pending = .init(items: items, move: true)
        }
    }

    private func delete(_ target: Target) async {
        switch target {
        case .phone(_, let file):
            guard let item = existing(file) else { return }
            TransferCenter.shared.delete([item])
        case .mac(let key, let entry):
            guard let items = await connect(key, entry) else { return }
            do {
                for item in items { try await FileOperations.remove(item) }
                macs.remove(key)
            } catch {
                message = "맥에서 파일을 삭제하지 못했습니다. \(error.localizedDescription)"
            }
        }
    }

    /// 다 옮긴 맥 항목은 목록에서 뺀다 (맥도 빼지만 iCloud 로 오는 데 몇 초 걸린다)
    private func dropMoved() async {
        for (key, items) in moving where await MacFiles.shared.areGone(items) {
            moving[key] = nil
            macs.remove(key)
        }
    }

    /// 맥에 연결해 파일을 찾는다. 안 되면 까닭을 알리고 nil
    private func connect(_ key: String, _ entry: MacDownloadEntry) async -> [FileItem]? {
        guard connecting == nil else { return nil }
        connecting = key
        defer { connecting = nil }
        do {
            return try await MacFiles.shared.items(key: key, entry: entry)
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    private func existing(_ file: URL) -> FileItem? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.size] as? Int64 else {
            files.dropMissing()
            message = "파일을 찾을 수 없습니다. 이동했거나 삭제한 파일입니다."
            return nil
        }
        return FileItem(url: file, serverID: nil, isDirectory: false, size: size)
    }
}

#endif

/// 한 줄 (바뀜 2026-11-10, 사용자: 맥 다운로드 화면도 iCloud 목록을 같이 보여 맥에서도 쓴다)
struct MacDownloadRow: View {
    let entry: MacDownloadEntry

    var body: some View {
        HStack(spacing: 12) {
            // 바뀜 (2026-11-10, 사용자): 그림 폭이 달라 줄마다 글 시작이 어긋났다 — 그림 자리 폭을 고정
            Image(systemName: entry.type == "capture" ? "record.circle" : entry.type == "file" ? "doc" : "film")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                // 바뀜 (2026-11-10, 사용자): 이름은 한 줄, 길면 옆으로 흘러가며 다 보인다
                MarqueeText(text: entry.title)
                // 바뀜 (2026-11-09, 사용자): 재생하며 받기는 0초~끝 막대에 받은 곳만 칠해 빈 구간이 뚫려 보이게 (끝난 뒤에도 남은 빈 구간이 보인다)
                if let received = entry.received, let duration = entry.duration {
                    CoverageBar(received: received, duration: duration)
                        .frame(height: 6)
                } else if entry.active, let fraction = entry.fraction {
                    ProgressView(value: fraction)
                }
                Text(statusText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(entry.status.hasPrefix("실패") ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// "받는 중 (빈 구간 1개) · 42%"
    private var statusText: String {
        guard entry.active, let fraction = entry.fraction else { return entry.status }
        return "\(entry.status) · \(Int((fraction * 100).rounded()))%"
    }
}

/// 0초~끝 막대: 바탕은 빈 곳, 받은 구간만 강조색 (맥 다운로드 화면과 같은 모양)
private struct CoverageBar: View {
    let received: [ClosedRange<Double>]
    let duration: Double

    var body: some View {
        Canvas { context, size in
            let radius = size.height / 2
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
            context.fill(track, with: .color(.secondary.opacity(0.2)))
            context.clip(to: track)
            guard duration > 0 else { return }
            for range in received {
                // 아주 짧은 조각도 동그란 점은 되게 (폭은 높이 이상)
                let width = max(size.height, size.width * (range.upperBound - range.lowerBound) / duration)
                let x = min(size.width * range.lowerBound / duration, size.width - width)
                context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: width, height: size.height), cornerRadius: radius),
                             with: .color(.accentColor))
            }
        }
        .accessibilityLabel("다운로드한 구간")
    }
}
