# iRayer

아이폰·아이패드·맥에서 **NAS(SMB·WebDAV)에 있는 영상·만화·글을 라이브러리로 정리해 보는** 미디어 플레이어입니다. VLC 로 거의 모든 형식을 재생하고, 재생 위치·라이브러리·설정은 iCloud 로 기기끼리 이어집니다.

이름은 i + **Air** + Play**er** — "아이레이어" 라고 읽습니다.

*A media player for iPhone, iPad and Mac that organizes videos, comics and text on your NAS (SMB/WebDAV) into libraries, plays nearly any format via VLC, streams to Apple TV over AirPlay, and keeps everything in sync with iCloud. Korean UI only.*

## 기능

**라이브러리**
- NAS 폴더를 영화·TV·애니 등 라이브러리로 묶고, 포스터·줄거리·출연진을 TMDB(내 API 키)나 직접 만든 에이전트([규약](docs/에이전트%20규약.md))에서 가져옴
- 홈: 이어보기, 최근 추가, 장르·컬렉션, 즐겨찾는 인물, 재생목록
- 시즌·회차 정리, 회차 찾기, 본 것 표시, 성인 등급 숨기기(PIN)
- 폴더 그대로 둘러보기, 파일 옮기기·이름 바꾸기, 미리보기 그림

**재생 (VLC)**
- MKV·AVI·WMV·HEVC 등 대부분의 형식, 하드웨어 디코딩
- 자막: 영상 속·외부 자막, 글꼴·크기·가장자리, 싱크를 초 단위로 직접 입력(1분 넘게 어긋난 자막도)
- 오디오 트랙·싱크, 재생 속도, 다음 회차 단추, 레터박스를 영상 색으로 채우기
- **AirPlay**: 기기에서 VLC 로 풀고 바로 HLS 로 다시 묶어 Apple TV 로 보냄(어떤 형식이든, 자막 포함)
- 시스템 PiP(화면 속 화면)
- 버퍼 막대: 미리 받아 둔 곳을 파일 목차(MP4·MKV)로 정확한 시간에 맞춰 표시
- 디버그 정보 (아이폰·아이패드, 재생 설정 › 디버그 정보 보기): NAS 연결·요청 수, 받는 속도, 버퍼, VLC 상태

**만화·글**
- 만화: 폴더·ZIP(암호 포함)·RAR, 자동 넘김
- 글: 텍스트 파일을 책처럼 (글꼴·크기·배경, 읽던 글자 위치를 기기끼리 이어 읽기)

**맥**
- 원본·2배·화면에 맞춤 크기, 항상 위에 두기, 전체 화면
- Apple TV 앱 보관함의 영화도 같은 라이브러리에
- **웹 탐색**: 탭, 즐겨찾기, 광고 차단(내가 쓴 규칙), 사이트별 브라우저 흉내(내가 쓴 규칙)
  - 바로 받아지는 파일(내려받기 링크·zip 등)은 웹 탐색 다운로드 폴더에 받습니다 (Dock·다운로드 화면에 진행률)
  - 주소칸을 누르면 사파리처럼 즐겨찾기(사이트 아이콘), 빈 탭은 즐겨찾기 시작 페이지
  - 즐겨찾기를 길게 누르면(맥은 오른쪽 클릭) 이름·주소 수정과 제거
  - 페이지의 영상(HLS·DASH)을 찾아 받기, 받기 단추로 안 되는 플레이어는 재생되는 그대로 받기. DRM 이 걸린 영상은 받지 않습니다
  - 받는 중이면 Dock 아이콘에 개수·진행률
- **Finder 에서 열기**: 영상 파일을 오른쪽 클릭 › 다음으로 열기 › iRayer 로 재생. 설정 › 파일 연결 에서 확장자마다 iRayer 를 기본 앱으로 정할 수 있습니다 (끄면 전에 쓰던 앱으로 되돌림). 라이브러리·추가한 폴더 밖의 파일은 재생 위치·이어보기를 남기지 않습니다
- **Finder 미리보기**: MKV·AVI·WMV 등도 Finder 썸네일·스페이스바 미리보기·QuickTime 으로 (QuickLook Video 의 확장을 넣음, 시스템 설정에서 켬)
- 자동 업데이트 (Sparkle)
- 도움말 메뉴: iRayer GitHub 페이지 · 문제 신고… (새 이슈에 앱·macOS 버전만 미리 채움)

**아이폰·아이패드**
- **파일 앱 썸네일**: MKV·AVI·WMV·WebM 등도 파일 앱에서 썸네일이 보입니다 (썸네일 확장, FFmpeg 로 한 장면). 앱을 한 번 열면 켜집니다
- **파일 앱에서 iRayer 로 열기**: MP4·AVI·MPEG·MKV·WMV·TS 를 파일 앱(나의 iPhone·iCloud Drive·다른 앱의 파일 제공 위치)에서 바로 iRayer 로 재생. 복사하지 않고 원래 자리에서 엽니다
  - 라이브러리·추가한 폴더 밖의 파일은 재생만 하고 재생 위치·이어보기를 남기지 않습니다
  - 넘겨받은 파일을 읽을 수 없으면 이유를 알려 줍니다
  - 한글 이름 파일: 파일 앱은 다른 앱에 넘길 때 경로를 자모 분리(NFD)로 만들어서, 기기에 완성형(NFC) 이름으로 저장된 파일은 iOS 가 넘겨주지 않습니다. 파일 제공 앱이 이름을 NFD 로 주면 열립니다. 안 열리면 iRayer 에 그 폴더를 추가해서 여세요
- MKV·SMI·SRT·ASS·M2TS 같은 형식을 iOS 에 알려 줘서 파일 앱에서 종류가 바르게 보입니다 (맥도 같음)
- **이 기기 폴더는 모든 파일**: iRayer 가 못 여는 파일도 보이고, 누르면 미리보기, 꾹 누르면 복사·이동·이름 변경·삭제
- **웹 탐색에서 바로 받기**: 내려받기 링크·화면에 못 띄우는 파일(zip 등)은 기기에 받아 파일 앱 › iRayer › 다운로드 에 둡니다(진행률은 다이내믹 아일랜드·잠금 화면). 설정 › 일반 "백그라운드 실행" 이 켜져 있으면 앱을 나가도 계속 받습니다(받는 동안 위치 서비스를 가장 낮은 정확도로 사용). 멈추거나 끊긴 것은 ↻ 로 다시 받습니다(사이트가 지원하면 이어서, 아니면 처음부터). 스트리밍 영상은 지금처럼 맥에 받게 합니다

**아이폰·아이패드 ↔ 맥**
- 폰에서 맥의 웹 탐색을 열어 영상을 찾고 맥에 받게 하기, 맥에서 받는 현황 보기
- 다운로드 목록 하나로 보기: 웹 탐색의 ↓ 단추와 탐색 › 다운로드 가 같은 목록(이 기기가 받은 파일 + 맥마다 받은 것, 완료된 것까지)을 보입니다. 앱을 다시 켜도 남습니다
  - 완료된 항목을 누르면 바로 재생합니다. 맥이 받은 것도 폰으로 옮기지 않고 재생합니다
  - 길게 누르면 파일 이동(이 기기·NAS 폴더 고르기)·파일 삭제·목록에서 삭제. 맥의 원본은 이동하거나 삭제하면 맥의 휴지통으로 갑니다
  - 같은 네트워크에서 맥의 iRayer 와 원격 제어가 켜져 있어야 합니다. 맥의 파일 공유는 켜지 않아도 되고, 다운로드 목록에 있는 파일만 내 기기에 보냅니다
  - 다운로드가 끊기면 저절로 이어받습니다. 사이트가 이어받기를 지원하지 않으면 알려 줍니다
- **웹 탐색 팝업 차단 (팝업 가드)**: 새 창(팝업)으로 여는 모든 것(window.open, 새 창 링크·폼, 클릭한 것 포함)을 차단하고 주소만 모읍니다. 주소칸 왼쪽 페이지 메뉴(≡)에서 차단한 팝업을 선택해 열고, "이 사이트 팝업 허용" 을 켭니다. 허용은 광고 차단 규칙에 `사이트$popup`(그 사이트의 팝업 허용) · `사이트$popup-to`(그 사이트로 여는 팝업 허용) 줄로 남아 iCloud 로 맥·아이폰·아이패드가 같이 씁니다
- **페이지 메뉴(≡, 맥·아이폰 같음)**: 즐겨찾기 추가·제거, 차단한 팝업, 이 사이트 팝업 허용, 공유, 주소 복사. 아이폰·아이패드는 데스크톱 웹사이트 요청(사이트마다 기억)도. 즐겨찾기는 주소칸을 누르면 사파리처럼 펼쳐집니다

**공통**
- **이 기기 파일 백업** (아이폰·아이패드): 설정 › iCloud·저장 공간에서 끄면 이 기기 폴더의 파일을 iCloud·컴퓨터 백업에서 제외합니다 (기기별)
- iCloud 동기화: 서버·라이브러리·재생 위치·본 기록·즐겨찾기·재생목록·설정 (비밀번호·키는 iCloud 키체인)
- 화면 모드(라이트·다크), 라이브러리마다 아이콘 고르기

## 요구 사항

- iOS / iPadOS 26 이상, macOS 26 이상 (맥 앱은 Apple 실리콘 전용)
- 영상을 둔 NAS (SMB 또는 WebDAV)
- 영화·TV 정보를 받으려면 TMDB API 키 (themoviedb.org 의 계정 설정 → API)

## 설치 (맥)

[Releases](../../releases) 에서 `iRayer-버전-빌드.dmg` 를 받아 Applications 로 옮깁니다. 공증된 앱이라 경고 없이 열리고, 다음 버전부터는 앱이 알아서 업데이트를 확인합니다.

## 빌드

Xcode 26 이상. 대상은 `iRayer`(아이폰·아이패드)와 `iRayerMac`(맥) 두 개이고 `iRayer` 폴더를 함께 씁니다.

용량이 큰 바이너리는 저장소에 넣지 않았습니다. `Vendor/` 에 먼저 준비합니다.

```bash
Scripts/fetch-vlckit.sh      # 아이폰·아이패드: MobileVLCKit 3.7.3 → Vendor/MobileVLCKit.xcframework
Scripts/build-ffmpeg.sh      # 맥: 최소 구성 FFmpeg 8.0 (LGPL) → Vendor/mac/ffmpeg/ffmpeg
Scripts/build-ffmpeg-ios.sh  # 아이폰·아이패드 썸네일 확장: 최소 구성 FFmpeg 8.0 (LGPL) → Vendor/FFmpeg.xcframework
```

맥 Finder 미리보기는 `Scripts/fetch-qlvideo.sh` 로 QuickLook Video 공식 배포판에서 확장을 꺼내 `Vendor/mac/QLVideo` 에 둡니다.

맥용 VLCKit 3.7.3 은 VideoLAN 배포판(`download.videolan.org/pub/cocoapods/prod/`)을 받아 `Vendor/mac/VLCKit.xcframework` 에 둡니다. 맥 앱은 Apple 실리콘 전용이라 `lipo` 로 arm64 만 남겨 씁니다.

서명은 Xcode 자동 서명을 쓰며, 팀 ID·번들 ID·iCloud 저장소 이름은 자기 것으로 바꿔야 합니다. 맥 앱은 Developer ID 로 내보내 쓰는 것을 전제로 합니다(일부 WebKit 기능 때문에 Mac App Store 용이 아님).

## 라이선스

[MIT](LICENSE).

앱에 넣는 외부 라이브러리·글꼴:

| 이름 | 라이선스 |
|---|---|
| [VLCKit · MobileVLCKit](https://code.videolan.org/videolan/VLCKit) 3.7.3 | LGPL 2.1 |
| [FFmpeg](https://ffmpeg.org) 8.0 (맥 · 아이폰·아이패드 썸네일 확장) | LGPL 2.1 |
| [AMSMB2](https://github.com/amosavian/AMSMB2) · libsmb2 | LGPL 2.1 |
| [Unrar.swift](https://github.com/mtgto/Unrar.swift) · UnRAR | MIT · UnRAR 라이선스 |
| [Sparkle](https://github.com/sparkle-project/Sparkle) (맥 자동 업데이트) | MIT |
| [QuickLook Video](https://github.com/Marginal/QuickLookVideo) (맥 Finder 미리보기, 별개 프로그램으로 넣음) | GPL 2.0 이상 |
| 나눔글꼴 · 마루부리 (네이버) | SIL OFL 1.1 |

자세한 고지는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 와 앱의 "iRayer에 관하여" 에 있습니다.

영화·TV 정보는 TMDB 에서 가져옵니다. 이 앱은 TMDB API 를 쓰지만 TMDB 의 보증이나 인증을 받지 않았습니다 (*This product uses the TMDB API but is not endorsed or certified by TMDB.*). Apple, AirPlay, Apple TV 는 Apple Inc. 의 상표입니다.

웹에서 영상을 받는 기능은 내가 볼 권리가 있는 영상에만 쓰세요. 각 사이트의 이용 약관과 저작권은 사용자가 지켜야 합니다.
