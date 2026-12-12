import SwiftUI

/// [설정] 탭
/// 바뀜 (2026-12-07, 사용자: 설정이 너무 뒤섞여 있음): 한 화면에 14칸이 이어지던 것을 iOS 설정 앱처럼 묶음 목록으로.
///   맥 설정 창의 탭과 같은 묶음·이름·순서 (SettingsGroups.swift): 일반 · 라이브러리 · 재생 · 읽기 · 웹 탐색 · iCloud·저장 공간 · 이 앱에 관하여.
///   아이패드도 같은 모양 (앱 사이드바 안에 설정 사이드바를 또 두면 세 칸이 되어 좁다)
struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    #if os(iOS)
                    link("일반", systemImage: "gearshape") { GeneralSettingsPage() }
                    #endif
                    link("라이브러리", systemImage: "books.vertical") { LibraryGroupSettings() }
                    #if os(iOS)
                    link("재생", systemImage: "play.rectangle") { PlaybackSettingsPage() }
                    #endif
                    link("읽기", systemImage: "book") { ReadingGroupSettings() }
                    #if os(iOS)
                    link("웹 탐색", systemImage: "globe") { WebSettingsPage() }
                    #endif
                    link("iCloud·저장 공간", systemImage: "icloud") { CloudGroupSettings() }
                }
                // 이 앱에 관하여: 오픈 소스·TMDB 고지 (2026-11-23, 사용자)
                Section {
                    link("이 앱에 관하여", systemImage: "info.circle") {
                        ScrollView { AboutView().frame(maxWidth: 480) }
                            .frame(maxWidth: .infinity)
                            .navigationTitle("이 앱에 관하여")
                            .inlineNavigationTitle()
                    }
                } footer: {
                    Text(versionText)
                        .frame(maxWidth: .infinity)
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("설정")
        }
    }

    private func link(_ title: String, systemImage: String, @ViewBuilder destination: @escaping () -> some View) -> some View {
        NavigationLink(destination: destination) {
            Label(title, systemImage: systemImage)
        }
    }

    /// 맨 아래 버전 정보: "버전 0.1 (빌드 43 · fa0e978)" — 빌드 번호는 git 커밋 수, 뒤는 커밋 해시 ("+" 는 커밋 전 변경 포함)
    private var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        // beta 브랜치 빌드는 "1.0b"
        let version = (info["CFBundleShortVersionString"] as? String ?? "-") + (info["IRayerBeta"] as? Bool == true ? "b" : "")
        let build = info["CFBundleVersion"] as? String ?? "-"
        let commit = info["IRayerCommit"] as? String
        return "버전 \(version) (빌드 \(build)\(commit.map { " · \($0)" } ?? ""))"
    }
}

#if os(iOS)
/// 일반 묶음: 화면 모드 · 자동 잠금 · 보호(앱 잠금·성인 등급 숨기기) (사용자: 보호는 일반으로)
private struct GeneralSettingsPage: View {
    @Bindable private var settings = AppSettings.shared
    @State private var askingPIN: PINSheet.Purpose?

    var body: some View {
        Form {
            Section("화면") {
                Picker("화면 모드", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("앱 사용 중 자동 잠금 끄기", isOn: $settings.keepScreenOn)
            }
            // 앱 잠금 (Face ID + 앱 암호) (2026-11-12, 사용자)
            AppLockSection()
            AdultFilterSection(asking: $askingPIN)
            // 다운로드·파일 작업 (2026-12-12, 사용자): 하는 동안 앱을 나가도 계속
            Section {
                Toggle("백그라운드에서 계속하기", isOn: $settings.downloadInBackground)
            } header: {
                Text("다운로드·파일 작업")
            } footer: {
                Text("다운로드와 서버로 올리고 받는 파일 작업(복사·이동, 서버의 압축 풀기)을 하는 동안 앱을 나가거나 화면을 꺼도 계속합니다. 그동안만 위치를 가장 낮은 정확도로 켜 두며(위치 값은 쓰지 않습니다) 상태 막대에 위치 표시가 보입니다. 진행은 다이내믹 아일랜드·잠금 화면에 보입니다. 끄면 앱을 나간 뒤 잠시 뒤에 멈추고, 다운로드는 앱으로 돌아오면 이어 받습니다.")
            }
        }
        .navigationTitle("일반")
        .inlineNavigationTitle()
        .adultFilterPINSheet($askingPIN)
    }
}

/// 재생 묶음: 재생 · 자막 · 화면 제스처
private struct PlaybackSettingsPage: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable private var synced = SyncedSettings.shared
    private let isPhone = UIDevice.current.userInterfaceIdiom == .phone

    var body: some View {
        Form {
            Section {
                Toggle("하드웨어 디코딩", isOn: $settings.hardwareDecoding)
                Picker("네트워크 버퍼", selection: $settings.networkBufferSeconds) {
                    ForEach([1, 3, 5, 10, 20, 30, 60], id: \.self) { Text("\($0)초").tag($0) }
                }
                Picker("다음 회차 버튼", selection: $synced.nextEpisodeLead) {
                    ForEach(SyncedSettings.nextEpisodeLeadChoices, id: \.self) { Text("끝나기 \($0)초 전").tag($0) }
                }
                Toggle("레터박스를 영상 색으로 채우기", isOn: $settings.ambientLetterbox)
                // 바뀜 (2026-12-07, 사용자): 기본 화면 크기를 안전 영역 안에 (아이폰만 — 아이패드는 아일랜드가 없다)
                if isPhone {
                    Toggle("안전 영역 안에서 재생", isOn: $settings.playInSafeArea)
                }
            } header: {
                Text("재생")
            } footer: {
                if isPhone {
                    Text("켜면 기본 크기의 영상이 다이내믹 아일랜드에 가리지 않게 안쪽에 맞춥니다. 화면 가운데를 두 번 탭하거나 벌려 확대하면 화면 전체를 씁니다.")
                }
            }

            Section {
                NavigationLink {
                    SubtitleSettingsView()
                } label: {
                    LabeledContent("자막", value: "\(settings.subtitleFont.name) · \(Int((settings.subtitleScale * 100).rounded()))%")
                }
            }

            Section("화면 제스처") {
                Stepper(value: $settings.skipSeconds, in: 5...60, step: 5) {
                    LabeledContent("더블탭 건너뛰기", value: "\(settings.skipSeconds)초")
                }
                VStack(alignment: .leading) {
                    LabeledContent("탐색 감도", value: "1pt 당 \(settings.seekSecondsPerPoint.formatted(.number.precision(.fractionLength(2))))초")
                    Slider(value: $settings.seekSecondsPerPoint, in: 0.02...1, step: 0.01)
                    Text("화면을 좌우로 끌어 탐색할 때 손가락 1pt 에 움직일 시간.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    LabeledContent("제스처 방향 판단 거리", value: "\(Int(settings.gestureDecisionDistance))pt")
                    Slider(value: $settings.gestureDecisionDistance, in: 5...60, step: 5)
                    Text("화면을 끌 때 이만큼 움직인 뒤 가로(탐색)·세로(밝기·볼륨) 중 더 많이 간 쪽으로 정합니다. 짧으면 반응이 빠르고, 길면 방향이 덜 헷갈립니다.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    LabeledContent("최대 확대", value: "\(settings.maxZoomScale.formatted(.number.precision(.fractionLength(1))))배")
                    Slider(value: $settings.maxZoomScale, in: 1.5...5, step: 0.5)
                }
            }
        }
        .navigationTitle("재생")
        .inlineNavigationTitle()
    }
}

/// 웹 탐색 묶음: 광고 차단 · 맥 받기 알림 (사용자: 맥 받기 알림은 웹 탐색 아래에)
private struct WebSettingsPage: View {
    @State private var adBlock = AdBlock.shared
    @State private var noticeOn = UserDefaults.standard.bool(forKey: Notice.enabledKey)
    @State private var noticeError: String?

    var body: some View {
        Form {
            // 웹 탐색 광고 차단 (2026-11-12, 사용자, 규칙은 iCloud 로 맥과 같이 쓴다)
            Section {
                NavigationLink {
                    AdBlockSettings()
                } label: {
                    LabeledContent("광고 차단", value: adBlock.enabled ? "켬" : "끔")
                }
            }

            // 맥에서 받기가 끝나면 이 기기에 알림 (2026-11-12, 사용자)
            Section {
                Toggle("맥 받기 알림", isOn: Binding(get: { noticeOn }, set: { on in
                    noticeOn = on
                    Task { noticeError = await Notice.setEnabled(on) }
                }))
                if let noticeError { Text(noticeError).foregroundStyle(.red) }
            } header: {
                Text("알림")
            } footer: {
                Text("맥 웹 탐색에서 받기·재생하며 받기가 끝나거나 실패하면 알립니다. 켜고 끄면 같은 iCloud 의 아이폰·아이패드 모두에 적용되고, 이 기기만 끄려면 iOS 설정 › 알림 › iRayer.")
            }
        }
        .navigationTitle("웹 탐색")
        .inlineNavigationTitle()
    }
}
#endif

/// 자막 글꼴·크기 설정. 미리보기를 위에 고정해 두고 바꾸는 대로 바로 보이게 한다.
struct SubtitleSettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            SubtitlePreview()
                .clipShape(.rect(cornerRadius: 12))
                .padding()
            Form {
                Section("글꼴") {
                    ForEach(SubtitleFont.allCases) { font in
                        Button {
                            settings.subtitleFont = font
                        } label: {
                            HStack {
                                Text(font.name)
                                    .font(font.font(size: 17))
                                Spacer()
                                if settings.subtitleFont == font {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        // 버튼 글자를 파란색이 아닌 일반 글자색으로 (각 글꼴 모양이 잘 보이게)
                        .tint(.primary)
                    }
                }
                Section("가장자리") {
                    Picker("가장자리", selection: $settings.subtitleEdge) {
                        ForEach(SubtitleEdge.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    VStack(alignment: .leading) {
                        LabeledContent("크기", value: "\(Int((settings.subtitleScale * 100).rounded()))%")
                        Slider(value: $settings.subtitleScale, in: 0.6...1.6, step: 0.05)
                    }
                } footer: {
                    Text("가로 화면 기준이며, 세로 화면에서는 70% 크기로 보입니다. 영상 안에 들어 있는 자막에는 다음에 여는 영상부터 적용됩니다.\n\n나눔글꼴 © NAVER Corporation, SIL Open Font License 1.1")
                }
            }
        }
        .background(Color.groupedBackground)
        .navigationTitle("자막")
        .inlineNavigationTitle()
    }
}

/// 자막 설정 미리보기: 가로 화면을 줄여 놓은 16:9 장면에 지금 설정의 자막을 같은 비율로 그린다
struct SubtitlePreview: View {
    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .background {
                // 밝은 부분과 어두운 부분이 섞인 장면 (테두리 그림자가 잘 보이는지 함께 확인)
                LinearGradient(colors: [Color(red: 0.35, green: 0.55, blue: 0.8), Color(red: 0.85, green: 0.8, blue: 0.65), Color(red: 0.2, green: 0.25, blue: 0.2)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                GeometryReader { geometry in
                    VStack {
                        Spacer()
                        SubtitleText(text: "자막은 이렇게 보입니다\nThe quick brown fox 123",
                                     baseSize: SubtitleText.baseSize(for: geometry.size))
                            .padding(.horizontal, 12)
                            .padding(.bottom, geometry.size.height * 0.06)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .clipped()
    }
}
