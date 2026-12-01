# iosHWP

iPad / iPhone 한글(HWP · HWPX) 문서 앱. AllEditor의 한글 편집기(이음오피스 한글 편집기 + rhwp 엔진)를 단독 앱으로 떼어 낸 것입니다.

Developed by JaiSung NOH MD 2026

## 구성

- `office/` — AllEditor가 만든 한글 편집기 웹 앱(`hwp/`), 공용 wasm, UI 글꼴, 라이선스. 앱 번들에 `office/` 폴더 그대로 들어갑니다.
- `iosHWP/OfficeScheme.swift` — 웹 뷰가 쓰는 `office://` 스킴: 번들 파일을 주고, `POST office://localhost/__ae/<plugin>/<method>` 로 오는 기기 호출(파일 읽기·쓰기·목록·이름 바꾸기·지우기, 공유, 파일 열기, 인쇄, 링크 열기)을 Swift로 처리합니다. AllEditor의 Tauri 앱(`office.rs`)과 같은 약속입니다.
- `iosHWP/HwpWebController.swift` — WKWebView에 편집기를 띄우고 alert/confirm/prompt, 공유 시트, 파일 선택, 인쇄를 연결합니다. 편집기의 ⌂ 버튼은 목록으로 돌아갑니다.
- `iosHWP/iosHWPApp.swift`, `Library.swift` — 문서 목록(Documents 폴더의 .hwp/.hwpx), 새 문서, 파일 열기, 이름 바꾸기, 지우기, "iosHWP로 열기".

## Xcode에서 열기 (Mac)

```bash
git clone https://github.com/mrnoh99/iosHWP.git
open iosHWP/iosHWP.xcodeproj
```

`iosHWP.xcodeproj`는 CI(`.github/workflows/ios.yml`)가 `project.yml`(XcodeGen)에서 만들어 main에 올립니다(빌드가 통과한 뒤).
직접 만들려면 `brew install xcodegen && xcodegen generate`. Signing의 Team을 고르면 기기에서 실행됩니다. iOS 16 이상.

## 인수인계

상태·계획·알려진 한계는 `HANDOFF.md`.
