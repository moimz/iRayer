import SwiftUI

/// 맥 설정 창 (⌘,): 위쪽 탭으로 나눈다. 터치 제스처·자동 잠금처럼 아이폰에만 있는 항목은 뺀다.
/// 바뀜 (2026-12-07, 사용자: 설정이 너무 뒤섞여 있음): 탭 10개를 아이폰·아이패드 설정과 같은 묶음·이름·순서로 (SettingsGroups.swift)
///   일반(화면 모드·보호·업데이트) · 재생(재생·자막) · 읽기 · 라이브러리(저장소·라이브러리·폴더·에이전트·TMDB 를 한 화면에) ·
///   웹 탐색(받기·광고 차단·원격 제어, 웹 탐색 패널과 같은 칸) · 파일(Finder 미리보기·파일 연결) · iCloud·저장 공간(동기화·파일 작업 내역·캐시)
struct MacSettingsView: View {
    var body: some View {
        TabView {
            Tab("일반", systemImage: "gearshape") { GeneralSettings() }
            Tab("재생", systemImage: "play.rectangle") { PlaybackSettings() }
            Tab("읽기", systemImage: "book") { ReadingGroupSettings() }
            Tab("라이브러리", systemImage: "books.vertical") { LibraryGroupSettings() }
            Tab("웹 탐색", systemImage: "globe") { WebSettings() }
            // 파일 연결 (2026-11-27, 사용자): 영상 확장자마다 기본 앱을 iRayer 로 (FileAssociation.swift)
            Tab("파일", systemImage: "doc") { FileAssociationSettings() }
            Tab("iCloud·저장 공간", systemImage: "icloud") { CloudGroupSettings() }
        }
        // 바뀜 (2026-11-08): 읽기 탭이 늘어 탭이 넘쳐 » 가 생겼다 (사용자) → 520 → 660
        // 바뀜 (2026-11-27): 파일 연결 탭이 늘어 660 → 740 (탭이 넘치면 » 로 숨는다)
        // 바뀜 (2026-12-07): 탭이 7개로 줄었지만 라이브러리 탭이 길어 높이 560 → 640
        .frame(width: 740, height: 640)
        // 바뀜 (2026-11-16, 사용자): Mail 처럼 위 아이콘 탭줄에 띠(음영)가 보이게 — iSQL 과 같은 방법
        .background(SettingsWindowStyler())
    }
}

/// 설정 창(NSWindow)을 직접 다듬는다 (2026-11-16, 사용자, iSQL 에서 가져옴).
/// 맥 26 SwiftUI 설정 창은 내용이 탭줄 밑까지 깔려(fullSizeContentView) 창이 활성이면 탭줄 띠가 안 보인다.
/// `.toolbarBackgroundVisibility(.visible, for: .windowToolbar)` 는 효과가 없어 창을 잡아 직접 바꾼다.
private struct SettingsWindowStyler: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async {
                window.styleMask.remove(.fullSizeContentView)
                window.titlebarAppearsTransparent = false
                window.titlebarSeparatorStyle = .line
                window.toolbarStyle = .preference
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

private struct GeneralSettings: View {
    @Bindable private var settings = AppSettings.shared
    @State private var askingPIN: PINSheet.Purpose?

    var body: some View {
        Form {
            Section("화면") {
                Picker("화면 모드", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            // 바뀜 (2026-12-07, 사용자: 설정 정리): 재생은 재생 탭으로, Finder 미리보기(1.2~)는 파일 탭으로
            AdultFilterSection(asking: $askingPIN)
            // 자동 업데이트 (Sparkle, 1.0 부터): 버전 · 업데이트 확인 · 자동 확인
            UpdateSection()
        }
        .formStyle(.grouped)
        .adultFilterPINSheet($askingPIN)
    }
}

/// 재생 탭: 재생 + 자막(미리보기 + 글꼴·가장자리·크기)
/// 바뀜 (2026-12-07, 사용자: 설정 정리): 일반 탭의 재생 칸과 자막 탭을 한 탭에
private struct PlaybackSettings: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable private var synced = SyncedSettings.shared

    var body: some View {
        Form {
            Section("재생") {
                Stepper(value: $settings.skipSeconds, in: 5...60, step: 5) {
                    LabeledContent("← → 키로 건너뛰기", value: "\(settings.skipSeconds)초")
                }
                Toggle("하드웨어 디코딩", isOn: $settings.hardwareDecoding)
                Picker("다음 회차 버튼", selection: $synced.nextEpisodeLead) {
                    ForEach(SyncedSettings.nextEpisodeLeadChoices, id: \.self) { Text("끝나기 \($0)초 전").tag($0) }
                }
                Toggle("레터박스를 영상 색으로 채우기", isOn: $settings.ambientLetterbox)
            }
            Section {
                SubtitlePreview()
                    .clipShape(.rect(cornerRadius: 8))
                Picker("글꼴", selection: $settings.subtitleFont) {
                    ForEach(SubtitleFont.allCases) { font in
                        Text(font.name).font(font.font(size: 13)).tag(font)
                    }
                }
                Picker("가장자리", selection: $settings.subtitleEdge) {
                    ForEach(SubtitleEdge.allCases) { Text($0.name).tag($0) }
                }
                LabeledContent("크기") {
                    HStack {
                        Slider(value: $settings.subtitleScale, in: 0.6...1.6, step: 0.05)
                        Text("\(Int((settings.subtitleScale * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            } header: {
                Text("자막")
            } footer: {
                Text("영상 안에 들어 있는 자막에는 다음에 여는 영상부터 적용됩니다.\n나눔글꼴 © NAVER Corporation, SIL Open Font License 1.1")
            }
        }
        .formStyle(.grouped)
    }
}

/// 웹 탐색 탭: 웹 탐색 패널의 받기·광고 차단·원격 제어 칸과 같은 것 (2026-12-07, 사용자: 설정 정리)
private struct WebSettings: View {
    var body: some View {
        Form {
            WebDownloadFolderSection()
            AdBlockQuickSection()
            RemoteControlSection()
        }
        .formStyle(.grouped)
    }
}
