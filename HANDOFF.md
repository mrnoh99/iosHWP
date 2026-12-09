# iosHWP — 인수인계 (다음 에이전트용)

작성: 2026-12-01, **2026-12-04 갱신(§8 — 12/1 이후 추가된 기능·규칙·미확인 목록)**. 이전 작업자(Claude)는 이 저장소에서 손을 뗐습니다. 이 문서가 전부입니다. 이음오피스로 옮길 기능은 `docs/porting-to-ieumoffice.md`.

## 0. 한눈에

| 항목 | 상태 |
|---|---|
| 앱 | AllEditor의 **한글(HWP/HWPX) 편집기**를 단독 iOS 앱으로 분리. Swift 호스트(WKWebView) + AllEditor가 만든 웹 번들(`office/`) |
| 컴파일 | **CI 통과** (`e52094b`, macOS 러너 xcodebuild 시뮬레이터, 서명 없음). `iosHWP.xcodeproj`·`Info.plist`·`iosHWP.entitlements`는 CI가 만들어 main에 커밋(`38dc41b`) |
| 실행 | **한 번도 실행하지 못했습니다.** 이 개발 환경(Linux)에는 Xcode도 iPad도 없었습니다. 아래 기능은 전부 "컴파일됨, 동작 미확인" |
| 사용자가 할 일 | Mac에서 clone → `open iosHWP/iosHWP.xcodeproj` → Signing의 Team 선택 → iPad 실행 → 결과를 이 문서 §6에 기록 |
| 크레딧 | "Developed by JaiSung NOH MD 2026" + 이음오피스(박준일)·GenOffice(Mainfunc)·rhwp 표기: `NOTICE`, 목록 화면 아래. 지우지 말 것 |

## 1. 구조

```
office/                      AllEditor 산출물 복사본 (97 MB): hwp/ (편집기+rhwp 엔진 wasm), wasm/, ui-fonts/, licenses/
iosHWP/
  iosHWPApp.swift            @main, 목록 화면(SwiftUI), 열기/새 문서/이름 바꾸기/지우기, 설정 시트, "iosHWP로 열기"
  Library.swift              목록: 문서 폴더의 .hwp/.hwpx (iCloud 미다운로드 파일 포함), 가져오기(복사)
  HwpWebController.swift     WKWebView + alert/confirm/prompt, 공유·파일선택·인쇄, 마이크 버튼, 설정 열기, 편집기 ⌂ → 목록
  OfficeScheme.swift         office:// 와 genoffice-app:// 스킴 핸들러 = 웹이 쓰는 "기기 호출" (아래 §2)
  Storage.swift              문서 저장 위치: iCloud Drive / 이 기기 / 다른 폴더
  AIStore.swift              AI 설정(키체인) + 웹에 줄 ai-settings
  Dictation.swift            Apple 음성 인식
  SettingsView.swift         설정 화면: 저장 위치, AI, 받아쓰기 안내
project.yml                  XcodeGen (iOS 16+, iPad 전용, 번들 id com.mrnoh99.ioshwp, iCloud 컨테이너 iCloud.com.mrnoh99.ioshwp)
.github/workflows/ios.yml    CI (macos-latest; macos-14는 이 계정에서 지원 안 됨)
```

## 2. 동작 방식 (꼭 이해할 것)

**파일은 원래 위치에서 원래 형식으로.** 밖에서 연 .hwp/.hwpx는 복사·변환하지 않는다. `ExternalFiles`가 보안 범위 북마크를 저장하고 편집기에는 `/Documents/_ext/<id>/<이름>` 으로 보인다. 읽기·쓰기는 그 파일 자리에서 파일 코디네이터로 한다(폴더에는 권한이 없어 옆에 임시 파일을 못 만들므로 제자리 쓰기). `import=1`은 더 이상 쓰지 않으므로 .hwp는 .hwp로 저장된다. 목록에서 "빼기"는 목록에서만 지우고 원본은 건드리지 않는다. 쓰기 전 백업(`Backup`)이 제자리 쓰기의 안전망이다.

**웹 앱이 기기와 말하는 법.** 편집기는 웹 앱입니다. 페이지가 `office://` 스킴에서 로드되면(`location.protocol === 'office:'`) 웹 쪽 shim(AllEditor `shim/runtime/native-files.ts`)이 "기기 모드"가 되어, 파일·AI·저장 위치 등을 `POST office://localhost/__ae/<plugin>/<method>` (JSON, 또는 `AEFiles/readFileRaw|writeFileRaw|appendFileRaw` 로 날 바이트)로 요청합니다. `OfficeScheme`가 그 요청에 답합니다. 원본(참고 구현): AllEditor `ieumoffice-ios/apps/mobile/src-tauri/src/office.rs` (Rust, 40 KB) + `…/ios/Sources/AllEditorOfficePlugin.swift`.

| plugin.method | 하는 일 |
|---|---|
| `AEFiles.readFile/writeFile/rename/deleteFile/readdir` (+ `…Raw`) | 문서 폴더(`dir=documents`) 또는 앱 지원 폴더(`dir=support`)의 파일. iCloud·선택 폴더면 파일 코디네이터로 읽고 쓰고, 내려받지 않은 파일(`.이름.icloud`)은 이름으로 보이며 열 때 내려받음. 쓰기는 `.ae-tmp`에 쓴 뒤 교체 |
| `AEShare.share` | 공유 시트 |
| `AEPick.open` | 파일 선택 → 문서 폴더 밖이면 종류 폴더(`HWP/`, `HWPX/`)로 복사하고 이름 반환 |
| `AEPrint.printPdf` | 시스템 인쇄 창 |
| `AEApp.version/ping/openUrl` | |
| `AEAi.get/set/export` | AI 설정. `export`가 `{provider, providers:{id:{apiKey,model}}}` 를 주면 웹이 메모리에서 `ai-settings.json`을 만들고 **편집기가 AI 서비스를 웹 뷰에서 직접 호출** (키가 웹 뷰로 넘어감 — AllEditor와 같은 방식) |
| `AEStorage.info/set` | 저장 위치 정보·변경 (`kind`: icloud/local/custom, `copy`) |
| `AEDictation.*` | 빈 응답. 받아쓰기는 앱의 마이크 버튼이 직접 함 |

**문서 경로.** 웹은 문서를 `/Documents/<폴더>/<이름>` 으로 부르고, 호스트는 그것을 "현재 문서 폴더"(`Storage.documents`) 아래 `<폴더>/<이름>` 으로 풉니다. `.hwp`는 `HWP/`, `.hwpx`는 `HWPX/`. 편집기 열기 URL: `office://localhost/hwp/index.html?open=/Documents/HWPX/문서.hwpx` (+ `&import=1` : 밖에서 가져온 .hwp 복사본 → 편집기가 **.hwpx로 변환해 저장**. .hwp를 정확히 쓸 수 없어서이며 AllEditor와 같은 정책).

**받아쓰기.** 마이크 버튼 → `AEDictation`(음성 인식) → 끝나면 `window.postMessage({type:'ae-dictation-insert', text}, '*')` → 웹의 `dictation-insert.ts`가 포커스된 입력 칸(없으면 마지막 칸)에 글자를 넣음.

**설정 열기.** 편집기의 "AI 설정" 링크는 부모 창에 `ae-open-settings` 를 보냅니다(여기선 부모가 자기 자신). 주입한 스크립트가 그 메시지를 받아 네이티브 설정 화면을 엽니다(`WKScriptMessageHandler` "iosHWP").

**저장 위치(`Storage`).** Application Support/iosHWP 의 표식 파일 `.storage-location`(icloud|local|custom), `.storage-bookmark`(다른 폴더), `.icloud-documents`(지금 쓰는 경로). 시작할 때 `Storage.setup()`가 선택을 폴더로 바꿈. 선택한 적이 없고 iCloud가 있으면 iCloud로 한 번 옮김. 위치를 바꾸면 `.storageChanged` 알림 → 목록과 편집기(WKWebView.reload)가 다시 읽음.

**문서에 AI 적용 (역할 분담).** AI 패널과 문서 도구(`ieum-agent` 플러그인, PC 한글 편집기의 skill)는 편집기 번들(`office/hwp`) 안에 있고 Swift로 다시 만들지 않는다(번들은 산출물). Swift는 이음오피스 모바일 앱의 네이티브 쪽 역할을 맡는다: `AIGuard.swift` — ① AI는 **기본 꺼짐**(설정의 "AI 사용" 스위치, `AIStore.enabled`). 꺼져 있으면 `AEAi.export`가 키를 주지 않고 AI 패널(`.ai-dock`, `button.ai-entry` 등)을 숨긴다. ② 페이지가 https 서비스로 본문 있는 요청(POST 등)을 처음 보낼 때 서비스마다 한 번 확인(JS `confirm` → 네이티브 알림), 취소하면 요청을 거절한다. 모든 프레임에 문서 시작 시 주입. 쓰기 전 백업(`Backup`)이 AI 편집 결과 저장의 안전망이다. 미확인: AI 패널이 export 키로 실제 호출하는지, 패널의 다른 진입점이 숨겨지는지, WKWebView에서 confirm이 fetch 스트리밍과 함께 동작하는지.

**홈과 탭 (AllEditor 홈과 같은 구성).** `HomeView.swift`: 브랜드 머리글, 새 한글 문서 카드, 파일 열기 카드(원래 위치에서 열기), 최근 문서(검색, 최신순·폴더별·종류별), 크레딧. `TabBar` + `Workspace.swift`: 위쪽 탭 막대(홈 + 열린 문서), 문서마다 편집기(WKWebView) 하나, 다른 탭의 편집기는 뒤에서 살아 있다. 같은 문서는 두 번 열지 않고 그 탭으로 간다. 경로가 있는 탭은 다음 실행 때 복원된다(저장 위치 정리 후). 탭을 닫으면 저장하지 않은 변경이 사라질 수 있어 확인을 묻는다. 열려 있는 문서의 이름 바꾸기·지우기는 막았다. 편집기의 ⌂ 버튼은 탭을 닫지 않고 홈 탭으로 간다. `Storage.setup`은 더 이상 문서를 iCloud로 자동 이동하지 않는다(이전 빌드가 이미 옮긴 기기는 iCloud 유지). **AI 연결 화면**(`AIConnectView.swift`)은 AllEditor 설정의 `renderAiConnect`와 같은 구성: 상태 줄, 제공자 카드 5 + 다른 제공자, 키·모델 입력, 키 만들기 ↗, 연결 확인(`AIKeyCheck`), 이 AI로 연결.

**AI 인터넷 도구 (웹 검색·주소 읽기).** 번들의 PC 앱 처리기(`ai:web-search`, `ai:read-url`, `ai:image-search`)는 들어 있으나 AllEditor shim이 `ai:internet-tools`에 고정 `false`로 답하고 `ai:confirm-addresses` 처리기가 없어 늘 막혀 있었다. `InternetTools.swift`: ① `BundlePatch` — `hwp/runtime.js`를 내줄 때 그 한 구문만 설정값(`AIStore.internetTools`, 설정의 "AI의 인터넷 도구 사용", 기본 꺼짐)과 네이티브 확인창으로 바꾼다(구문이 없으면 패치하지 않음, `office/` 파일은 그대로). ② `NetGuard` + `AEHttp/fetch` — 페이지가 다른 사이트를 CORS로 못 부르므로 AI 서비스가 아닌 https 사이트 요청은 앱이 대신 가져온다(공개 주소만, 리다이렉트도 검사, 응답 8 MB 상한, 스트리밍 없음). 검색은 번들 기본(키 없으면 DuckDuckGo). **시스템 입력 막대**(한/영·^ v·마이크)는 `WebViewInput.swift`로 숨긴다(WKContentView의 inputAccessoryView를 nil로 하는 하위 클래스 + inputAssistantItem 비우기) — 실기기 미확인, 한/영·마이크 알약은 iPadOS 시스템 UI라 안 사라질 수 있다(설정 › 일반 › 키보드).

**다른 문서로 만들기 (AI 패널의 칩).** 그때까지의 AI 작업이 적용된 **지금 문서를 새 파일로** 만든다(지시를 새로 묻지 않는다). 칩 → `BundlePatch`가 넣은 처리기 `generate-editor:open-for-current-tab`이 `{action:"generate"}`를 Swift로 보냄 → `RootView.startGenerate`: 편집기의 자기 저장(`window.__aeSave()`, `HwpWebController.saveNow`)을 기다린 뒤 → `Library.duplicate`가 "이름 사본.hwpx" 등을 만들어 새 탭으로 연다. 원본 파일은 읽기만 하지만, 편집기가 자동 저장을 켠 상태에서 AI가 고친 내용은 원본에도 이미 저장돼 있다(원본을 AI 작업 전으로 되돌리려면 설정 › 백업). 저장하지 않은 새 문서는 안내만 한다.

**복사·잘라내기·붙이기와 길게 누르기.** 페이지에는 `navigator.clipboard`가 없고 `execCommand("copy"|"cut"|"paste")`는 웹 뷰가 막아서 AI 답변의 복사 버튼도 편집기의 붙이기 버튼도 동작하지 않았다. `HwpWebController.clipboardScript`가 ① `navigator.clipboard`(writeText/readText/write)를 앱 클립보드(`UIPasteboard`)에 연결하고 ② `execCommand` 세 가지를 키보드 단축키와 같은 `copy`/`cut`/`paste` 이벤트로 바꿔 편집기의 기존 처리기가 앱 클립보드로 읽고 쓰게 한다(붙이기는 `iosHWPAsync` 답변형 메시지로 클립보드를 읽음) ③ 편집기는 문서를 캔버스에 그려서 시스템 복사 메뉴가 안 뜨므로, 캔버스를 0.55초 길게 누르면(Pencil·움직임·입력창은 제외) 앱이 `UIEditMenuInteraction`으로 복사/잘라내기/붙이기/모두 선택 메뉴를 띄운다. 모두 선택은 Cmd+A 키 이벤트를 보내는 방식이라 미확인. 시스템 입력 막대의 한/영·마이크 알약은 `WebViewInput.swift`로 숨기려 했으나 iPadOS 시스템 UI라 남을 수 있다. 저장·이름 바꾸기·앱 전환 때의 저장도 같은 `__aeSave`(변경이 있을 때만 `__aeDirty`로 확인)를 쓴다.

**탭 이름 길게 눌러 파일 이름 바꾸기.** 탭 제목을 0.5초 이상 누르면 이름 입력창(`RootView.askRename`). 순서가 중요하다: ① 편집기가 자기 저장(`__aeSave`)을 끝내게 하고, 편집기를 `about:blank`로 보낸 뒤 ② 1초 뒤 `Library.renameDocument`가 파일을 코디네이터로 옮기고(확장자·종류 유지) ③ 탭 경로를 새 이름으로 바꾸고 `HwpWebController.reopen`으로 새 경로를 연다. 실패하면 옛 경로로 다시 연다. 원래 위치에서 연 외부 파일은 그 폴더에 쓸 권한이 없어 거절하고 파일 앱 안내를 보인다. 저장하지 않은 새 문서도 거절. 미확인: ①의 저장이 페이지 이탈 중에 끝나는지(안 끝나면 저장하지 않은 변경이 사라진다 — 입력창 문구로 경고).

**Apple Pencil = 마우스.** 편집기는 입력을 마우스 이벤트(`mousedown/move/up`)로 받는데 iOS는 탭에만 마우스 이벤트를 만들고 드래그에는 만들지 않으며 Pencil은 스크롤시킨다(그래서 문서 안 드래그 선택, 그림·표 크기 핸들 조절이 안 됐다). `HwpWebController.pencilScript`(모든 프레임, 문서 시작 시 주입): 문서 영역(`#scroll-container`, 핸들이 그려지는 곳)이나 `canvas`(눈금자)에서 시작한 **Pencil 터치**(`touchType==='stylus'`)를 `mousedown/mousemove/mouseup/click`(+`dblclick`, 연속 탭은 `detail` 증가)으로 바꾸고 스크롤은 막는다. Pencil의 포인터 이벤트는 `pointerType`을 `mouse`로 읽히게 한다(눈금자 핀은 mouse일 때만 시작). 손가락은 건드리지 않아 스크롤은 손가락이 한다. 리본·AI 패널·입력창 위의 Pencil 터치는 그대로(원래 탭 동작), PDF 펜(`.pdf-page`가 있을 때)도 건드리지 않는다. **호버**: 화면에 닿지 않고 가까이 있는 Pencil(iPadOS 16.1+, 지원 기기·펜만)이 보내는 `pointermove`(버튼 0)를 프레임마다 한 번 `mousemove`(버튼 0)로 보내 편집기의 포인터 처리(핸들 위 커서, 아래 개체 판정)가 따라가게 한다. 이 이벤트들이 WebKit에서 실제로 오는지는 기기와 펜에 달려 있어 미확인(안 오면 호버 효과만 없다). 미확인: 실제 기기에서의 핸들 드래그.

**손가락 선택과 진단 기록.** 번들의 편집기에는 **터치 선택도, 더블클릭 낱말 선택도 없다**(`dblclick` 처리기는 머리말·그림만 다룸; 글자 선택은 `mousedown→mousemove→mouseup` 드래그와 **키보드**뿐이고, 복사 명령 `edit:copy`와 복사 이벤트는 선택이 있을 때만 응답한다). 키보드 쪽은 구현돼 있다: iPad는 "mac"으로 인식되어 Option+←/→ = 낱말 이동, Shift를 더하면 낱말 선택, Command+A = 모두 선택. 그래서 `clipboardScript`가 `window.__iosSelectWord()`(Option+← 다음 Shift+Option+→ 키 이벤트를 편집기 입력창에 보냄)와 `__iosSelectAll()`을 만들고, ① 손가락을 0.55초 길게 누르면 그 자리에 캐럿을 놓고(mousedown/up) 낱말을 선택한 뒤 앱 메뉴(복사/잘라내기/붙이기/모두 선택)를 띄우고 ② Pencil 두 번 탭도 같은 방식으로 낱말을 선택한다(드래그는 마우스 이벤트로 선택). `window.__iosProbe()`는 편집기에 `copy` 이벤트를 보내 선택이 있는지(글자 수, 없으면 -1)만 알아본다(클립보드에는 쓰지 않음). **설정 › 진단 기록 보기**(`DiagLog.swift`; 줄을 누르면 그 줄, "전체 복사"로 전부 복사): 편집기의 `error`·`console.error/warn`·`unhandledrejection`과 앱의 복사·붙이기·Pencil 눌림/뗌(선택 글자수 포함)·길게 누름 기록(최근 400줄). 기기에서 동작이 이상할 때 먼저 볼 곳. 기기 기록(빌드 51)으로 확인된 것: Pencil 눌림·두 번 탭(낱말)·끌기 선택은 모두 선택 글자수가 양수로 나오고, 클립보드 쓰기(`글+서식`)와 붙이기도 성공한다. 남은 간헐 실패: 손가락 길게 누른 직후 `메뉴: 복사`가 `처리함=false`(편집기가 선택 없음)가 되는 경우 — 손가락을 뗄 때 iOS가 만드는 탭(mousedown)이 선택을 지운다는 가설. 대응: 길게 누른 뒤의 `touchend`를 `preventDefault`하고 900ms 동안 신뢰된(isTrusted) mousedown/mouseup/click/dblclick을 막으며, 그래도 편집기가 선택 없음이라 하면 `__iosProbe`가 선택 직후 저장한 글(60초 이내, 이후 신뢰된 mousedown·keydown이 없을 때)을 복사한다. 기기에서 `길게 누른 뒤 손가락을 뗄 때의 …을 막음` 줄이 보이면 가설이 맞은 것.

**[확정 원인] 도구 상자의 오려두기·복사하기·붙이기 단추는 처음부터 죽어 있었다.** `studio/index.html`에서 이 세 단추는 `<button class="tb-btn" title="복사하기 (Ctrl+C)">`로 `data-cmd`가 없고, 편집기 JS의 단추 연결 코드(`.tb-btn[data-cmd]`)가 이들을 잡지 못하며 다른 곳에서도 연결하지 않는다(실제 명령 `edit:cut|copy|paste`는 메뉴 항목과 키보드 단축키에만 연결). 기기 기록이 이를 보였다: `도구 모음 터치: 닿은 요소 button.tb-btn "복사하기 (Ctrl+C)"`에 `[data-cmd]`가 없었다. 같은 모양으로 `data-cmd`가 없는 단추는 글머리표·찾기 메뉴(분할 단추 코드가 따로 다룰 수 있음)뿐이다. 대응: `rbCmd()`가 단추 안의 아이콘(`.icon-copy/.icon-cut/.icon-paste`)으로 이 세 단추를 찾아 `execCommand`(검증된 경로)로 실행한다. 메뉴 항목(`data-cmd="edit:*"`)도 같은 함수가 처리. 아래의 `data-cmd` 기반 설명은 이 사실을 알기 전의 것이다.

**리본의 복사·잘라내기·붙이기 단추 (이전 설명).** 이 단추들(`.tb-btn[data-cmd]`)은 `mousedown`에서 `dispatch`하고 `click`은 키보드(`detail===0`)만 받는다. 기기 진단에서 리본으로 누른 복사·붙이기가 우리 `execCommand` 연결에 한 번도 오지 않았다(메뉴·길게 누르기 경로는 동작). 터치 탭이 이 `mousedown` 경로에 왜 안 들어가는지는 소스만으로 미확인이라, `clipboardScript`가 `edit:copy|cut|paste` 단추의 터치/펜 탭(`pointerdown`→`pointerup`, 12px 이내)을 직접 받아 `execCommand`(복사 이벤트를 편집기 입력창에 보내는 검증된 경로)로 실행하고, 같은 탭의 편집기 `mousedown/mouseup/click`은 800ms 동안 막아 두 번 실행되지 않게 한다. 진짜 마우스는 그대로 편집기가 처리. 진단 기록: `리본 눌림: edit:copy (touch)`(비활성 표시 포함), `리본 copy → 앱이 직접 실행`. 다른 리본 단추는 건드리지 않는다.

**Pencil 선택 뒤 메뉴, 도구 모음 진단.** 빌드 54 기록: 손가락 길게 누르기→메뉴 복사→붙이기가 반복 성공, `길게 누른 뒤 손가락을 뗄 때의 mousedown/mouseup/click을 막음`이 실제로 찍힘(가설 확인), Pencil 끌기(16자)·두 번 탭(5자) 선택도 성공. 그러나 리본 단추를 눌렀다는 `리본 눌림` 줄은 한 줄도 없었다(눌러 봤는지는 불명). 문제: Pencil로 범위를 고른 뒤 손가락 길게 누르기는 선택을 낱말 하나로 바꾸므로 Pencil 범위를 복사할 길이 리본뿐이었다 → Pencil로 끌거나 두 번 탭해 선택이 생기면(`__iosProbe`>0) 뗀 자리에 앱 메뉴(복사/잘라내기/붙이기/모두 선택)가 바로 뜬다(`pencilScript`). 리본의 "홈" 탭에서 보이는 오려 두기·복사하기·붙이기는 새 리본이 아니라 기존 `#icon-toolbar`의 `.tb-btn[data-cmd]`이고 `mousedown`에서 명령을 실행한다(`click`은 `detail===0`인 키보드용). 빌드 54 기록에는 그 단추의 `리본 눌림`이 없었다(포인터 이벤트의 대상이 단추가 아니었거나 눌러 보지 않았을 가능성). 그래서 `clipboardScript`는 ① 포인터 경로(`pointerdown`→`pointerup`)에 더해 ② **손가락이 닿은 좌표의 요소**(`document.elementFromPoint`)로 단추를 찾는 터치 경로(`touchstart`→`touchend`, 12px 이내)로도 복사·잘라내기·붙이기를 실행한다(한 번 누름에 한 번만: 600ms 안의 중복 무시). 진단 기록: `도구 모음 터치: 닿은 요소 <요소> [data-cmd] "title" / 이벤트 대상 <요소> @x,y (Pencil)`(도구 모음 영역의 모든 터치), `리본 copy → 앱이 직접 실행 (포인터|터치)`.

**리본·도구 모음 탭 보정.** 리본/도구 모음 단추는 명령을 `mousedown`에서 실행하는데, iOS는 탭을 항상 마우스 이벤트로 바꾸지는 않는다(페이지가 포인터 도착에 반응하면 첫 탭을 "마우스 올림"으로만 보고 눌림을 보내지 않는 알려진 동작). `clipboardScript` 2c: `#menu-bar,#icon-toolbar,#style-bar,#ae-ribbon,.ae-sub-pop,.menu-dropdown` 안의 탭(12px·600ms 이내)이 끝나고 260ms 안에 신뢰된 `mousedown`이 안 오면 앱이 그 자리 요소에 `mousedown/mouseup/click`을 보내고(진단: `도구 모음 탭이 마우스 눌림이 되지 않아 앱이 대신 보냄`), 늦게 온 진짜 이벤트는 800ms 동안 막아 두 번 실행을 피한다. 입력창·select·편집 가능 요소는 제외. 복사·붙이기 단추는 먼저 직접 경로(`ribbonAct`)가 처리한다.

**Pencil = 마우스 (전체 화면).** `pencilScript`(모든 프레임): ① 문서(`#scroll-container`·눈금자): Pencil 터치를 `mousedown/move/up/click(dblclick)`으로 바꾼다. **누름은 0.5초 보류**한다 — 가만히 들고 있으면 마우스 오른쪽 클릭처럼 앱 메뉴(복사/잘라내기/붙이기/모두 선택)를 띄우고 **선택을 유지**한다(선택이 없으면 먼저 캐럿을 놓음). 탭은 뗄 때, 끌기는 6px 움직일 때 누름을 보낸다. 끌기·두 번 탭으로 선택이 생기면 뗀 자리에 메뉴. ② 그 밖(AI 패널의 글, 입력창): 글 위를 끌면 마우스처럼 선택(`caretRangeFromPoint`+`Selection.extend`, 스크롤 안 함), 가만히 들고 있으면 메뉴, 두 번 탭은 낱말 선택(입력창은 `setSelectionRange`, 글은 `Selection.modify`)+메뉴. 입력창의 단순 탭·끌기는 시스템에 맡긴다(포커스·캐럿·Scribble). 단추·링크·도구 모음·PDF 페이지는 건드리지 않는다. 메뉴 요청은 `{action:'editmenu',x,y,ctx:'editor'|'dom'}`이고 `HwpWebController.menuOnPage`가 ctx를 기억해 메뉴 동작을 가른다: `editor` → `execCommand`(편집기), `dom` → `__iosDomCopy/Paste/SelectAll`(`clipboardScript` 2a; 입력창 선택·`getSelection()` 글 복사, 입력창에 `insertText`로 붙이기). 손가락은 건드리지 않는다. **이 변경은 CI가 막힌 동안 올려 Swift가 컴파일 검증되지 않았다**(메뉴 코드의 작은 변경) — CI가 돌아오면 가장 먼저 확인할 것.

**하단 한/영 막대가 화면을 줄이던 것.** 하드웨어 키보드가 있을 때 입력창에 포커스가 가면 iPadOS가 하단에 한/영·단축 막대(키보드 영역)를 띄우고, SwiftUI가 그만큼 편집기(`HwpScreen`) 높이를 줄였다(화면 하단의 검은 띠). `RootView`에서 `HwpScreen`에 `.ignoresSafeArea([.container, .keyboard], edges: .bottom)`를 주어 줄이지 않는다 — 막대는 편집기 위에 떠 있게 된다(막대 자체는 iPadOS의 것이라 모양·위치는 못 바꾼다). 독립 소프트 키보드가 올라올 때의 가림은 WebKit이 포커스된 입력을 스크롤해 보이게 하는 것에 맡긴다(미확인).

**서식 막대(굵게·기울임·밑줄·취소선·정렬 `.sb-btn`).** 이 단추들은 `data-cmd`는 없지만 편집기가 id로 연결한다(`StyleBar.setupFormatButtons`: `mousedown` → `preventDefault` + `dispatch("format:*")`, `click`은 키보드용). 기기 기록(빌드 66)에서 단추 터치마다 iOS가 신뢰된 `mousedown`을 보냈고(앱의 대신 누름이 필요 없었음) 오류도 없었다. 서식은 **글이 선택돼 있을 때만 그 글에** 보이고, 선택이 없으면 앞으로 입력할 글에만 적용돼 화면 변화가 없으며, 같은 단추를 짝수 번 누르면 켜졌다 꺼진다. 진단 기록에 `도구 모음 터치: … · 눌렀을 때 선택 글자수 N`과 `서식 단추 btn-italic 눌린 뒤: 클래스 "…" · 선택 글자수 N`(350ms 뒤)을 남겨 선택 유무와 단추 상태 변화를 구분한다.

**낱말 선택이 줄바꿈을 먹던 문제와 마우스 오른쪽 클릭.** (사용자 보고: Apple Pencil 두 번 탭 뒤 붙이기를 하면 앞의 Enter가 지워져 줄이 한 줄 당겨짐.) `__iosSelectWord(x,y)`는 Option+←, Shift+Option+→로 낱말을 고르는데, 문단 맨 앞이나 빈 곳에서는 키가 문단 경계를 넘어 선택에 줄바꿈이 들어간다. 이제 90ms 뒤 `selText()`(편집기에 `copy` 이벤트를 보내 얻는 선택 글)에 `\r \n U+2028/2029`가 있거나 공백뿐이면 선택을 취소하고 (x,y)에 mousedown/up으로 캐럿만 되돌린다(진단: `낱말 선택 취소: …`). 붙이기 진단에는 붙인 글의 앞 30자와 줄바꿈 유무가 남는다. 진짜 마우스·트랙패드의 오른쪽 클릭은 iOS 기본 메뉴와 편집기 자체 메뉴가 겹쳐 뜨고 둘 다 안 됐다 → `clipboardScript` 2d: 문서 영역의 신뢰된 `contextmenu`를 `preventDefault`+`stopImmediatePropagation`으로 막고 앱 메뉴(`ctx:'editor'`) 하나만 띄운다(AI 패널·입력창은 시스템 메뉴 유지). **Swift 문자열 리터럴 주의**: 스크립트 안의 정규식 백슬래시는 `\\S`, `\\r`처럼 두 겹으로 써야 한다(한 겹 `\S`·`\u2028`은 Swift 컴파일 오류). 올리기 전에 이스케이프 검사를 돌릴 것.

**그림 삽입 흐름과 배치 모드.** `insert:image`는 ① 떨어진 `<input type=file accept=image/…>`를 `click()`해 파일 선택창을 열고 ② `change`에서 파일을 읽어 `enterImagePlacementMode`로 들어간다 — 이때 `#scroll-container`의 `style.cursor`가 `crosshair`가 되고, **문서 위를 탭하거나 끌어야** 그림이 들어간다(글상자·도형·다각형·연결선 배치 모드도 같은 커서). Pencil 마우스 변환의 "누름 0.5초 보류 + 길게 누르면 팝업"이 배치 모드에서 위치를 잡느라 멈추면 팝업이 떠서 그림이 안 들어갈 수 있었다 → `pencilScript.startEditor`가 `crosshair`를 보면 누름을 바로 보내고 팝업·두 번 탭 낱말 선택을 끈다(진단: `Pencil 눌림 … [배치 모드]`). 진단에 `파일 선택창 열기: accept …, 사용자 동작 …`, `파일 선택됨: 이름 형식 크기`, `파일 선택 취소`, `배치 모드 켜짐/꺼짐`이 남아 어느 단계에서 끊기는지 알 수 있다.

## 3. 알려진 위험 (실기기에서 먼저 볼 것, 위험한 순서)

1. **사용자 지정 스킴의 POST 본문.** `WKURLSchemeTask.request.httpBody`는 `fetch`의 본문이 비어 올 수 있어 `httpBodyStream`도 읽도록 했지만(`OfficeScheme.body(of:)`) 실기기에서 검증 못 했습니다. 큰 문서를 저장해 파일이 온전한지 먼저 확인할 것. 도착하지 않으면 청크/쿼리 방식(`writeFileRaw` 대신)으로 바꿔야 합니다. (AllEditor의 Tauri/wry는 되는 것으로 확인됨 — 같은 WebKit 경로)
2. **편집기가 아예 안 뜨거나 하얀 화면.** 가능한 원인: 번들 경로(`Bundle.main/office`)가 폴더 참조로 안 들어감(`project.yml`의 `type: folder`), 웹 번들이 기대하는 다른 경로 요청(404), 콘텐츠 보안 정책, wasm MIME. Mac Safari › 개발자용 › (기기) 웹 인스펙터로 콘솔·네트워크를 볼 것 (`isInspectable` 켜 둠, iOS 16.4+). 404는 `OfficeScheme.staticFile`이 `not found: <경로>`로 답함.
3. **iCloud.** 무료 개인 개발자 계정은 iCloud 컨테이너를 못 씀 → `iosHWP.entitlements`가 서명에서 거절될 수 있음(그 경우 entitlements 줄을 빼고 이 기기 모드만). 유료 계정이면 Xcode가 컨테이너 `iCloud.com.mrnoh99.ioshwp`를 자동 등록. 시뮬레이터에서는 iCloud가 안 되고 이 기기 폴더로 동작해야 정상.
4. **받아쓰기.** 마이크·음성 인식 권한 문구는 Info.plist에 있음. 한국어 인식 가능 여부는 기기 설정에 따름.
5. **AI.** 키체인 저장 → 웹이 `export`로 받음. 편집기의 AI 패널이 키를 읽어 서비스를 부르는지는 미확인. CORS는 웹 뷰 정책에 달려 있음(AllEditor 앱에서는 됨).
6. **IME.** 한글 입력(조합 중 글자)이 편집기(웹 뷰 안 `rhwp-studio`)에서 정상인지 — AllEditor iPad 앱에서는 사용 중이라 같을 것으로 예상.

## 4. 이 앱에 **없는** 것 (AllEditor에는 있음)

PDF 렌더(`AEPdf`), 홈/탭/설정 웹 화면 전체(대신 네이티브 목록·설정), 진단 정보 화면, 문서 위치 외 설정(작성자, 테마, 언어 …), 프린터 IP 직접 인쇄(`directPrint`), "iosHWP로 열기"는 `.hwp/.hwpx`만, 문서 종류 변환(워드 등)·다른 편집기 전부. 필요하면 AllEditor의 같은 이름 파일을 참고해 옮길 것.

## 5. 다음 할 일 (우선순위)

0. 백업 화면: 설정 › 백업 보기·복원(`BackupsView.swift`). 백업마다 원래 위치 메모(`.json`)를 함께 두고(`Backup.swift`), 복원은 지금 내용을 먼저 백업한 뒤 원래 자리에 쓴다(외부 파일은 제자리 쓰기). 메모 없는 옛 백업은 내보내기만 된다.
0. `.hwp` 저장 보정을 Swift로 옮김(방법 B, ieumoffice `src-tauri/src/hwp/` 참고). 1단계 `HwpContainer.swift`(OLE2 읽기, FileHeader 판정, 암호·배포용 .hwp 저장 거절), 2단계 `HwpRecords.swift`(raw deflate + 레코드 파싱), 3단계 `CompoundWriter.swift`(OLE2 쓰기) + `HwpFixes.swift`(구역 꼬리·미지 필드 종류 복원). `OfficeScheme.write`가 덮어쓰기 직전의 파일을 기준으로 보정하고, 되읽기 검증이 실패하면 편집기가 쓴 바이트를 그대로 저장한다. 알고리즘은 이음 샘플 .hwp 13개로 Python에서 검증(쓰기는 olefile로도 읽힘, 꼬리 복원은 3개에서 구역 바이트 일치). Swift 코드는 CI 컴파일만 확인, 실기기 미확인. 아직: 탭 폭·미리보기 갱신(엔진 측정값 필요), HWPX 암호 판정.

1. 사용자가 실기기에서 §3을 확인하고 §6에 결과를 적는다. 실패가 나오면 위험 순서대로 원인을 좁힌다.
2. 앱 아이콘 교체(지금은 임시 그림), 앱 이름·번들 id·Team·버전 정리, 개인정보 설명.
3. 편집기 ⌂ 말고도 앱 전환·종료 때 저장이 되는지(웹의 `pagehide`/`visibilitychange` 저장 핸들러에 의존) 확인하고, 필요하면 `sceneWillResignActive`에서 `evaluateJavaScript("window.__aeFlush && __aeFlush()")` 호출.
4. 목록 화면 다듬기(폴더별 보기, 검색, 최근 순서 등), 새 문서 만들기 흐름 점검.
5. 웹 번들 갱신: AllEditor를 받아 `node scripts/build-web.mjs` 로 빌드한 뒤 AllEditor의 `office/hwp`, `office/wasm`, `office/ui-fonts`, `office/licenses` 를 이 저장소의 `office/` 에 덮어쓴다 (이음오피스 @ c2013b5fddde6c0fb5591a2a37729618a23074b1). 큰 파일이 많아 커밋이 커짐(가장 큰 것 28 MB wasm — GitHub 100 MB 제한 이하).
6. 정리: AllEditor와 갈라진 사본이므로, 편집기 동작(저장 정책, 변환)을 고치려면 AllEditor의 `shim/runtime/*` 를 고쳐 다시 빌드하는 것이 원칙(여기 `office/`는 산출물이므로 직접 고치지 말 것).

## 6. 실기기 결과 기록 (여기에 이어서 적는다)

2026-12-01, iPad 실기기(Xcode 직접 빌드, main = 060ea45 코드). 사용자 보고와 설정 › 진단 기록으로 확인한 것:

- **동작 확인됨**: 편집기가 뜨고 문서를 열고 저장한다(탭, 새 문서). AI 도우미가 `export`로 받은 키로 응답한다(Claude). 손가락 길게 누르기로 낱말 선택 → 앱 메뉴의 복사·잘라내기·붙이기·모두 선택. Pencil 끌기·두 번 탭 선택(선택 글자수 기록). 클립보드 쓰기(글+서식)와 붙이기. **도구 상자의 복사하기·붙이기 단추(2026-12-01 사용자: "copy and paste 작동한다")**.
- **고친 원인들**: ① `navigator.clipboard` 없음(사용자 지정 주소 페이지) ② `execCommand("copy|cut|paste")`를 웹 뷰가 막음 ③ 편집기에는 터치/더블클릭 선택이 없고 키보드·마우스 드래그뿐 ④ 길게 누른 뒤 손가락을 뗄 때 iOS가 탭 이벤트를 만들어 선택을 지움 ⑤ 도구 상자의 오려두기·복사하기·붙이기 단추는 `data-cmd`가 없어 편집기에서 처음부터 연결돼 있지 않았음.
- **아직 미확인**: `.hwp` 저장 보정(꼬리·필드 복원)의 실제 효과와 한컴 한글에서 다시 열기, 원래 위치(외부 파일) 제자리 저장, 백업 복원, iCloud, 받아쓰기, AI 인터넷 도구, 다른 문서로 만들기, 탭 이름 바꾸기, Pencil 호버, 그림 핸들 조절, 시스템 입력 막대(한/영·마이크) 숨김.
- **CI**: 2026-12-01 14:37 이후 macOS 실행기를 받지 못해 모든 실행이 15분 뒤 취소됨(브랜치·main 모두, 코드 무관). 새 Swift 파일을 추가하는 변경은 봇이 Xcode 프로젝트를 갱신해야 하므로 CI가 돌아온 뒤에 올릴 것.

## 7. 작업 규칙·환경 메모

- 답변·커밋 설명은 한국어. **컴파일(CI)과 동작(실기기)을 구분해 보고**하고, 확인하지 않은 것을 "된다"고 쓰지 말 것.
- CI: `.github/workflows/ios.yml` — push마다 XcodeGen → xcodebuild(시뮬레이터) → main이면 생성물 커밋(봇). `.md`만 바꾼 push는 CI를 돌리지 않음. 결과 확인: `gh api repos/mrnoh99/iosHWP/actions/runs`. 실패 로그는 `…/actions/jobs/<id>/logs` 에서 `error:` 검색.
- 커밋 작성자는 `noreply@anthropic.com` / `Claude`, 꼬리말 `Co-Authored-By: …` `Claude-Session: …`.
- GitHub는 `gh api`(REST)만 됨. PR은 사용자가 요청하기 전에는 만들지 말 것.
- 이 개발 환경에는 Xcode/swiftc가 없어 Swift는 CI로만 컴파일됩니다. 한 번에 고칠 수 있는 오류는 모아서 고치고, CI 한 번이 약 3~5분.

## 8. 2026-12-04 갱신 — 12/1 이후 추가된 것 (최신 상태는 이 절이 우선)

**상태.** main은 CI(macOS 시뮬레이터 컴파일) 통과. 사용자는 iPad 실기기에서 Xcode로 main을 직접 빌드해 시험하고, 설정 › 진단 기록과 화면 캡처를 보낸다. **컴파일(CI)과 동작(실기기)을 구분해 보고할 것.** 이 환경에는 Xcode도 iPad도 없다.

**작업 규칙(사용자 지시).** 답변은 한국어·결과 먼저·확인한 것과 못 한 것 구분 / 개발 브랜치 `claude/gracious-ritchie-y35380` / PR은 요청 전 만들지 않음 / CI 통과 후 main에 병합(요청: "ci 확인하고 main에 병합해라") / 이 저장소(`mrnoh99/iosHWP`)만 수정, `AllEditor`·`ieumoffice`는 읽기 전용 참고 / 커밋 꼬리말 `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>` + `Claude-Session: …`. **병합 요령**: main과 브랜치 모두 봇이 "CI: generated Xcode project"를 올리므로 push가 거절되면 `git fetch` → `git merge` 후 `iosHWP.xcodeproj/project.pbxproj` 충돌은 `git checkout --theirs`로 풀고 다시 push. 새 Swift 파일을 추가하면 CI가 프로젝트를 다시 만든다.

**12/1 이후 추가·변경(코드 위치)**
| 영역 | 내용 | 파일 | 확인 |
|---|---|---|---|
| 쓰기 안전 | `WriteGate`(lost/left/readOnly), 화면 잃음 시 쓰기 차단+[다시 열기], 보기 전용 잠금(탭별), 저장·닫기 흐름, 변경 있을 때만 묻는 닫기 확인 | `HwpWebController.swift`, `OfficeScheme.swift`, `iosHWPApp.swift`, `HomeView.swift`, `Workspace.swift`, `docs/decisions/0001-write-safety.md` | 닫기 확인은 기기 확인, 나머지 미확인 |
| 메모리 | 탭당 약 330MB 측정(수동 CI `ios-smoke.yml`), 권고: Canvas2D만 쓰기·숨은 탭 엔진 해제(미구현) | `.github/workflows/ios-smoke.yml`, `docs/decisions/0002-memory-measurement.md` | 측정만 |
| 그림 삽입 | 카메라·사진 사용 설명 키, 손가락·Pencil 배치, 떨림 24px 문턱, 비율 유지 끌기, 캐럿 위치 삽입, 어두운 문서에서 그림 쪽 배경 보정 | `HwpWebController.swift`, `project.yml` | 캐럿 삽입·글자 가독성 기기 확인 |
| **그림 마스크(Keynote식)** | 그림 선택 시 `▭ 마스크` → 전체 화면 편집기(틀 안에서 사진 끌기·핀치/막대 확대, 노랑 점으로 틀 조절, 완료/취소/원래대로). 원본은 그대로 두고 자르기값·크기만 바꾼다(다시 열어 고칠 수 있음, 실행 취소 됨) | `PictureMask.swift` (`StudioPatch` + 스크립트) | **사용자: "마스크 좋다"(기기 확인)** |
| **그림 배치 메뉴** | `⇆ 배치`: 어울림·빽빽하게·자리 차지·글 앞·글 뒤·글자처럼. 새 그림 기본은 **어울림**. 한 번에 하나(0.6초)·마지막에 다시 그리기 | `PictureMask.swift` | 로그로 동작 확인, 빠른 연속 변경 시 겹침은 수정 후 미확인 |
| 손가락 그림 이동 | 선택된 그림을 손가락으로 끌어 이동. "글자처럼 취급" 그림은 처음 끌 때 풀어 준다 | `PictureMask.swift` | 미확인 |
| **표 편집 시트** | 표 안에서 `▦ 표`: 줄·칸 추가/삭제, 셀 합치기·나누기, 너비·높이 같게, 셀 속성, 표 지우기(두 번 확인), 손가락 셀 범위 선택 | `TableSheet.swift` | 미확인 |
| 저장 보호 | 다른 이름 저장이 **이미 있는 다른 문서를 덮어쓰지 않음**(열린 문서·이 편집기가 만든 문서만 쓴다). 저장 이름이 바뀌면 **탭의 경로·제목이 따라감**(`hostDocumentMoved`) | `OfficeScheme.swift`, `HwpWebController.swift`, `iosHWPApp.swift` | 탭 이름 따라가기: 사용자 보고로 수정, 재확인 필요 |
| 외부 열기 | 시작 중 들어온 파일은 문서 폴더 준비 후 열고, 열 수 없으면 안내창 | `iosHWPApp.swift` | 미확인 |
| 키보드 | 하단 도킹 키보드가 올라오면 웹 뷰 높이를 줄이고, 키보드 동안 스크롤 오프셋을 0으로 되돌림 | `HwpWebController.swift` | 미확인 |
| 메뉴 | 다운로드(blob 링크)·내보내기는 공유창으로, 인쇄는 iPad 인쇄창으로 | `HwpWebController.swift` | 미확인 |
| 안내 | 개체 속성 창이 열려 있으면 `⇆ 배치`·`▭ 마스크`·`▦ 표` 버튼을 숨긴다 | `PictureMask.swift`, `TableSheet.swift` | 수정 후 미확인 |

**편집기 번들·엔진에 관한 확인된 사실(새 기능이 의존)**
- 스튜디오 번들(`office/hwp/studio/assets/index-*.js`)은 엔진·입력 처리기를 클로저에 숨긴다. `window.rhwpStudio`에는 `notifySaved`·`links`·`forms`·`fonts`·`plugins`만 있다. 그래서 `OfficeScheme.staticFile`이 번들을 내줄 때 `window.rhwpStudio={notifySaved:o=>tI(o),` 앞에 `window.__iosStudio={get wasm(){return M},get input(){return q},get bus(){return U}};`를 끼워 넣는다(`StudioPatch`, 앵커가 없으면 그대로 둔다). **번들을 갱신하면 변수명(M·q·U·tI)이 바뀔 수 있어 앵커를 다시 찾아야 한다.**
- `window.rhwpStudio.plugins`(`D3` 클래스)는 `execute(id, params, {allowDialog:true})`·`isEnabled(id)`·`listCommands()`를 준다. 표 명령은 `table:insert-row-above|below`, `table:insert-col-left|right`, `table:delete-row|col`, `table:cell-merge|split`, `table:cell-width-equal|height-equal`, `table:cell-props`, `table:delete`.
- 그림: 선택 ref = `input.cursor.getSelectedPictureRef()`(`sec, ppi, ci, type, cellPath, headerFooter`). 속성 읽기 `wasm.getPictureProperties(sec,ppi,ci)`, 쓰기 `wasm.setPictureProperties(sec,ppi,ci,patch)`(부분 patch 가능). 변경은 `input.executeOperation({kind:"snapshot",operationType:"objectProps",operation:()=>{…; return input.getCursorPosition()}})`로 감싸야 실행 취소가 된다. 원본 바이트: `wasm.getControlImageData(sec,ppi,ci,"[]")`(래퍼 인자 순서 주의: 셀 경로가 마지막), 형식 `getControlImageMime`.
- 자르기 값 `cropLeft/Top/Right/Bottom`은 `cropExtentWidth/Height`(원본 크기) 기준으로 **잘려 나간 여백**(hwpunit). 보이는 크기는 `width/height`이며, 크기를 바꿀 땐 둘을 함께 줘야 늘어나지 않는다.
- 배치: `textWrap` = `Square`(어울림)·`Tight`·`TopAndBottom`(자리 차지)·`BehindText`·`InFrontOfText`. `treatAsChar:true`면 끌어서 옮길 수 없다(편집기가 무시). 개체 속성 창의 배치 단추 순서는 자리 차지·어울림·(빽빽)·글 뒤·글 앞이고, "자리 차지"를 고르면 가로 기준이 `TakePlace`가 된다.
- 조판부호가 어울림 배치에서 줄마다 `[그림]`을 여러 번 그려 보이는 현상은 실제 그림이 여러 개인 것이 아닐 수 있다(로그로는 삽입 1회). 엔진 재현 실패, 원인 미확정.
- 로컬 엔진 시험: 번들의 `rhwp.js`/`rhwp_bg.wasm`을 Node에서 `initSync`로 불러(`globalThis.measureTextWidth`를 흉내) 문서를 만들고 속성·SVG를 확인할 수 있다(저장소 밖 임시 스크립트).

**함정**
- Swift 여러 줄 문자열 안의 JS는 백슬래시를 두 겹으로 쓰거나 **원시 문자열(`#"""…"""#`)** 을 쓴다(`PictureMask.swift`·`TableSheet.swift`는 원시 문자열). 올리기 전에 스크립트를 파일로 뽑아 `node --check`로 문법을 확인할 것.
- 큰 문자열 사이를 파이썬으로 잘라 바꿀 때 함수를 통째로 지우지 않았는지 확인할 것(배치 메뉴를 넣다가 기본 배치 함수가 사라져 한동안 동작하지 않았음).
- 안 보이거나 안 되면 설정 › 진단 기록의 `마스크`·`그림 선택`·`그림 배치`·`표 명령` 줄을 먼저 본다.

**열린 일**
1. 위 표의 "미확인"을 실기기에서 확인(특히 손가락 그림 이동, 표 시트, 키보드 고정, 외부 열기, 빠른 배치 변경 뒤 글 겹침, 조판부호 `[그림]` 반복).
2. 개체 속성 창이 iPad에서 오른쪽이 잘려 `설정` 버튼이 반쯤 보이는 경우가 있었다(Mac 이음오피스 화면 캡처) — 우리 앱에서 재현되면 창 폭 보정.
3. 메모리: Canvas2D 전용·숨은 탭 엔진 해제(미구현). 입력 안전장치를 이음오피스처럼 입력창 단위로 보강, 시뮬레이터 자동 검증 추가.
4. 이음오피스 비교·포크 보류 결정은 `docs/porting-to-ieumoffice.md` 끝의 "포크 판단" 참고.

## 9. 2026-12-09 이음오피스 스토어 등록 (참고)

이음오피스 iOS 앱이 한국 App Store(id6840882729, v1.0.1)에 올라왔다. 사용자 확인: 그림·표 삽입은 메뉴만 있고 동작 안 함. 포크는 계속 보류. 자세한 내용과 재확인 항목은 `docs/porting-to-ieumoffice.md` §9.
