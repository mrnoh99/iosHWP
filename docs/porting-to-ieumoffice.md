# iosHWP 기능을 이음오피스로 옮기기 위한 자료

작성: 2026-12-04. 이 문서는 **이음오피스 저장소를 수정하지 않고** 읽기만 한 결과로 쓴 것이다(`/home/user/pblsketch/ieumoffice`는 참고용 사본). 이음오피스에 제안하거나 포크할 때 바로 쓸 수 있게, 우리 앱에서 만든 기능을 하나씩 정리한다. 새 에이전트가 이 문서만 읽고 시작할 수 있어야 한다. 앱 전체 상태는 `HANDOFF.md`(특히 §8).

## 0. 전제

| | iosHWP (우리) | 이음오피스 모바일 |
|---|---|---|
| 껍데기 | Swift + WKWebView, iPad 전용 | Tauri 2 Mobile (Rust + TypeScript), 폰·태블릿, Android·iOS |
| HWP 편집 | AllEditor가 만든 스튜디오 번들(`office/hwp`, rhwp 엔진)을 그대로 실행 | 같은 계열 엔진 + **흐름 보기 자체 편집기**(`HwpMobileEditor`), 스튜디오 플러그인(`apps/hwp/studio-plugin/*.mjs`) |
| 라이선스 | (이 저장소 `LICENSE`) | Apache-2.0(`LICENSE`), 고지는 `NOTICE`. rhwp는 MIT, 글꼴 OFL |

- 우리 기능 대부분은 **편집기 번들(스튜디오)의 DOM·내부 객체**에 붙은 JS다. 이음오피스에 같은 스튜디오가 들어 있는 화면(페이지 보기)이면 이식이 쉽고, 흐름 보기 편집기에는 해당이 없다.
- 이음오피스에는 이미 스튜디오 플러그인 경로가 있다(`apps/hwp/studio-plugin/`, 예: `mobile-table-structure.mjs`가 `services.getInputHandler()`·`wasm`을 직접 쓴다). 우리처럼 번들에 한 줄을 끼울 필요가 없을 수 있다.
- **이 자료는 실기기 확인이 덜 된 상태다.** 마스크만 사용자가 "좋다"고 확인했다. 나머지는 CI 컴파일과 로그 수준.

## 1. 그림 마스크 (사각형 틀, Keynote 방식) — 이식 쉬움

- **무엇**: 그림 선택 시 `▭ 마스크` 버튼 → 전체 화면 편집기. 틀(노랑 선, 8개 점으로 크기 조절) 안에서 사진을 끌어 위치, 핀치(두 손가락) 또는 막대로 확대. 사진은 항상 틀을 덮는다. 완료하면 **원본 바이트는 그대로**, 자르기값과 그림 크기만 바뀐다. 다시 열면 현재 자르기에서 이어서 고칠 수 있고 실행 취소가 된다.
- **코드**: `iosHWP/PictureMask.swift`의 `PictureMask.script` 안 `openEditor()`.
- **엔진 의존**: `getPictureProperties`/`setPictureProperties`, `getControlImageData(sec,ppi,ci,"[]")`+`getControlImageMime`, `executeOperation` 래핑. 계산식: 틀 Fw×Fh, 사진 배율 s ≥ max(Fw/Ew, Fh/Eh), 위치 오프셋은 사진이 틀을 덮도록 제한 → `cropLeft=(fx-ix)/iw*Ew`, `cropRight=(ix+iw-(fx+fw))/iw*Ew`(위·아래 같음), 새 크기 `width=(Ew-cropL-cropR)*sx`(`sx = 현재 width/(Ew-cropL0-cropR0)`)로 비율 유지. 엔진은 Node에서 값 의미를 검증했다(`cropExtent*` 기준, hwpunit).
- **엔진 접근 방법**: 우리는 서빙 시 번들에 `window.__iosStudio`를 끼운다(`StudioPatch`). 이음오피스는 스튜디오 플러그인으로 `services.wasm`·`getInputHandler()`를 얻을 수 있다.
- **이식 시 주의**: 표 안·머리글·바닥글의 그림은 지원하지 않음(`setCellPicturePropertiesByPath` 등으로 확장 가능). 이음오피스 흐름 보기 편집기에는 이 개체 선택 상태가 없으므로 페이지 보기에서만 의미가 있다. 우리 UI는 JS 하나의 오버레이(CSS 직접 삽입)라 그대로 옮길 수 있다.

## 2. 그림 배치 메뉴와 기본 배치 — 이식 쉬움

- **무엇**: 그림 선택 시 `⇆ 배치` → 어울림, 빽빽하게, 자리 차지, 글 앞으로, 글 뒤로, 글자처럼 취급. **새 그림 기본은 어울림**(글자가 그림 옆을 감쌈). 한 번에 하나만 적용(0.6초), 마지막에 `document-changed`를 보내 다시 그린다(빠른 연속 변경 때 이전 그림이 남아 글이 겹쳐 보이는 현상 완화, 효과는 기기에서 미확인).
- **코드**: `PictureMask.swift`의 `openWrap()`·`defaultWrap()`·`redraw()`. 값 = `{treatAsChar:false,textWrap:'Square'|…}` 또는 `{treatAsChar:true}`.
- **기본 배치 트리거**: 그림 삽입 직후(배치 모드 종료 후 8초 안)에 선택된 그림에 한 번 적용. 이를 위해 `HwpWebController.swift`의 배치 모드 감시(`#scroll-container`의 `cursor==='crosshair'`)가 종료 시각 `window.__iosPlacedAt`을 남긴다. 이음오피스에서는 삽입 API가 직접 반환값(`insertPicture` → `{paraIdx,controlIdx}`)을 주므로 시각 추정 없이 바로 쓸 수 있다.
- **주의**: `treatAsChar`가 참이면 끌어서 옮길 수 없다. 개체 속성 창의 "본문과의 배치"와 같은 값이다(창의 단추 순서는 자리 차지·어울림·빽빽·글 뒤·글 앞).

## 3. 손가락 그림 이동 — 이식 쉬움

- **무엇**: 선택된 그림 위에서 손가락을 10px 넘게 끌면 마우스 이벤트(mousedown→mousemove→mouseup)로 바꿔 편집기의 이동 로직을 쓴다. 화면 스크롤은 막는다. "글자처럼 취급"이면 편집기가 이동을 무시하므로 처음 끌 때 자동으로 풀고(`treatAsChar:false, textWrap:'TopAndBottom', Para 기준, 오프셋 0`) 안내를 띄운다. Pencil의 합성 mousedown도 같은 방식으로 다룬다.
- **코드**: `PictureMask.swift`의 `pic()`·`floatIt()`·`fdrag` 처리.
- **스튜디오 내부 의존**: `input.findPictureBbox(ref)`, `input.viewportManager.getZoom()`, `input.virtualScroll.getPageAtPoint/getPageOffset/getPageLeftResolved`, `input.container.querySelector('#scroll-content')`. 편집기가 그림 이동을 시작하는 조건(선택된 그림의 bbox 안 마우스 누름, `treatAsChar` 거짓)을 그대로 따른다.

## 4. 표 편집 시트 — 이음오피스에는 이미 비슷한 기능이 있음

- **무엇**: 캐럿이 표 안일 때 `▦ 표` → 큰 단추 시트(줄·칸 추가/삭제, 셀 합치기·나누기, 너비·높이 같게, 셀 속성, 표 지우기). 명령은 편집기 레지스트리를 그대로 호출한다: `window.rhwpStudio.plugins.execute('table:…', undefined, {allowDialog:true})`, 활성 여부는 `isEnabled(id)`. 추가로 **손가락 셀 범위 선택**(켜 두고 끌면 mousedown/move/up을 보냄).
- **코드**: `iosHWP/TableSheet.swift`.
- **이음오피스와 비교**: 이음오피스는 12/2에 모바일 표 구조 편집(`mobile-table-structure.mjs`, 줄·칸 추가/삭제, 합치기·나누기, 같은 너비·높이, 터치 셀 블록 선택, 표 삭제)을 넣었다. 우리 시트를 옮길 이유는 적다. 손가락 셀 범위 선택 방식만 비교할 만하다.

## 5. 저장 안전(앱 쪽, Swift) — 이식하려면 Rust로 새로 만들어야 함

이 부분은 JS가 아니라 앱 쪽 코드여서 이음오피스(Tauri/Rust)에 그대로 옮길 수 없다. 동작만 정리한다.

- **다른 이름 저장이 이미 있는 다른 문서를 덮어쓰지 않음**: 편집기가 쓰는 대상이 (a) 처음 연 문서 (b) 이 편집기가 만들거나 이름을 바꾼 문서 중 하나가 아니고, 이미 내용이 있는 HWP/HWPX이면 거부하고 "같은 이름의 다른 문서가 이미 있어 덮어쓰지 않았습니다. 다른 이름으로 저장하세요."를 돌려준다(`OfficeScheme.write`의 `owned`). 이음오피스는 이와 별개로 PDF 삭제본이 원본을 덮지 못하게 하는 `forbidSameTarget` 보호가 있다.
- **저장 이름이 바뀌면 탭 이름 따라가기**: 편집기가 새 이름으로 저장하거나 이름을 바꾸면 앱이 탭 경로·제목을 갱신(`hostDocumentMoved`).
- **쓰기 게이트**: 화면을 잃었거나 떠나는 중이거나 보기 전용이면 어떤 쓰기도 파일에 닿지 않는다(`WriteGate`). 덮어쓰기 직전의 원본은 먼저 백업한다(`Backup.beforeOverwrite`). 암호·배포용 .hwp는 저장 거절. 이음오피스는 입력창 단위의 입력 닫기(문서 바꾸는 중·떠나는 중)가 더 세밀하다.
- **키보드**: 하단 도킹 키보드가 올라오면 웹 뷰 높이를 줄이고 스크롤 오프셋을 0으로 되돌려 편집기 머리글이 밀리지 않게 한다. 이음오피스도 같은 목적의 수정이 있다(12/3 `keyboard focus and tap shifting editor header`).
- **외부 열기**: 시작 중 들어온 파일은 준비 후 열고 실패하면 안내. 이음오피스도 입력 파일 URL·북마크 갱신을 넣었다.

## 6. 이식 순서 제안

1. 이음오피스를 아이패드·폰에서 직접 돌려 HWP 페이지 보기의 그림·표 동작을 확인한다(우리 기능이 이미 있는지 먼저 본다).
2. 그림 배치 메뉴(2) → 손가락 그림 이동(3) → 그림 마스크(1) 순으로 이음오피스의 스튜디오 플러그인 형태(`apps/hwp/studio-plugin/*.mjs`)로 옮긴다. 한 개씩 PR로 제안한다.
3. 옮길 때 이음오피스의 규칙(`CLAUDE.md`·`AGENTS.md`·`CONTRIBUTING.md`, 22개 언어 문구, e2e·시뮬레이터 검사)을 먼저 읽는다.
4. 우리 기능이 기기에서 충분히 확인된 뒤에 제안한다(지금은 마스크만 확인).

## 7. 포크 판단 (2026-12-04, 사용자 결정: 보류)

- 법적으로 가능(Apache-2.0: 고지·변경 표시 유지, 앱 이름·아이콘은 바꾸는 것이 안전). 기술적으로는 우리 앱을 버리고 이음오피스(Tauri)를 기반으로 삼는 것이어서 Swift 쪽 기능은 Rust로 다시 만들어야 한다.
- **보류 이유**: 이음오피스가 하루 수십 커밋으로 움직이고, iOS 실기기 검증(Apple Pencil·메모리·Swift 플러그인)이 남아 있다. 포크는 되돌리기 어렵고 위쪽 변경을 계속 합치는 비용이 크다.
- **다시 검토할 신호**: iOS 실기기 확인 항목이 대부분 해소 / TestFlight 실제 배포 / 하루 커밋 수 감소 / HWP 수정 소강. 최근 상태 확인은 `git fetch` 후 `git log origin/HEAD`로 볼 수 있다(참고 사본 경로는 위).
- 우리 기능이 이음오피스에 먼저 들어가면 포크 필요성이 더 줄어든다.

## 8. 그 밖의 비교 메모

- 이음오피스에만: Codemagic·TestFlight 자동 빌드·서명 문서(`docs/mobile-ios-signing.md`), 시뮬레이터 회귀 검사, 첫 실행 권한 안내, 문서 AI(읽기 전용 포함), 문서 열기 비밀번호 관리, PDF 영구 삭제, PPTX 발표자 노트, 스캔 등.
- 우리에게만(확인된 범위): 사각형 그림 마스크, 그림 배치 메뉴·기본 어울림, 손가락 그림 이동, 다른 이름 저장 보호·탭 이름 추적, 인쇄·다운로드의 iPad 공유창·인쇄창 연결. 이음오피스에 같은 기능이 있는지는 커밋 제목 수준에서만 확인했다.

## 9. 스토어 등록 확인 (2026-12-09, 사용자 보고 기반)

- 이음오피스 iPhone·iPad 앱이 한국 App Store에 등록됨(무료, 개발자 Junil Park, iPadOS 15 이상, 59.3 MB, id6840882729). 1.0.0은 12/8경, 1.0.1은 12/9 새벽. 평점은 리뷰 부족으로 미표시.
- 스토어 설명: HWP·HWPX·PDF·DOCX·엑셀·Markdown·HTML 열기·편집, EPUB·PPT는 보기만. 한글은 읽기 보기와 쪽 보기 전환. PDF 주석·합치기·추출, 폴더 본문 검색, 파일 앱·공유 메뉴 연동. 1.0.1: PDF 형광펜, 다른 앱에서 연 문서 최근 목록, 새 버전 알림.
- **사용자가 직접 써 본 결과: 그림 삽입과 표 삽입은 메뉴만 있고 동작하지 않음.** (페이지 내용은 읽었지만 앱 동작은 사용자 보고이며 이쪽에서 재현하지 않았다.)
- 판단: 성숙도 신호 중 "스토어 배포"는 충족, HWP 편집 핵심(그림·표)은 미충족 → 포크 보류 유지(§7).
- 다시 볼 것: 1.0.2 이후 "새로운 소식"에 그림·표 삽입 수정 여부, `docs/tracking/findings.md`의 iOS 실기기 항목 해소, 리뷰 축적. 스토어 확인은 `apps.apple.com/kr/app/id6840882729` 페이지(환경 허용 목록에 `apps.apple.com` 추가됨)에서 한다.
