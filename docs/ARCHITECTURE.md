# Fix4me 아키텍처 (Mac 앱 + iPhone 키보드)

포커스된 입력창을 **클릭 없이 단축키 한 번으로** 교정하는 macOS 앱과, 쓰던 자리에서 고치는 iPhone 교정 키보드. 본인 전용(배포 안 함).

## 흐름

```
⌥ 두 번 (두 번째를 뗄 때) 또는 ⌃⌥F (Carbon 전역 단축키) — 설정에서 고른 하나만 동작
  → AXText.focused()        앞 앱의 포커스 요소·값·선택 범위 (Chrome/Electron 은 접근성 트리 강제 활성화 후 재시도)
  → TextScope.plan()        선택 영역 우선. 자동 = 바뀐 섹션(최대 8개), 없으면 커서 섹션 / 커서 섹션 / 모든 섹션
  → CorrectionService       미리 준비한 결과(이미 고친 문장 + 새로 쓴 부분)가 있으면 즉시, 보내 둔 요청이면 이어받음, 없으면 섹션 통째로
  → OpenRouterClient        anthropic/claude-haiku-5.5 (BYOK), 강도별 지시문(캐시, 512토큰 이상) + 사전(캐시 밖),
                            생각 단계는 다시 쓰기만, provider.sort=latency, session_id, {"corrected": ...} JSON, 요청별 토큰 기록
  → CorrectionParser        JSON 추출 + 길이 비율로 "대답/번역" 응답 차단
  → 스냅샷 대조              기다리는 동안 문단이 바뀌었으면 쓰지 않음
  → TextDiff.edits          줄 수가 같으면 바뀐 줄만, 다르면 한 구간 (안 바뀐 줄의 서식·멘션 보존)
  → AXText.replace()        뒤에서부터. 줄 선택으로 위치를 맞춤 → **선택된 글 = 원문** 확인(앞뒤 줄바꿈 개수까지) → 쓰기(웹은 붙여넣기) → 글 전체가 예상과 같을 때만 성공
  → HUD                     입력창 바깥의 한 줄 "✓ N곳 ⌃⌥Z" (1.5초, 마우스를 올리면 바뀐 내용을 펼침)
⌃⌥Z → 같은 입력창·같은 자리에 교정 결과가 그대로 있을 때만 원문으로 되돌림

미리 교정 (0.3초마다 감시)
  → 바뀐 섹션에서 이미 고친 문장(잠금)을 뺀 덩어리
  → 끝난 문장으로 끝나면 1.2초, 쓰는 중이면 3초 멈춘 뒤 덩어리를 통째로 전송 (다시 쓰기는 미리 안 함)
  → 모든 덩어리가 준비되면 왼쪽 막대 · 고친 적 없는 앱은 요청 30번 뒤 쉼 · 제외 앱·꺼짐이면 아무것도 안 보냄

붙여넣기 교정 (설정 창, 교정 강도·끄기와 무관)
  → 붙여 넣으면 칸을 비우고 새로 받아 마지막 강도로 바로 고침 (이전 원문은 잊음) · 칸에서 쓰는 중이면 그 자리에 넣기만
  → [문법 교정] [문장 개선] [다시 쓰기] 또는 ⌘↩(마지막 버튼)
       손대지 않은 결과가 보이는 중이면 원문에서 다시, 손으로 고쳤으면 그 글 그대로
  → 8,000자 초과·키처럼 보이는 글은 보내지 않음
  → Sectioner 로 나눠 4개씩 동시에 CorrectionPipeline (다시 쓰기 = 교정 → 다시 쓰기, 보호 구역은 그대로)
       하나라도 실패하면 나머지를 취소하고 끝날 때까지 기다림 (다음 단계 요청을 보내지 않음)
  → 칸에 고친 글 + 바뀐 부분 옅은 초록 · 클립보드에 복사 · 교정 기록(켜져 있으면, 앱 이름 Fix4me)
  → 원문으로 = 칸과 클립보드 모두 원문, 기록은 되돌림으로
```

## 파일

Mac 앱 (`Fix4me/`):

| 경로 | 역할 |
|---|---|
| `App/main.swift`, `App/AppDelegate.swift` | 메뉴 막대 앱 수명주기, 단축키 등록, 설정 창, 연결 상태 받기 |
| `App/CorrectionController.swift` | 교정·되돌리기 전체 흐름 (MainActor, 동시 실행 1개) |
| `App/CorrectionService.swift` | 결과 캐시와 진행 중 요청 공유, 잠근 문장을 뺀 덩어리 단위(단축키는 전부 잠긴 섹션도 새로 보냄 `readySection`). '끄기'면 여기서 모든 요청을 막는다 |
| `App/Precomputer.swift` | 미리 교정: 0.3초마다 감시. 끝난 문장으로 끝나면 1.2초, 쓰는 중이면 3초 멈춘 뒤 섹션(이미 고친 문장은 빼고)을 통째로 보냄. 다시 쓰기는 미리 안 함. 분당 30건 상한 |
| `App/PasteCorrector.swift`, `UI/PasteTextBox.swift` | 설정 창의 붙여넣기 교정: 붙여 넣으면 마지막 강도로 바로, 또는 강도 버튼 셋으로 섹션별로 고쳐 칸에 보이고 클립보드에 복사, 원문으로 되돌리기. 붙여넣기를 구별하려고 NSTextView(`paste` 재정의, ⌘↩, 칸 전용 UndoManager) |
| `App/DevCommands.swift`, `App/Lab.swift`, `Core/Evaluation.swift` | 개발용 명령줄(`--compare`·`--evaluate`·`--usage` 등), 비용·판단기 실험(`--lab`, 집계만), 채점 기준 |
| `Core/AXText.swift` | Accessibility 읽기·쓰기·좌표, 붙여넣기 대체 경로(클립보드는 글이 바뀐 뒤 되돌림), 웹 목록 번호 자리 찾기(`listMarkers`). 쓰기 전 선택 확인은 `EditorText`. 결과: 성공·그대로(위치 확인 못함)·무시됨(붙여넣기를 안 받음)·어긋남 |
| `Core/EditWriter.swift` | 여러 곳을 뒤에서부터 쓰는 순서: 글이 예상과 다르면 멈추고, 위치를 확인하지 못한 곳만 건너뛴다(잇달아 3곳이면 그만둠) |
| `Core/WriteDiagnosis.swift` | 쓰기가 예상과 다를 때 위치·길이·줄바꿈 수·글자 종류만 `write` 기록에 (글 내용 없음) |
| `Core/DoubleTap.swift` | ⌥ 두 번 누르기 판정(순수 로직)과 시스템 전체 감시 (키를 가로채지 않음) |
| `Core/HotKeyCenter.swift` | Carbon `RegisterEventHotKey` 래퍼 |
| `Core/TextScope.swift` | 교정 범위 정하기(선택 > 바뀐 섹션 > 커서 섹션 / 모든 섹션), 처리한 문단 기준선 |
| `Core/FieldMemory.swift` | 최근 입력창 20개의 상태(메모리 전용)와 사용자의 입력/다른 글이 들어옴 구별 |
| `Core/AppRest.swift` | 고친 적 없는 앱은 저절로 쉬기(요청 30번) |
| `Core/PrecomputeFilter.swift`, `Core/Prefs.swift` | 보내지 않을 글 판정(비밀번호·검색창·키처럼 보이는 글), 설정값·제외 앱 |
| `Core/History.swift`, `UI/HistoryView.swift` | 교정 기록(기본 꺼짐, 이 Mac 에만, 30일)과 보기 창 |
| `Core/UsageLedger.swift` | 날짜별 합계 `usage.json`(요청·미리 교정·적용·캐시·추정 비용, 글 없음, 600) |
| `UI/Indicator.swift`, `Core/IndicatorLayout.swift` | 고칠 문단 왼쪽 막대(위치를 모르면 모서리 배지), 롤오버 미리보기(원문 취소선 + 고친 글, 적용/무시) |
| `UI/HUD.swift`, `Core/HUDLayout.swift` | 포커스를 빼앗지 않는 알림. 입력창 위 → 아래 → 안쪽 구석 → 화면 구석 |
| `UI/SettingsView.swift` | 설정 창 한 화면: 권한, 강도·범위 탭, 붙여넣기 교정, 단축키, 미리 교정, 개인 사전, 기록, 키와 연결 표시(연결됨·연결 안 됨·확인 전) |

Mac·iPhone 공용 (`Shared/`):

| 경로 | 역할 |
|---|---|
| `OpenRouterClient.swift` | 교정 요청 1회, 오류 원문(status·metadata.raw) 보존, 응답 상태를 연결 상태로 보고. 서버에 닿기 전 실패(-1004 등)만 한 번 다시, 오류 문구에 짧은 코드 |
| `CorrectionPipeline.swift` | 강도별 호출 순서. 다시 쓰기는 교정 → 다시 쓰기 (교정 결과는 캐시 공유, 분당 상한에는 2건으로 셈). 단축키·붙여넣기·iPhone 모두 이것을 거친다 |
| `CorrectionLevel.swift` | 교정 강도 — 손대는 범위로 나눔(문법 교정 = 틀린 글자, 문장 개선 = 문장 하나 안, 다시 쓰기 = 글 전체. 말투는 앞의 둘이 지키고 다시 쓰기는 높임만): 프롬프트 지시·생각 단계 여부·길이 범위·저장 |
| `CorrectionParser.swift` | JSON 추출 + 길이 비율로 "대답/번역" 응답 차단 |
| `CorrectionCache.swift` | 결과 캐시(메모리, 600개) |
| `Sectioner.swift` | 규칙만으로 섹션 나누기: 줄 종류 → 경계 3단계 → 크기 맞추기, 참고 문맥(가까운 제목 + 앞 덩어리) |
| `Sentences.swift` | 문장 나누기(보내는 때·고친 문장 잠금) |
| `TextDiff.swift`, `DiffText.swift` | 편집 계산(줄 단위·한 구간·단어 단위 조각), 미리보기·알림의 취소선/강조 글 |
| `EditorText.swift` | 입력창마다 다른 글·위치 표현 맞추기: 줄바꿈·빈 줄 보정, 선택 확인(`isSelection` 은 앞뒤 줄바꿈 개수까지, 줄 맞추기용 `isLineSelection` 은 뒤 넘침 허용), 넘침 줄이기(`overshoot`), 공백 끝 넓히기(`solidEdges`), 줄 끝 피하기(`offLineEnd`), 합쳐진 줄 알아보기(`lostBreak`), 목록 번호 피하기(`markerRanges`·`avoiding`·번호 빠진 줄 `isListLine`), 줄 맞추기 범위(`alignmentRange`) |
| `PersonalDictionary.swift` | 개인 사전: 프롬프트 지시 + 어긴 줄은 원문으로 |
| `Usage.swift` | 요청별 토큰(시스템 기록, 하루쯤), 연결 상태(`ConnectionResult`: 200 = 연결됨, 취소는 무시) |
| `Keychain.swift`, `SharedStore.swift` | API 키 저장(로그인 키체인), 설정 저장소(Mac = UserDefaults, iPhone = 공유 키체인 `KeychainSettings`) |

## iPhone 교정 키보드

글자판은 없다. 평소 키보드로 쓰고 🌐 로 Fix4me 를 연다. **문법 교정**은 열면 바로 고치고 쓰던 키보드로 돌아가고(고칠 곳이 없으면 잠깐 알리고 돌아감), **문장 개선·다시 쓰기**는 미리보기에서 적용을 누른다. 바로 다시 열면 되돌리기.

```
열림 → KeyboardSession.read()   커서를 옮기며 앞뒤를 읽고 제자리로 (섹션 경계·600자·14걸음까지)
     → KeyboardText.target()    선택한 글 > 커서가 있는 섹션 > 바로 앞 섹션
     → CorrectionPipeline       Mac 과 같은 교정 코드 (Shared)
     → 미리보기                  원문 취소선 + 고친 글
적용 → KeyboardSession.apply()  글이 그대로인지 → 옮긴 자리가 맞는지 → 바뀐 부분만 지우고 넣기 → 결과 확인
```

| 경로 | 역할 |
|---|---|
| `Shared/KeyboardDocument.swift` | 읽기·쓰기 로직 (`KeyboardProxy` 로 시험 가능, `Fix4meTests/KeyboardTests.swift`) |
| `Shared/LevelTab.swift` | 강도 탭(끄기 + 강도 셋), 껐다 켜도 강도를 기억. Mac 설정·iPhone 앱·키보드가 함께 쓴다 |
| `Shared/KeyboardModel.swift` | 키보드의 상태와 흐름 (자동 적용·되돌리기·닫힘 처리, `Fix4meTests/KeyboardModelTests.swift`) |
| `Fix4meiOS/Keyboard/` | 키보드 확장: 컨트롤러, 화면, 교정 요청(`KeyboardCorrector`) |
| `Fix4meiOS/App/` | 설정 앱: 키보드 켜기 안내, API 키, 강도, 개인 사전, 써 보기 |
| `Fix4meiOS/Support/` | Info.plist·entitlements (키체인 공유) |

- 키·강도·사전 모두 앱과 키보드가 공유하는 키체인에 둔다(`KeychainSettings`). 네트워크 때문에 **전체 접근 허용**이 필요하다.
- 기기 기록(Mac 의 Console 앱에서 iPhone 선택, 하위 시스템 `com.aib.fix4me`): `keyboard`(실패가 연 뒤·켠 뒤 몇 초였는지), `network`(다시 보냄). 글 없음.
- DEBUG 의 "가짜 교정"은 전송 없이 정해 둔 교정을 보여 준다(키 없이 화면 확인용).

iOS 실측(시뮬레이터 27.0):
- 커서 앞뒤 글은 문장 단위로 일부만 보이고, 문장·줄 끝에서는 뒤가 비어 보인다 → 한 칸 넘어가 본다.
- 커서 이동은 **UTF-16** 단위. 글자 수로 옮기면 이모지 가운데에 놓여 글이 `�` 로 깨져 보인다.
- 이동·삭제·입력의 결과는 **앱의 응답 전에 예측값으로 먼저 보인다(0ms)**. 실제 응답은 약 20ms 뒤 → 60ms 기다린 다음 확인한다.
- 키보드를 열 때마다 컨트롤러가 새로 만들어진다 → 되돌리기 정보는 프로세스에 둔다.
- 읽기는 짧은 글도 약 0.6초 (글의 양 끝인지 확인하느라 각 0.25초 기다림).

## 빌드

iPhone 설치 (TEAM·UDID 는 자기 것으로, 처음 한 번은 Xcode 에 Apple 계정 로그인 필요):

```bash
xcodebuild -project Fix4me.xcodeproj -scheme Fix4meiOS -configuration Release -destination 'generic/platform=iOS' -derivedDataPath build/iOSDevice -allowProvisioningUpdates DEVELOPMENT_TEAM=TEAM CODE_SIGN_STYLE=Automatic build
xcrun devicectl device install app --device UDID build/iOSDevice/Build/Products/Release-iphoneos/Fix4me.app
```

Mac:

```bash
./scripts/build.sh        # xcodegen → xcodebuild → Apple Development 인증서 서명 → dist/Fix4me.app
xcodebuild -project Fix4me.xcodeproj -scheme Fix4me -derivedDataPath build/DerivedData test   # 단위 시험 (2026-12-30 기준 210개)
xcodebuild -project Fix4me.xcodeproj -scheme Fix4meiOS -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build   # iPhone 쪽 컴파일만 확인 (서명 없이)
dist/Fix4me.app/Contents/MacOS/Fix4me --compare "비교할 문장"   # 세 강도 결과 비교 (개발용)
dist/Fix4me.app/Contents/MacOS/Fix4me --sections 파일               # LLM 없이 섹션 경계만 출력 (개발용)
dist/Fix4me.app/Contents/MacOS/Fix4me --evaluate eval/cases.jsonl --repeat 2   # 정해 둔 글로 채점
dist/Fix4me.app/Contents/MacOS/Fix4me --evaluate-history                      # 거절한 교정이 또 나오는지 (기록의 글을 다시 전송)
dist/Fix4me.app/Contents/MacOS/Fix4me --usage                                 # 날짜별 사용량 합계 (요청·미리 교정·적용·캐시·추정 비용)
dist/Fix4me.app/Contents/MacOS/Fix4me --cache-check                           # 강도별 지시문 토큰과 캐시 적중
dist/Fix4me.app/Contents/MacOS/Fix4me --lab / --compare-sentences --judge     # 비용·판단기·문장별 실험 (기록의 글을 전송, 집계만)
/usr/bin/log show --last 1d --predicate 'subsystem == "com.aib.fix4me" AND category == "usage"'   # 요청별 토큰·캐시 (글 없음)
/usr/bin/log show --last 1d --predicate 'subsystem == "com.aib.fix4me" AND category == "write"'   # 쓰기 진단 (mismatch·selection overshoot·joined lines·paste ignored, 글 없음)
```

- `Fix4me.xcodeproj` 는 `project.yml` 에서 생성 (커밋 안 함).
- 앱 아이콘은 `Fix4me/AppIcon.icon` (Icon Composer). 빌드가 macOS 26+ 용 Assets.car 와 예전 macOS 용 icns 를 함께 만든다.
- ad-hoc 서명은 빌드마다 서명 신원이 바뀌어 손쉬운 사용 권한이 풀린다 → 고정 인증서로 서명. 다른 인증서는 `FIX4ME_SIGN_ID`.
- 샌드박스 없음 (Accessibility·이벤트 게시가 필요해 Mac App Store 배포 불가 — 본인 전용이라 무관).
- `-only-testing:` 으로 시험 클래스를 고를 때 이름을 정확히 (`Fix4meTests/EditorTextTests`). 이름이 틀리면 시험 0개로 "성공"한다.
- `assets/` 는 커밋하지 않는다(로컬 작업용).

## 다음 단계

1. 실사용 확인: 웹 입력창(X·댓글 칸) 줄바꿈 수정, 붙여넣기 교정 칸, 연결 표시. 어긋나면 `write` 기록부터 본다
2. 비용 절감의 실제 효과 확인 (`--usage`: 요청 수·캐시 적중·적용률)
3. 앱별 쓰기 방식 기억 (AX 직접 쓰기가 안 되는 앱은 처음부터 붙여넣기)
4. iPhone 실기기 확인 (읽는 속도, 앱별 동작)
5. Apple 클라우드 모델(PCC) 재측정 — Small Business Program 승인과 권한 신청 대기 중

## 미리 교정 규칙

- 입력창에 **원래 있던 글은 보내지 않는다.** 포커스를 얻은 때의 글이 기준이고, 사용자가 바꾼 뒤부터 본다. 다른 앱에 다녀와도 기준을 기억한다. 같은 입력창에 다른 글이 통째로 들어오면(다른 메모·초안) 원래 있던 글로 본다.
- 보내지 않음: 비밀번호 입력(시스템 보안 입력 포함), 검색창, 브라우저 주소창, API 키처럼 보이는 글, 띄어쓰기 없는 영숫자 한 덩어리, 제외 앱(기본: 터미널·비밀번호 관리자·코드 편집기).
- 코드 블록·표·인용·구분선·주소만 있는 줄·서명은 섹션에서 빠지므로 보내지도 고치지도 않는다 (직접 선택하면 예외).
- 일부 문단만 고치면 그 문단만 처리된 것으로 본다 (`TextScope.baseline(_:adding:)`).

## 알려진 함정

- **웹 편집기(contenteditable·Draft.js)의 위치** (시험용 Chromium 실측): 글에는 줄바꿈을 넣어 주면서 위치에는 세지 않고, 빈 줄은 글에서 빼면서 위치에는 센다. 접근성 쓰기는 성공이라 답하고 무시한다(뒤에 있는 창에서 확인). 글자 위치(BoundsForRange)는 nil. → 선택된 글을 읽어 확인하고, 글 조각의 위치로 막대를 그린다.
  - 빈 줄이 글에서 빠지므로 **웹 편집기에서는 빈 줄로 섹션이 나뉘지 않는다.**
- **웹 입력창(X 등)의 선택은 줄바꿈 하나만큼 넘칠 수 있다** (2026-12-05 진단 기록으로 확정). 확인할 때 끝 줄바꿈을 지우고 비교하면 넘친 선택이 통과해, 붙여 넣는 순간 문단이 붙는다("같습니다.대부분은"). → 쓰기 직전 확인(`isSelection`)은 앞뒤 줄바꿈 개수까지 비교하고, 넘쳤으면 넘친 만큼 줄여서(`overshoot`, 앞뒤 모두) 다시 선택·확인한다. 그 앞의 줄 맞추기(`isLineSelection`)는 뒤 넘침만 받는다(시작 위치는 맞으므로). 앞으로 넘친 줄 선택은 시작이 어긋난 것이라 받지 않는다.
- **줄 끝에서 끝나는 선택은 아랫줄 시작에 잡힐 수 있다** (2026-12-08, X). 선택된 글은 같아 보여 확인을 통과하고 붙여 넣으면 줄이 합쳐진다 → 같은 끝 글자를 빼 줄 끝에 닿지 않게(`offLineEnd`), 줄 끝 공백은 원문대로 두고(`keepingLineEndSpaces`, `CorrectionService.correct`), 그래도 합쳐지면 줄바꿈을 양옆 글자 사이에 넣어 되살리고 다시 확인(`lostBreak`, `breakRepair`, `AXText.restoreBreak`). Slack 은 붙여 넣는 글 **끝**의 줄바꿈을 버린다.
- **Slack 번호 목록** (2026-12-21 실측): 글에는 번호가 붙어 읽히고(`1.팀원`) 위치도 번호를 세지만, 그 줄을 선택해 읽으면 번호가 빠지고, 선택 끝이 다음 번호 바로 앞이면 다음 항목 글까지 읽힌다. 번호 자체는 고를 수 없다. → 번호를 건드리는 편집은 빼고, 번호 바로 뒤를 지울 때는 왼쪽(번호)이 아니라 오른쪽 글자를 품고(`avoiding`), 줄 맞추기는 번호 빠진 줄도 받고(`isListLine`) 줄 끝 글자를 빼고 고른다(`alignmentRange`).
- **Slack 글머리표 목록** (2026-12-30 실측): ●는 `•` 가 아니라 앱 전용 아이콘 글자(U+E506)로 줄 머리에 붙어 읽히고(`AXList > 항목 > 첫 AXGroup`), AI 는 그 글자를 지운다. → 사설 영역 글자 하나도 목록 표시로 보고(`isListMarker`), 교정 결과의 줄 머리에 되돌려 놓는다(`keepingListGlyphs`, `CorrectionService.correct`). 줄 수가 바뀐 결과는 되돌리지 못한다.
- 막대가 안 뜨는 이유: `/usr/bin/log show --last 1d --predicate 'subsystem == "com.aib.fix4me" AND category == "status"'` (앱과 이유만, 글 내용 없음)

- **손쉬운 사용을 켰는데 "필요함"이 남는다는 보고 (2026-11-25, 원인 미확정)**: 항목 재허용·앱 재시작 뒤 정상. 실행 중 프로세스도 tccd 에서 허용 응답을 받았으므로 "프로세스가 옛 값을 붙잡는다"는 설명은 맞지 않는다.
- Dock 아이콘 표시(일반 앱): 메뉴 막대 아이콘은 노치·메뉴 막대 정리 앱에 가려질 수 있어서. 다시 열기(Dock 클릭·Spotlight)는 설정 창을 띄운다.
