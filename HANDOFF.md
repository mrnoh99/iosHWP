# iosHWP — 진행사항과 계획서

작성: 2026-12-01.

## 0. 상태 (먼저 읽을 것)

- 이 저장소는 **AllEditor의 한글(HWP) 편집기**를 단독 iOS 앱으로 떼어 낸 첫 버전입니다. 코드는 한 번도 컴파일·실행되지 않았습니다 (이 개발 환경에는 Xcode가 없어 CI의 macOS 러너로만 컴파일을 확인합니다). 실제 iPad에서의 동작은 **전혀 확인하지 못했습니다.**
- CI: `.github/workflows/ios.yml` (XcodeGen → xcodebuild 시뮬레이터 → main이면 생성된 `.xcodeproj`·`Info.plist` 커밋). 결과는 `gh api repos/mrnoh99/iosHWP/actions/runs` 로 확인.
- `office/`(97 MB)는 AllEditor 저장소의 `office/hwp`, `office/wasm`, `office/ui-fonts`, `office/licenses` 를 그대로 복사한 것입니다 (AllEditor `scripts/build-web.mjs`가 만든 산출물, 이음오피스 @ c2013b5f). 갱신하려면 AllEditor를 다시 빌드해 같은 폴더를 복사하세요.

## 1. 동작 방식

1. 목록(SwiftUI)에서 문서를 고르면 `HwpWebController`가 WKWebView에 `office://localhost/hwp/index.html?open=/Documents/<폴더>/<이름>[&import=1]` 을 로드합니다. 새 문서는 `open` 없이.
2. 웹 앱은 `location.protocol === 'office:'` 이면 "기기 호출" 모드(AllEditor `shim/runtime/native-files.ts`)가 되어, 파일을 `POST /__ae/AEFiles/*` 로 읽고 씁니다. 그 호출은 `OfficeScheme`가 앱의 Documents 폴더로 처리합니다 (`HWP/`, `HWPX/` 폴더, 파일 앱에 보임).
3. `.hwp`를 밖에서 가져오면 `HWP/`에 복사하고 `import=1`로 엽니다: 편집기가 **.hwpx로 변환해 저장**합니다 (.hwp를 정확히 쓸 수 없기 때문 — AllEditor와 같은 정책, 설정으로 .hwp 그대로 저장도 가능).
4. 편집기의 ⌂ 버튼(`../index.html`로 이동)은 `HwpWebController`가 가로채 목록으로 돌아갑니다.

## 2. 다음 할 일

1. **CI 통과** → `.xcodeproj`가 main에 올라왔는지 확인 → README대로 clone/open/build 해 보기.
2. **실기기 점검** (사용자): 새 문서 → 글 입력 → 저장 → 파일 앱에서 보이는지, .hwp/.hwpx 열기, 한글 입력(IME), 서식, 표, 이미지, 인쇄, 공유, 앱 전환 후 복귀, 큰 문서. 오류는 `설정 › 진단 정보`가 아니라 이 앱에는 없으므로 Safari 웹 인스펙터(`isInspectable`)로 콘솔을 볼 것.
3. 웹 번들이 기대하지만 여기에 없는 것: 사용자 설정/진단 화면, AI(`AEAi`는 빈 응답), 받아쓰기, iCloud 문서 폴더, 문서 위치 선택(`AEStorage`), PDF 렌더(`AEPdf`). 한글 편집에 필요한 것만 구현했고, 필요하면 AllEditor의 `AllEditorOfficePlugin.swift`/`office.rs`를 참고해 옮길 것.
4. 요청 본문: 사용자 지정 스킴의 `POST` 본문(`httpBody` 또는 `httpBodyStream`)이 실기기에서 모두 도착하는지 확인(큰 문서를 저장해 보기). 도착하지 않으면 `writeFileRaw` 대신 쿼리/청크 방식으로 바꿔야 함.
5. 앱 아이콘 교체, 이름·번들 id·서명 정리.

## 3. 규칙

- 답변·커밋 설명은 한국어. 실기기에서 확인하지 않은 것을 "된다"고 쓰지 말 것 — 컴파일(CI)과 동작(실기기)을 구분해 보고.
- 크레딧: "Developed by JaiSung NOH MD 2026", 이음오피스(박준일)·GenOffice(Mainfunc)·rhwp 표기는 `NOTICE`와 목록 화면 아래에 있음. 지우지 말 것.
