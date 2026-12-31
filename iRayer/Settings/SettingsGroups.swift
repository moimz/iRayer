import SwiftUI

// 설정 묶음 (2026-12-07, 사용자: 설정 정리): 맥·아이폰·아이패드 모두 같은 묶음·이름·순서로
//   일반 · 라이브러리 · 재생 · 읽기 · 웹 탐색 · (맥) 파일 · iCloud·저장 공간 · 이 앱에 관하여
// 아이폰·아이패드는 설정 첫 화면의 줄 하나씩, 맥은 설정 창의 탭 하나씩. 여기에는 세 기기가 같이 쓰는 묶음만 둔다.

/// 라이브러리 묶음: 저장소 → 라이브러리 → 폴더 → 에이전트 → TMDB 를 한 화면에 (사용자: 하위로 나누지 말고 한 화면이 보기 편하다)
struct LibraryGroupSettings: View {
    var body: some View {
        Form {
            StorageSection()
            LibrarySection()
            FolderSection()
            AgentSection()
            TMDBSections()
        }
        .formStyle(.grouped)
        .navigationTitle("라이브러리")
        .inlineNavigationTitle()
    }
}

/// 읽기 묶음: 이미지뷰어 · 텍스트 뷰어 (기기마다). 책마다 다른 것(읽는 방향·반 자르기)은 보기 화면의 설정 패널
struct ReadingGroupSettings: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("이미지뷰어") {
                Picker("자동 넘김 간격", selection: $settings.comicAutoSeconds) {
                    ForEach(AppSettings.comicAutoChoices, id: \.self) { Text("\($0)초").tag($0) }
                }
            }
            // 텍스트 뷰어 보기 설정 — 보기 화면의 설정 패널과 같은 값
            TextStyleSection()
        }
        .formStyle(.grouped)
        .navigationTitle("읽기")
        .inlineNavigationTitle()
    }
}

/// iCloud·저장 공간 묶음: 동기화 상태 · 파일 작업 내역 · 캐시
struct CloudGroupSettings: View {
    @State private var sync = SyncEngine.shared
    #if os(iOS)
    @AppStorage(DeviceBackup.key) private var backsUpDeviceFiles = true
    #endif

    var body: some View {
        Form {
            Section {
                LabeledContent("상태") {
                    if sync.isSyncing {
                        ProgressView()
                            #if os(macOS)
                            .controlSize(.small)
                            #endif
                    } else if let error = sync.lastError {
                        Text(error).foregroundStyle(.red).lineLimit(2)
                    } else if let date = sync.lastSyncedAt {
                        Text(date.formatted(.relative(presentation: .named)))
                    } else {
                        Text("대기 중")
                    }
                }
                #if os(macOS)
                LabeledContent("") {
                    Button("지금 동기화") { Task { await sync.syncNow() } }
                        .disabled(sync.isSyncing)
                }
                #else
                Button("지금 동기화") { Task { await sync.syncNow() } }
                    .disabled(sync.isSyncing)
                #endif
                SyncCleanupButton()
            } header: {
                Text("iCloud 동기화")
            } footer: {
                #if os(macOS)
                Text("이어보기·시청 기록·파일 정보·저장소·라이브러리 설정·에이전트·재생목록·즐겨찾기 인물·폴더 설정·이미지뷰어 설정을 같은 Apple ID 의 기기와 동기화합니다. 라이브러리 파일 목록과 작품 정보는 기기마다 에이전트에서 가져옵니다. 비밀번호와 API 키는 iCloud 키체인으로 동기화됩니다. 화면·자막·플레이어 설정과 이 Mac 의 폴더는 기기별로 저장됩니다. 앱이 앞에 있는 동안 30초마다 동기화합니다.")
                #else
                Text("이어보기·시청 기록·파일 정보·저장소·라이브러리 설정·에이전트·재생목록·즐겨찾기 인물·폴더 설정·이미지뷰어 설정을 같은 Apple ID 의 기기와 동기화합니다. 라이브러리 파일 목록과 작품 정보는 기기마다 에이전트에서 가져옵니다. 비밀번호와 API 키는 iCloud 키체인으로 동기화됩니다. 화면·자막·플레이어 설정과 이 기기의 폴더는 기기별로 저장됩니다.")
                #endif
            }

            Section {
                #if os(macOS)
                LabeledContent("파일 작업 내역") {
                    Button("열기…") { TransferCenter.shared.showsList = true }
                }
                #else
                NavigationLink {
                    TransferListView(showsCloseButton: false)
                } label: {
                    Label("파일 작업 내역", systemImage: "arrow.up.arrow.down")
                }
                // 바뀜 (2026-12-31, 사용자): 이 기기 폴더를 백업에서 뺄 수 있게 (DeviceBackup)
                Toggle("이 기기 파일 백업", isOn: $backsUpDeviceFiles)
                    .onChange(of: backsUpDeviceFiles) { DeviceBackup.changed() }
                #endif
            } header: {
                Text("파일")
            } footer: {
                #if os(iOS)
                Text("끄면 이 기기 폴더의 파일을 iCloud·컴퓨터 백업에서 제외합니다. 백업에서 복원할 때 이 파일은 돌아오지 않습니다. 기기별로 저장됩니다.")
                #endif
            }

            DownloadsSection()
            CacheSections()
        }
        .formStyle(.grouped)
        .navigationTitle("iCloud·저장 공간")
        .inlineNavigationTitle()
    }
}

/// 다운로드 (2026-12-12, 사용자): 받은 영상 수·크기 → 목록 화면, 모두 지우기
private struct DownloadsSection: View {
    @State private var downloads = Downloads.shared
    @State private var confirming = false

    var body: some View {
        Section {
            #if os(macOS)
            DownloadsListContent()
            #else
            NavigationLink {
                DownloadsListView()
            } label: {
                LabeledContent {
                    Text(summary)
                } label: {
                    Label("다운로드한 영상", systemImage: "arrow.down.circle")
                }
            }
            #endif
            Button("모든 다운로드 삭제", role: .destructive) { confirming = true }
                .disabled(downloads.records.isEmpty && downloads.jobs.isEmpty)
                .confirmationDialog("다운로드한 영상을 모두 삭제할까요?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("모두 삭제", role: .destructive) { downloads.removeAll() }
                } message: {
                    Text("서버의 원본 파일은 유지됩니다.")
                }
        } header: {
            Text("다운로드")
        } footer: {
            #if os(macOS)
            Text("다운로드한 영상은 동영상 › iRayer 폴더에 저장됩니다. 클릭하면 작품 화면으로 이동하고, 우클릭으로 Finder 에서 보기·중지·삭제할 수 있습니다.")
            #else
            Text("다운로드한 영상은 앱 전용 폴더에 저장되어 파일 앱·탐색에 표시되지 않으며, 여기서 확인하고 삭제할 수 있습니다. iCloud 백업에서도 제외됩니다.")
            #endif
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !downloads.jobs.isEmpty { parts.append("다운로드 중 \(downloads.jobs.count)개") }
        parts.append(downloads.records.isEmpty ? "없음" : "\(downloads.records.count)개 · \(downloads.totalSize.fileSizeText)")
        return parts.joined(separator: " · ")
    }
}

#if os(iOS)
/// 다운로드 목록 화면: 받는 중(진행 막대)과 받은 영상. 누르면 작품 화면, 오른쪽으로 밀면 그만두기·삭제
private struct DownloadsListView: View {
    var body: some View {
        List { DownloadsListContent() }
            .navigationTitle("다운로드")
            .inlineNavigationTitle()
            .libraryDestinations(nil)
    }
}
#endif

/// 다운로드 줄들 (아이폰·아이패드 목록 화면, 맥 설정 칸이 같이 쓴다)
private struct DownloadsListContent: View {
    @State private var downloads = Downloads.shared

    var body: some View {
        if downloads.jobs.isEmpty && downloads.records.isEmpty {
            Text("다운로드한 영상이 없습니다. 라이브러리 작품 화면의 다운로드 버튼으로 다운로드할 수 있습니다.")
                .foregroundStyle(.secondary)
        }
        ForEach(downloads.jobs) { job in
            JobRow(job: job)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button("중지", systemImage: "xmark", role: .destructive) { downloads.cancel(job.video) }
                }
                .contextMenu {
                    Button("중지", systemImage: "xmark", role: .destructive) { downloads.cancel(job.video) }
                }
        }
        ForEach(downloads.records.values.sorted { $0.addedAt > $1.addedAt }) { record in
            RecordRow(record: record)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button("다운로드 삭제", systemImage: "trash", role: .destructive) { downloads.remove(record) }
                }
                .contextMenu {
                    #if os(macOS)
                    Button("Finder 에서 보기", systemImage: "folder") { reveal(record) }
                    #endif
                    Button("다운로드 삭제", systemImage: "trash", role: .destructive) { downloads.remove(record) }
                }
        }
    }

    #if os(macOS)
    private func reveal(_ record: Downloads.Record) {
        NSWorkspace.shared.activateFileViewerSelecting([Downloads.folder.appending(path: record.path)])
    }
    #endif

    private struct JobRow: View {
        let job: Downloads.Job
        @State private var downloads = Downloads.shared

        var body: some View {
            // 바뀜 (2026-12-14, 사용자): 왼쪽에 작품 포스터
            HStack(spacing: 12) {
            DownloadPoster(hash: job.video.hash, size: job.video.size)
            VStack(alignment: .leading, spacing: 6) {
                Text(job.video.title).lineLimit(1)
                if let failure = job.failure {
                    Text("실패: \(failure)").font(.caption).foregroundStyle(.orange).lineLimit(2)
                } else if downloads.running === job {
                    ProgressView(value: job.fraction ?? 0)
                    Text("\(job.done.fileSizeText) / \(job.video.size.fileSizeText)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("대기 중 · \(job.video.size.fileSizeText)").font(.caption).foregroundStyle(.secondary)
                }
            }
            }
            .padding(.vertical, 2)
        }
    }

    private struct RecordRow: View {
        let record: Downloads.Record
        #if os(macOS)
        @Environment(\.openWindow) private var openWindow
        #endif

        var body: some View {
            #if os(macOS)
            // 바뀜 (2026-12-12, 사용자): 누르면 라이브러리 창의 작품 화면으로 (Finder 는 오른쪽 클릭 메뉴)
            label
                .contentShape(.rect)
                .onTapGesture {
                    guard let route = Downloads.route(of: record) else { return }
                    openWindow(id: "library")
                    PendingItemRoute.shared.route = route
                }
            #else
            // 바뀜 (2026-12-12): 값 링크(BrowseItemRoute)는 설정 스택에서 안 열려서 화면을 바로 넘긴다
            if let route = Downloads.route(of: record), let library = LibraryStore.shared.library(route.libraryID) {
                NavigationLink {
                    LibraryItemView(library: library, itemKey: route.key, initialSeason: route.season)
                        .environment(\.inLibraryStack, true)
                } label: { label }
            } else {
                label
            }
            #endif
        }

        private var label: some View {
            // 바뀜 (2026-12-14, 사용자): 왼쪽에 작품 포스터
            HStack(spacing: 12) {
                DownloadPoster(hash: record.hash, size: record.size)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.title ?? (record.path as NSString).lastPathComponent).lineLimit(1)
                    Text("\(record.size.fileSizeText) · \((record.path as NSString).lastPathComponent)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
    }
}

/// iCloud 데이터 정리: 라이브러리에서 지워진 영상의 기록을 찾아 개수를 보이고, 확인하면 지운다 (2026-12-12, 사용자)
private struct SyncCleanupButton: View {
    @State private var plan: SyncCleanup.Plan?
    @State private var message: String?

    var body: some View {
        #if os(macOS)
        LabeledContent("") { button }
        #else
        button
        #endif
    }

    private var button: some View {
        Button("데이터 정리…") {
            do {
                let found = try SyncCleanup.plan()
                if found.isEmpty { message = "라이브러리에서 삭제된 영상의 기록이 없습니다." } else { plan = found }
            } catch {
                message = error.localizedDescription
            }
        }
        .confirmationDialog("라이브러리에 없는 영상의 기록을 삭제할까요?", isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }),
                            titleVisibility: .visible, presenting: plan) { plan in
            Button("삭제", role: .destructive) { SyncCleanup.apply(plan) }
        } message: { plan in
            Text("\(plan.summary)\n재생 위치·시청 표시·싱크·파일 정보가 삭제되고 이어보기·재생목록에서 제거됩니다. 다른 기기에서도 삭제됩니다. 폴더에서 본 영상과 다운로드한 영상은 유지됩니다.")
        }
        .alert("데이터 정리", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }
}

/// 다운로드 줄 왼쪽의 작은 포스터 (2:3). 라이브러리에서 작품을 못 찾으면 필름 그림
private struct DownloadPoster: View {
    let hash: String?
    let size: Int64
    @State private var poster: String?

    var body: some View {
        Color.clear
            .frame(width: 40, height: 60)
            .background(.quaternary)
            .overlay {
                if let url = poster.flatMap(URL.init(string:)) {
                    CachedImage(url: url)
                } else {
                    Image(systemName: "film").foregroundStyle(.tertiary)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .task(id: hash) { poster = hash.flatMap { LibraryData.poster(ofHash: $0, size: size) } }
    }
}
