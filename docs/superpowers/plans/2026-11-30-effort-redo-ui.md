# モデルとエフォート、作り直し、画面の改善 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CLI から取得したモデルとエフォートを選べるようにし、完了済みの作り直しと、承認したモックの画面(フォルダのドロップを含む)を実装する。

**Architecture:** 一覧の解析、実行できるかの判定、一覧の絞り込み、ドロップの検査は `STTCore` の純粋な関数にしてテストする。SwiftUI は `ContentView.swift` を上部・一覧・右側の3ファイルに分け、判定を呼ぶだけにする。エフォートは `ModelRef` に入れず、設定と完了の記録に別の項目として持つ(出力フォルダと完了の判定を変えないため)。

**Tech Stack:** Swift Package(tools 6.0、言語モード5、macOS 26)、SwiftUI、swift-testing

**Spec:** `docs/superpowers/specs/2026-11-30-effort-and-redo-design.md`(承認したモック: https://claude.ai/artifact/FhTrpqfxo4SHYZx95T4Q9o)

## Global Constraints

- モデル名とエフォートの一覧をコードに書かない。取得できなければ理由を表示し、固定の一覧で代用しない。
- 「既定」「default」の選択肢を出さない。選んだエフォートは必ず CLI に渡す。
- ログイン状態の応答はアカウントの情報を含むので、ログインの有無だけを読み、出力を保存、ログ出力、エラー文に含めない。調べられないときは後処理を止めない。
- 対象外の形式の一覧はコードに書かない(`UTType` で判定する)。
- Claude の問い合わせの応答は `models` だけを読む。標準出力を保存、ログ出力、エラー文に含めない(アカウント情報を含むため)。
- エフォートは出力フォルダ名と完了の判定に使わない。完了の記録には残す。
- 「完了済みも作り直す」は2つ(文字起こし用、校正・構成用)。保存せず、起動時はオフ。
- AI は API を使わず CLI の子プロセス。今の隔離の指定を外さない。
- ウィンドウの最小は 1080×720。OS の外観に従う(色を固定の16進で書かず、システムの色を使う)。
- 利用者向けの文言は日本語。ドロップと主ボタンの理由の文言は、このプランの表記をそのまま使う。
- テストは `swift test`。コマンドはサンドボックス外で実行する。コミット末尾は `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`。

## Review Focus

1. 古い CLI や通信の失敗で一覧が取れない、または形が違う → 理由を出して後処理を押せない。エラー文に標準出力(アカウント情報)が混ざらない。(Task 1)
2. 保存した設定のモデルが一覧にない(`default`、`gpt-6.2-sol` など) → 黙って別のモデルにせず「モデルを選んでください」。(Task 2)
3. 作り直しが途中で失敗する → 前の出力ファイルと完成品は残り、その項目は「失敗」になり、再試行できる。(Task 3)
4. 絞り込みや検索で隠れた項目にチェックが残る → 件数に含めて「N件を選択中」と出し、主ボタンの件数と実行対象が一致する。(Task 4)
5. シンボリックリンクや末尾の `/` で、対象と同じ場所を出力先にドロップする → 同じ場所として断る。(Task 5)

## File Structure

| ファイル | 役割 |
|---|---|
| `Sources/STTCore/AI/ModelCatalog.swift`(新規) | `AIModelOption`、各 CLI の一覧の解析、エフォートの初期値の規則 |
| `Sources/STTCore/AI/AIProvider.swift` | 検出。一覧の解析は `ModelCatalog.swift` へ移す |
| `Sources/STTCore/RunPlan.swift`(新規) | 主ボタンの対象と押せない理由、一覧の絞り込み |
| `Sources/STTCore/FolderDrop.swift`(新規) | ドロップの検査 |
| `Sources/STTCore/AI/LoginStatus.swift`(新規) | CLI のログイン状態 |
| `Sources/STTCore/MediaScanner.swift` | 走査。対象外の音声・動画も返す |
| `Sources/STTGUI/ContentView.swift` | 全体の組み立て、ドロップの受け皿、確認 |
| `Sources/STTGUI/HeaderBar.swift`、`ItemListView.swift`、`InspectorView.swift`(新規) | 上部、一覧と下の帯、右側 |

---

### Task 0: 変更前の実データの状態を記録する(R3、O4)

**Files:** リポジトリは変えない。検証プログラムは一時フォルダに置く。

- [ ] コードを変える前(基準のコミットを記録する)に、アプリの `TranscribeJob.isComplete`、`repetition`、`PostProcessJob.phases` を使うプログラムで、実データを読み取り専用で調べる。出力は、基準のコミット、完了の件数、要確認の件数、manifest にある AI の組ごとの、校正と構成が完了の項目番号。`$HOME/Library/Application Support/STT-GUI/r3-baseline.txt` に保存する。データフォルダには書き込まない

### Task 1: CLI からモデルとエフォートを取得する

**Files:** Create `Sources/STTCore/AI/ModelCatalog.swift`; Modify `AI/AIProvider.swift`; Test `Tests/STTCoreTests/ModelCatalogTests.swift`(`AIClientTests.swift` と `LocalAITests.swift` の古い一覧テストは置き換える)

**Interfaces — Produces:**
- `struct AIModelOption: Equatable, Sendable { id: String; label: String; efforts: [String]; defaultEffort: String? }`
- `AIModels.claude(initializeOutput: String) -> [AIModelOption]`
- `AIModels.codex(catalog: Data?, configTOML: String?) -> [AIModelOption]`
- `AIModels.agy(modelsOutput: String) -> [AIModelOption]`、`AIModels.ollama(listOutput: String) -> [AIModelOption]`
- `AIDetection.found(version: String, executable: URL, models: [AIModelOption])`
- `AIModels.claudeListArguments: [String]`、`AIModels.claudeListRequest: Data`

- [ ] **Step 1: 失敗するテストを書く**

```swift
@Test func Claudeの応答はmodelsだけを読みdefaultを除く() {
    let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"account":{"email":"x@example.com"},"models":[{"value":"default","resolvedModel":"c-o","displayName":"Default"},{"value":"sonnet","resolvedModel":"claude-sonnet-5-5","displayName":"Sonnet 5.5","supportsEffort":true,"supportedEffortLevels":["low","high"]},{"value":"claude-haiku-4-5-20251001","displayName":"Haiku 4.5"}]}}}"#
    #expect(AIModels.claude(initializeOutput: "noise\n" + line + "\n") == [
        AIModelOption(id: "sonnet", label: "sonnet(Sonnet 5.5)", efforts: ["low", "high"], defaultEffort: nil),
        AIModelOption(id: "claude-haiku-4-5-20251001", label: "claude-haiku-4-5-20251001(Haiku 4.5)", efforts: [], defaultEffort: nil)])
    #expect(AIModels.claude(initializeOutput: "{}") == [])
}
@Test func Codexは表示するモデルだけで設定のモデルを先頭にする() {
    let catalog = Data(#"{"models":[{"slug":"a","visibility":"list","default_reasoning_level":"low","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]},{"slug":"h","visibility":"hide"},{"slug":"b","visibility":"list","default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"medium"}]}]}"#.utf8)
    let options = AIModels.codex(catalog: catalog, configTOML: "model = \"b\"\n")
    #expect(options.map(\.id) == ["b", "a"])
    #expect(options[1] == AIModelOption(id: "a", label: "a", efforts: ["low", "high"], defaultEffort: "low"))
}
@Test func AGYとOllamaはエフォートなしでdefaultを足さない() {
    #expect(AIModels.agy(modelsOutput: "Fetching available models...\ng-high\tG (High)\n").map(\.id) == ["g-high"])
    #expect(AIModels.agy(modelsOutput: "") == [])
}
@Test func Claudeの検出は隔離の指定と問い合わせを渡す() async throws
//  FakeRunner: --version は 0、2回目は上の line を返す。
//  calls[1].arguments == AIModels.claudeListArguments(下の値)、calls[1].stdin == AIModels.claudeListRequest、currentDirectory != nil、timeout == 60
//  claudeListArguments == ["-p","--tools","","--setting-sources","","--safe-mode","--no-session-persistence","--input-format","stream-json","--output-format","stream-json","--verbose"]
//  claudeListRequest は {"type":"control_request","request_id":"models","request":{"subtype":"initialize"}} と改行
@Test func Codexの検出はdebugModelsを呼ぶ() async throws   // calls[1].arguments == ["debug","models"]
@Test func 一覧が取れなければ理由を返し出力を含めない() async throws
//  stdout に "x@example.com" を入れ、models なし / 終了コード1 の両方で .notFound(reason)。reason は "モデル一覧を取得できません" で始まり、"example.com" を含まない
```

- [ ] **Step 2:** `swift test --filter ModelCatalogTests` が型がないために失敗することを確認する
- [ ] **Step 3:** 実装する。ラベルは `value(displayName)`。`supportsEffort` が true のときだけ `supportedEffortLevels` を使う。検出は空の一時フォルダで実行する。`~/.codex/models_cache.json` の読み込みは削除する。`ModelSetupPrompt` など他の利用箇所は変えない。`AppModel` と `ContentView` は `.map(\.id)` でコンパイルを通すまでにする
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `CLIからモデルとエフォートを取得する`

### Task 2: エフォートを選んで渡し、記録する

**Files:** Modify `AI/ModelCatalog.swift`、`AI/AIClient.swift`、`Settings.swift`、`OutputStore.swift`、`Jobs/PostProcessJob.swift`、`Engines/MLXEngines.swift:158`; Test `ModelCatalogTests.swift`、`AIClientTests.swift`、`SettingsTests.swift`、`PostProcessJobTests.swift`、`MLXEngineTests.swift`

**Interfaces — Produces:**
- `EffortRule.resolve(_ current: String?, for option: AIModelOption?) -> String?`
- `EffortRule.blocker(model: String, effort: String?, options: [AIModelOption]) -> String?`
- `EffortRule.apply(model: String, current: String?, options: [AIModelOption]?) -> String?` — `options` が nil(取得前・取得失敗)か、`model` が一覧にないときは `current` をそのまま返す。それ以外は `resolve`(R1 の承認)
- `AIAsking.effort: String?`(拡張で既定 nil)、`AIClient.init(..., effort: String? = nil)`、`AIClient.invocation(provider:model:executable:prompt:workDirectory:effort:)`
- `AppSettings.proofreaderEffort: String?`、`structurerEffort: String?`、`structureSameAsProofread: Bool`(読み込み時に確定する。保存値がなければ「`proofreader` と `structurer` が同じ」。以後は設定を書き換えても計算し直さない。O1)、`AppSettings.usesSameStructure: Bool`(`structureSameAsProofread && proofreader != nil`)、`mutating AppSettings.syncStructure()`
- `StageRecord.effort: String?`、`StageRecord.redoError: String?`(R5。R3 の旧形式テストは、この2項目がない記録を対象にする)

- [ ] **Step 1: 失敗するテストを書く**

```swift
@Test func エフォートは対応していれば保ち違えば初期値に戻す() {
    let codex = AIModelOption(id: "a", label: "a", efforts: ["low","high"], defaultEffort: "low")
    let claude = AIModelOption(id: "s", label: "s", efforts: ["low","high"], defaultEffort: nil)
    let none = AIModelOption(id: "n", label: "n", efforts: [], defaultEffort: nil)
    #expect(EffortRule.resolve("high", for: codex) == "high")
    #expect(EffortRule.resolve("max", for: codex) == "low")
    #expect(EffortRule.resolve("max", for: claude) == nil)
    #expect(EffortRule.resolve("high", for: none) == nil)
}
@Test func 一覧が分からないときは保存したエフォートを変えない() {
    let codex = AIModelOption(id: "a", label: "a", efforts: ["low","high"], defaultEffort: "low")
    #expect(EffortRule.apply(model: "a", current: "high", options: nil) == "high")      // 取得前・取得失敗
    #expect(EffortRule.apply(model: "x", current: "high", options: [codex]) == "high")  // 一覧にないモデル
    #expect(EffortRule.apply(model: "a", current: "max", options: [codex]) == "low")
}
@Test func 一覧にないモデルと未選択のエフォートは実行できない() {
    // options = [claude]
    #expect(EffortRule.blocker(model: "default", effort: nil, options: [claude]) == "モデルを選んでください。")
    #expect(EffortRule.blocker(model: "s", effort: nil, options: [claude]) == "エフォートを選んでください。")
    #expect(EffortRule.blocker(model: "s", effort: "low", options: [claude]) == nil)
}
// AIClientTests:
//  claude + "high" → arguments に ["--effort","high"] が並ぶ。codex + "high" → "-c" の次が model_reasoning_effort="high" で、最後の引数は "-"
//  nil のとき、どちらも "--effort" と "-c" がない。agy/ollama/mlx は effort を渡しても引数が変わらない
// SettingsTests: 新しい項目がない古いJSONが読める。proofreader==structurer なら usesSameStructure、違えば false。
//  same のとき syncStructure() で structurer と structurerEffort が校正と同じになる。校正が nil なら構成を消さない
//  O1: 項目のない旧JSON(校正=構成)を読んだ後、proofreader を別のAIに変えて syncStructure() → 構成も追従する
// OutputStoreTests(R3・回帰): effort の項目がない manifest.json の固定の文字列(transcribe、proofread、structure の3件)を書き、
//  OutputStore で開いて、3件とも lastRecord が取れて effort == nil、同じ条件の matches が true。manifest.json.broken-* ができない
// PostProcessJobTests:
//  エフォートを low→high に変えて同じ job を実行 → .skipped で AI を呼ばない、出力先は同じ
//  実行した記録の effort が "high"(manifest を decode して確認)
// MLXEngineTests: Whisper のモデルがないとき models() == []
```

- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する。Claude は `--effort E`、Codex は `-c` と `model_reasoning_effort="E"` を `-` より前に置く。`OutputStore.matches` は `effort` を比べない。`askAI` の前に作る記録へ `ai.effort` を入れる
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `エフォートを選んでCLIに渡し記録する`

### Task 3: 完了済みの作り直し

**Files:** Modify `Jobs/TranscribeJob.swift`、`Jobs/PostProcessJob.swift`; Test `TranscribeJobTests.swift`、`PostProcessJobTests.swift`

**Interfaces — Produces:** `OutputStore.noteRedoFailure(output: URL, message: String) throws`(R5)、`TranscribeJob.redoError(for:) async -> String?`、`PostProcessJob.redoErrors(for:) async -> (proofread: String?, structure: String?)`、`TranscribeJob.process(_:redo: Bool = false, log:)`、`PostProcessJob.init(asr:proofreader:structurer:store:ocr:redo: Bool = false)`、`JobRunner.run(...)` が成功した項目(飛ばした項目を含む)のタイトルを `@discardableResult [String]` で返す、`RunPlan.remaining(targets: [String], succeeded: [String]) -> [String]`(R2。`RunPlan.swift` はこの Task で作る)。`Jobs/JobRunner.swift` と `RunPlan.swift` も変更する

- [ ] **Step 1: 失敗するテストを書く**
  - 文字起こし: 完了済みに `redo: true` → エンジンが2回呼ばれ、txt が新しい内容になる。`redo: false` → 呼ばれない
  - 文字起こし(R5): 完了済みに `redo: true` で失敗 → txt は前の内容のまま、`isComplete == true`、`lastRecord.state == .done`、`redoError` に理由。同じ項目を `redo: true` で成功 → `redoError == nil`
  - 文字起こし(R5): 未完了の項目の失敗 → 今までどおり failed で `redoError == nil`。キャンセル → 記録は変わらない
  - 後処理: 完了済みに `redo: true` → 校正と構成の AI がもう一度呼ばれ、完成品が上書きされる(手直しが消える)
  - 後処理: 構成「なし」で `redo: true` → 校正だけ。校正「なし」→ 構成だけ
  - JobRunner: 3件中2件目が失敗 → 戻り値は1件目と3件目。2件目で一括停止(`haltsBatch`)→ 1件目だけ。キャンセル → それまでに成功した分だけ
  - `RunPlan.remaining(targets: ["a","b","c"], succeeded: ["a"]) == ["b","c"]`、全件成功なら `[]`
  - 後処理(R5): `redo: true` で校正の AI が失敗 → 校正の出力と完成品は前の内容のまま、`phases(for:)` は校正も構成も done、校正の記録に `redoError`
  - 後処理(R5): `redo: true` で校正は成功し構成が失敗(新しい校正の内容が前と違う)→ 構成は failed、完成品は前の内容のまま
  - 後処理: 失敗の項目は、`redo` でも `JobRunner` には失敗として数える(ログと件数に出る。R2 の選び直しの対象)
- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する。`needsProofread = proofreader != nil && (redo || !done)`、`needsStructure = structurer != nil && (redo || needsProofread || !done)`
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `完了済みを作り直せるようにする`

### Task 4: 主ボタンの対象と理由、一覧の絞り込み

**Files:** Modify `Sources/STTCore/RunPlan.swift`(Task 3 で作成); Test `Tests/STTCoreTests/RunPlanTests.swift`

**Interfaces — Produces:**
- `struct ItemState: Sendable { transcribe, proofread, structure: ItemPhase?; repeated: Bool; hasDuplicate: Bool; transcribeRedoFailed: Bool; postRedoFailed: Bool }`
- `struct RunButton: Equatable { targets: [String]; title: String; blocker: String? }`
- `RunPlan.transcribe(checked: [(id: String, state: ItemState)], redo: Bool, isRunning: Bool, engineReady: Bool) -> RunButton`
- `RunPlan.postProcess(checked:, proofreadEnabled: Bool, structureEnabled: Bool, aiBlocker: String?, redo: Bool, isRunning: Bool) -> RunButton`
- `enum ListFilter: CaseIterable { case all, todo, attention, failed; func matches(_ state: ItemState, proofreadEnabled: Bool, structureEnabled: Bool) -> Bool }`

規則: 理由は上から最初に当たるもの。
文字起こし: 実行中「実行中は開始できません。」/ 0件「一覧で項目を選んでください。」/ エンジン「選択中の音声認識は使えません。」/ 対象なし「選んだ項目は文字起こし済みです。」。対象は、重複でなく、`redo` か未完了のもの。題は「N件を文字起こし」、押せないときは「文字起こしを開始」。
後処理: 実行中 / 0件 / 校正も構成も「なし」「校正か文章構成のAIを選んでください。」/ `aiBlocker` / 未完了の文字起こしを含む「文字起こしがまだの項目がN件あります。先に文字起こししてください。」/ 対象なし「選んだ項目は完了済みです。作り直す場合は「完了済みも作り直す」を選んでください。」。対象は、`redo` か、最後の工程(構成。なしなら校正)が `.done` でないもの(`.doneWithoutOCR` は対象)。題は「N件を校正・構成」、押せないときは「校正・構成を開始」。
絞り込み: todo は有効な工程のどれかが `.done`/`.doneWithoutOCR` でない。attention は `repeated`。failed はいずれかが `.failed` か、校正・構成が `.doneWithoutOCR`、または作り直しの失敗がある(R5)。

- [ ] **Step 1:** 上の規則を1行ずつ確かめるテストを書く。加えて、隠れた項目を含む `checked` の全件が `targets` の判定に入ること
- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `実行できる条件と一覧の絞り込み`

### Task 5: フォルダのドロップの検査

**Files:** Create `Sources/STTCore/FolderDrop.swift`; Test `Tests/STTCoreTests/FolderDropTests.swift`

**Interfaces — Produces:** `enum FolderDrop { enum Target { case input, output }; static func check(_ urls: [URL], as target: Target, input: URL?, isRunning: Bool) -> Result<URL, Rejection>; struct Rejection: Error, Equatable { message: String } }`

文言(この順で判定): 「実行中はフォルダを変更できません。停止してから指定してください。」「先に対象フォルダを指定してください。」(output で input が nil)「フォルダを1つだけドロップしてください。」「ファイルは指定できません。フォルダをドロップしてください。」「対象フォルダと同じ場所は、出力先にできません。」

- [ ] **Step 1:** 各文言のテストと、成功のテストを書く。同じ場所は、末尾の `/`、シンボリックリンク経由でも断る(`makeTempDir` で作る)
- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する。比較は `resolvingSymlinksInPath().standardizedFileURL.path` を NFC にして行う
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `フォルダのドロップを検査する`

### Task 5b: 対象外の音声・動画を知らせる

**Files:** Modify `Sources/STTCore/MediaScanner.swift`; Test `Tests/STTCoreTests/ScannerTests.swift`

**Interfaces — Produces:** `struct ScanResult: Equatable, Sendable { items: [MediaItem]; unsupported: [String] }`、`MediaScanner.scanAll(folder: URL, excluding: URL?) throws -> ScanResult`。今の `scan(folder:excluding:)` は `scanAll(...).items` を返す。`unsupported` は対象フォルダからの相対パス(NFC)を `localizedStandardCompare` で並べる

- [ ] **Step 1:** 失敗するテストを書く
  - `a.m4a`、`b.ogg`、`sub/c.avi`、`d.txt`、`e.srt`、`.hidden.ogg`、出力先の中の `f.ogg` を置く → `items` は `a` だけ、`unsupported == ["b.ogg", "sub/c.avi"]`
  - 対応する形式だけのフォルダ → `unsupported == []`。対象外だけのフォルダ → `items == []` で `unsupported` に出る
- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する。走査は1回。対応する拡張子でないファイルは、`UTType(filenameExtension:)` が `.audio` か `.movie` に準拠するときだけ `unsupported` に入れる
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `対象外の音声と動画を数える`

### Task 5c: ログインの状態を調べる

**Files:** Create `Sources/STTCore/AI/LoginStatus.swift`; Modify `Sources/STTCore/AI/AIProvider.swift`; Test `Tests/STTCoreTests/LoginStatusTests.swift`

**Interfaces — Consumes:** `CommandRunning`、`AIDetection`。**Produces:** `enum LoginState: Equatable, Sendable { case loggedIn, loggedOut, unknown, notRequired }`、`AIDetector.loginState(_ provider: AIProvider, executable: URL) async -> LoginState`(claude と codex)、`LoginState.agy(modelsResult: CommandResult) -> LoginState`(agy は一覧の取得の結果を使い、コマンドを重ねない。検出が失敗しても状態を返せるようにする)、`LoginState.blocker(for: AIProvider) -> String?`

- [ ] **Step 1:** 失敗するテストを書く(`FakeRunner`)
  - claude: 引数は `["auth","status"]`、stdin は空、制限時間 60。stdout `{"loggedIn":true,"email":"x@example.com"}` 終了0 → loggedIn。`{"loggedIn":false}` 終了1 → loggedOut。JSON でない、`loggedIn` がない、時間切れ、起動の失敗 → unknown
  - codex: 引数は `["login","status"]`。stderr `Logged in using ChatGPT` 終了0 → loggedIn。stderr `Not logged in` 終了1 → loggedOut。それ以外の組み合わせ → unknown。stdout に出ても同じ
  - `LoginState.agy`: 終了1で stderr に `Error: authentication required. Run 'agy' to log in, then retry.` → loggedOut。`not logged in`、`Not Signed In`(stdout でも)も loggedOut。終了0、通信エラーの終了1、時間切れ → unknown。終了0の出力に上の語があっても unknown
  - ollama と mlx → notRequired。コマンドを実行しない
  - agy の loggedOut の `blocker` は「AGYにログインしていません。ターミナルで agy を起動してログインしてから、「再確認」を押してください。」
  - `blocker`: loggedOut の claude は「Claude Codeにログインしていません。ターミナルで claude auth login を実行してから、「再確認」を押してください。」、codex は「Codexにログインしていません。ターミナルで codex login を実行してから、「再確認」を押してください。」。他の状態は nil
- [ ] **Step 2:** 失敗を確認する
- [ ] **Step 3:** 実装する。戻り値は `LoginState` だけにして、出力の文字列を外に出さない。AGY の一覧の取得が失敗して未ログインと判定した場合、画面は「一覧を取得できません」より「未ログイン」の理由を先に出す(`aiBlocker` の順を、AGY だけ `LoginState.blocker` → 一覧の理由にする)
- [ ] **Step 4:** `swift test` が全件通ることを確認する
- [ ] **Step 5:** コミット `CLIのログイン状態を調べる`

### Task 6: 画面

**Files:** Modify `STTGUI/ContentView.swift`、`STTGUI/AppModel.swift`; Create `STTGUI/HeaderBar.swift`、`ItemListView.swift`、`InspectorView.swift`

**Interfaces — Consumes:** Task 1〜5、5b、5c。**Produces(AppModel):** `redoTranscribe`、`redoPost`(`@Published`、保存しない)、`filter: ListFilter`、`query: String`、`effort(_ role) -> String?`、`selectEffort(_:for:)`、`modelOptions(_ role) -> [AIModelOption]`、`setSameStructure(_:)`、`transcribeButton: RunButton`、`postButton: RunButton`、`drop(_ urls: [URL], as: FolderDrop.Target)`

画面の内容は、設計書の「画面の配置」と「フォルダのドラッグ&ドロップ」のとおり。決めること:
- モデルや AI を変えたときと検出が終わったときに `EffortRule.apply` を適用して保存し、`syncStructure()` を呼ぶ。取得に失敗した AI には `options: nil` を渡す。検出が終わるまで後処理の `aiBlocker` は「モデル一覧を確認中です。」、失敗した AI は検出の理由を出す。エフォートを変えても `refreshPhases()` は呼ばない(完了の判定が変わらないため)。AI を選び直したとき、Codex は一覧の先頭、それ以外はモデル未選択(`""`、表示は「選択してください」)
- 検出は AI ごとに結果を反映し、後処理の `aiBlocker` は選んでいる AI だけを見る。`detectCLIs()` には `refreshPhases()` と同じ世代の確認を入れ、古い検出の結果は捨てる。再検出を始めたら古い `detections` は消す(O7)
- 接続テストも選んだエフォートで呼ぶ。`blocker` があるときは押せない
- 文字起こしの主ボタンは、`redoTranscribe` がオンで対象に完了済みがあるとき、確認「完了済みのN件も文字起こしし直しますか?」/ 本文「今の文字起こしは上書きします。手で直した内容は元に戻せません。作り直した項目の校正と構成は「未処理」になります。」/ ボタン「上書きして開始」(destructive)「キャンセル」
- 作り直しがオンの実行が終わったとき `RunPlan.remaining` が空でなければ、`checked` をその項目にして、ログに「残りN件を選択しました」を足す(R2)
- 対象外の音声・動画(Task 5b): 1件以上なら一覧の上に「対象外の音声・動画 N件」のボタンを出し、押すと相対パスの一覧をポップオーバーで出す(スクロールできる)。`rescan()` は `scanAll` を使う。項目が0件のときの文言は「音声も動画も見つかりません」のまま、このボタンも出す
- ログインの状態(Task 5c): 一覧の取得と同じときに調べ、O7 の世代の確認の対象にする。AI の欄に「● 検出」と並べて「● 未ログイン」(赤)か「ログイン状態は未確認」(灰)を出し、「再確認」で `detectCLIs()` を呼ぶ。後処理の `aiBlocker` は、一覧の理由 → `LoginState.blocker` → エフォートとモデルの順で最初のもの
- 作り直しの失敗の列、帯、「作り直しを再試行」は「R5 の実装」のとおり。文言もそのまま使う
- 後処理の開始前の確認: 送信先の説明は今のまま。作り直しがオンで対象に完了済みがあるときは、送信先に関係なく確認を出し、「完了済みのN件の校正・構成と完成品を上書きします。手で直した内容は元に戻せません。」を足す。両方あるときは1つの画面にまとめる(R4)。本文の組み立ては `PostProcessNotice.message(proofreader:structurer:overwriteCount: Int = 0) -> String?` にして、ローカルだけで N>0 なら上書きの文だけ、N=0 なら nil、外部ありで N>0 なら両方、をテストする。再試行は作り直しの切り替えを使わない(`redo: false`)
- 見出しのチェックは表示中の項目だけを変える。件数は隠れた項目も含む「N件を選択中」
- ドロップは `dropDestination(for: URL.self)`。画面にドラッグ中は上部より下に2つの受け皿を重ねる。上部の2つの欄は直接受ける。受け付けない理由は上部の下の帯に出し、「閉じる」で消す
- 一覧は `List` のまま。行は `.help` で失敗の理由の全文を出し、状態の列には VoiceOver 用に工程名を含むラベルを付ける
- 主な操作に `keyboardShortcut` は追加しない(今回の範囲外)

- [ ] **Step 1:** `AppModel` を Task 1〜5 の関数に差し替え、古い判定(`canPostProcess`、`selectedAIReady` の条件)を `RunPlan` と `EffortRule` に置き換える
- [ ] **Step 2:** 4つの View を書く。固定の色は使わず `.green`、`.orange`、`.red`、`.blue`、`.secondary` を使い、記号(✓ ! × ●)を併記する
- [ ] **Step 3:** `swift build` と `swift test` が通り、警告が増えていないことを確認する
- [ ] **Step 4:** コミット `画面を一覧と実行の設定に分ける`

**分割(O8):** Step 1(判定の差し替え)は、画面を分ける前に単独でビルドとテストを通してコミットする。見出しのチェックの切り替え(`RunPlan.toggleVisible(checked: Set<String>, visible: [String]) -> Set<String>`)と、作り直しの確認が要る件数(`RunPlan.overwriteCount`)は `STTCore` に置いてテストする。R2 で使う `redo` の値と対象は、実行を始めるときに固定する

### Task 7: 文書と実機の確認

**Files:** Modify `README.md`、親の設計書の「実装中の裁定と見送り」

- [ ] **Step 1:** README の使い方(モデルとエフォート、作り直し、ドロップ、画面)を更新する
- [ ] **Step 2a(R3):** Task 0 のプログラムを新しいコードでビルドし直して同じ内容を出し、`$HOME/Library/Application Support/STT-GUI/r3-baseline.txt` と一致しなければ、`.app` を作り直さずに止めて報告する
- [ ] **Step 2:** アプリが処理中でないことを確かめて終了し、`scripts/bundle.sh`、起動する
- [ ] **Step 3:** 画面を撮り、確認する: 257件の読み込み、Claude のモデルにバージョンが出る、エフォートの選択肢、絞り込みの件数、押せない理由、ログの開閉。AI を呼ばない操作だけにする。文字起こしは開始しない
- [ ] **Step 4:** ドロップは Finder からの実操作が必要なので、ユーザーに確認を頼む。Claude での後処理(文章が Anthropic に送られる)は、対象と件数を示してユーザーの了承を得てから、またはユーザーに実行してもらう。Codex のエフォートは実際の呼び出しをしていないので「未確認」と報告する
- [ ] **Step 5:** コミット `README`

---

# Engineering review record

Target: `docs/superpowers/plans/2026-11-30-effort-redo-ui.md`

## Scope record

feature answers: none asked to cut (すべてユーザーの要望か承認したモック); structure: A "Original arrangement" (D1 の回答); accepted scope: 計画の Task 1〜7、本体 15 ファイル(新規 6); pending remedies: none

Scope Challenge result: scope accepted as-is / No issues found.

REALITY: premise-table pass CLIの一覧取得は実機で確認済み(claude initialize、codex debug models)。unverified=1(AGYのモデルごとの--effort対応。使わない) docs/superpowers/plans/2026-11-30-effort-redo-ui.md:39
REALITY: already-done pass remoteがないためfetchは不可。git logに同じ機能のコミットはない(35b6adbまで) docs/superpowers/plans/2026-11-30-effort-redo-ui.md:5
REALITY: surface-check pass claude --effortはヘルプ、codex debug modelsは実行、model_reasoning_effortは型違いの値でキー名のエラーになり認識を確認。値がAPIに届くことは未確認 docs/superpowers/plans/2026-11-30-effort-redo-ui.md:112
REALITY: binding-decisions pass gstackの決定記録に該当なし。ユーザーの決定は設計書に記載 docs/superpowers/specs/2026-11-30-effort-and-redo-design.md:1
REALITY: numbers pass 計画の数値(1080×720、316pt、60秒)は設計書か実測の値 docs/superpowers/plans/2026-11-30-effort-redo-ui.md:19
REALITY: deferred-asks pass 課題管理の起票はない。設計書の要望はTask 1〜7に対応 docs/superpowers/specs/2026-11-30-effort-and-redo-design.md:1
REALITY: pr-count pass remoteがなくPRは作らない。1つのブランチ docs/superpowers/plans/2026-11-30-effort-redo-ui.md:1

## Decision ledger

### R1: モデル一覧が分からないときの保存済みエフォートの扱い
Finding: 1, CRITICAL, confidence 8/10, この計画 Task 6「モデルや AI を変えたときと検出が終わったときに EffortRule.resolve を適用して保存し」と Task 2 `EffortRule.resolve(_ current: String?, for option: AIModelOption?) -> String?`, plan-eng-review
Plan baseline: 検出が終わるたびに resolve を適用して保存する(original proposal)
Runtime evidence: 未実装。今の `AppModel.detectCLIs()` は失敗すると `.notFound` を入れる。option が nil なら resolve の結果は nil
Comparison grid:
| Choice | Current | A | B |
| R1 一覧が取れないときの保存値 | nilで上書き保存(提案) | 変えない | nilで上書き保存 |
| 一覧にあるモデルで非対応のエフォート | 初期値の規則に戻す(設計書で承認) | 同じ | 同じ |
| 一覧が取れないとき後処理を押せない | 承認済み | 同じ | 同じ |
Question D2:
D2 — モデル一覧の取得に失敗したとき、選んでいたエフォートをどうするか
Project/branch/task: STT-GUI の feat/initial-implementation の計画レビュー(設計の確認)です。
ELI10: 今の計画のままだと、CLIの一覧取得が一度失敗しただけで、選んで保存したエフォートが消えます。次に起動すると、Claudeは「選択してください」に戻り、Codexは黙って初期値に変わります。
Stakes if we pick wrong: 通信の一時的な失敗の後、high を選んだつもりの Codex が low で実行され、気づかないまま結果が上書きされます。
Recommendation: A。一覧が分からないときは何も判断できないので、保存値を変える理由がないためです。
Completeness: A=10/10, B=5/10
Net: 保存した選択を守る小さな条件を足すか、計画を簡単なままにするかです。<gstack-qid:plan-eng-review-effort-persistence>
Header: エフォートの保持
Options:
A) 保存値を変えない (recommended)
一覧を取得でき、選んだモデルが一覧にあるときだけ、初期値の規則を適用して保存します。この処理は STTCore に置き、取得失敗、取得前、一覧にないモデルの各場合をテストします。
✅ 一時的な取得失敗の後も、選んだモデルとエフォートがそのまま残ります。
✅ 画面側の AppModel ではなく STTCore に置くので、この条件を自動テストで守れます。
❌ 判定の関数とテストが1つずつ増え、計画より少し長くなります。作業は人で約1時間、CCで約5分。
B) 計画のまま上書き
検出が終わるたびに resolve を適用して保存します。取得に失敗するとエフォートは nil になります。
✅ 条件分岐がなく、画面に出ている状態と保存値が常に一致します。
✅ 追加の関数やテストがいらず、計画のまま実装に入れます。
❌ 一度の取得失敗で選択が消え、Codex は黙って初期値で実行できる状態になります。作業の追加はありません。

State: approved
Actual answer: A) 保存値を変えない (D2 の回答)
Accepted scope: 一覧を取得でき、選んだモデルが一覧にあるときだけ初期値の規則を適用して保存する。処理は STTCore に置き、取得失敗・取得前・一覧にないモデルをテストする
History: none

### R2: 作り直しが途中で止まったとき、残りの項目をどう分かるようにするか
Finding: 2, INFORMATIONAL, confidence 7/10, この計画 Task 3 `needsProofread = proofreader != nil && (redo || !done)`, plan-eng-review
Plan baseline: 停止や一括停止の後は何もしない。もう一度実行すると、作り直しがオンの間は選んだ全件をやり直す(original proposal)
Runtime evidence: 未実装。今の `JobRunner.run` は停止や `haltsBatch` で残りを実行せずに終わる。作り直し前の結果は「完了」のままなので、一覧では区別できない
Comparison grid:
| Choice | Current | A | B |
| R2 途中で終わった作り直しの後の選択 | 変えない(提案) | 未実行と失敗の項目だけを選び直す | 変えない |
| 作り直しの切り替えの動き | 承認済み(選んだ全件を上書き) | 同じ | 同じ |
| R1 保存値の扱い | 承認済み(D2) | 同じ | 同じ |
Question D3:
D3 — 作り直しが途中で止まったとき、残りの項目をどう扱うか
Project/branch/task: STT-GUI の feat/initial-implementation の計画レビュー(設計の確認)です。
ELI10: 例えば20件の作り直しが、利用上限で8件目で止まったとします。一覧では全件が「完了」のままなので、どれが作り直し済みか分かりません。もう一度押すと、済んだ7件もやり直します。
Stakes if we pick wrong: 済んだ項目にもう一度AIの利用量と時間がかかり、手で直した完成品がもう一度上書きされます。
Recommendation: A。残りだけが選ばれた状態になれば、そのまま押して続きから実行できるためです。
Completeness: A=10/10, B=6/10
Net: 実行の後に選択が自動で変わる動きを足すか、利用者が自分で選び直すかです。<gstack-qid:plan-eng-review-redo-resume>
Header: 作り直しの再開
Options:
A) 残りを選び直す (recommended)
作り直しがオンの実行が全件成功せずに終わったら、一覧の選択を未実行と失敗の項目だけにして、ログに「残りN件を選択しました」と出します。全件成功したら選択は変えません。
✅ そのままもう一度ボタンを押すと、済んだ項目を除いて続きから実行できます。
✅ どれが残っているかが、一覧のチェックでそのまま分かります。
❌ 実行の後にアプリが選択を変えるので、元の選択は残りません。作業は人で約2時間、CCで約10分。
B) 今の計画のまま
停止の後も選択を変えません。続きを実行するには、ログを見て利用者が選び直します。
✅ アプリが選択を勝手に変えないので、動きが予想しやすいままです。
✅ 追加の処理とテストがいらず、計画のまま実装できます。
❌ 済んだ項目を一覧で区別できず、全件をやり直しがちになります。作業の追加はありません。

State: approved
Actual answer: A) 残りを選び直す (D3 の回答)
Accepted scope: 作り直しがオンの実行が全件成功せずに終わったら、選択を未実行と失敗の項目だけにし、ログに「残りN件を選択しました」と出す。全件成功なら変えない
History: none

### R3: 今ある完了の記録(エフォートの項目がない)を壊さないことの保証(回帰)
Finding: 3, CRITICAL, confidence 9/10, `Sources/STTCore/OutputStore.swift` の `public struct StageRecord: Codable, Equatable, Sendable {` と `records = try JSONDecoder().decode([String: StageRecord].self, from: data)`、この計画 Task 2「`StageRecord.effort: String?`」, plan-eng-review
Plan baseline: Task 2 のテストは、エフォートを変えても完了のままであることと、記録に残ることだけ(original proposal)
Runtime evidence: ユーザーのデータの manifest.json には 2026-11-30 の確認で 272 件の記録があり、effort の項目はない。読み込みに失敗すると今のコードは全件を未完了にし、書くときに manifest を退避する
Comparison grid:
| Choice | Current | A | B |
| R3 回帰の確認方法 | なし(提案) | 固定の旧形式データのテスト+実データを読み取り専用で前後比較 | 固定の旧形式データのテストだけ |
| 守る動き | 提案 | effort のない記録が読め、文字起こし・校正・構成が完了のまま | 同じ |
| 意図した変更 | 承認済み | 新しい記録だけ effort を持つ | 同じ |
Question D4:
D4 — 今ある完了の記録が読めなくならないことを、どう確かめるか
Project/branch/task: STT-GUI の feat/initial-implementation の計画レビュー(テストの確認)です。
ELI10: 完了の記録に「エフォート」の項目を足します。足し方を誤ると、今ある272件の記録が読めなくなり、全部が未処理に見えます。前に出力フォルダ名を変えたときに、実際に起きたのと同じ種類の失敗です。
Stakes if we pick wrong: 257件が未処理に戻り、開始すると文字起こしがやり直されて、手で直した内容が上書きされます。
Recommendation: A。テスト用の小さなデータで通っても、実データで壊れないとは言い切れないためです。
Completeness: A=10/10, B=8/10
Net: 実データでの確認を1回足すか、固定データのテストだけにするかです。<gstack-qid:plan-eng-review-manifest-regression>
Header: 記録の互換性
Options:
A) テストと実データで確認 (recommended)
effort のない旧形式の記録を固定のテストデータにして、読み込めて完了のままであることを自動テストにします。さらに .app を作り直す前に、実データをアプリの判定コードで読み取り専用で調べ、完了の件数と後処理の状態が変更前と一致することを確かめます。
✅ 自分のデータの272件で、作り直す前に壊れていないことが分かります。
✅ 自動テストも残るので、今後の変更でも同じ失敗を防げます。
❌ 変更の前後で実データを調べる手順が1回増えます。作業は人で約1時間、CCで約5分。
B) 固定データのテストだけ
effort のない旧形式の記録を固定のテストデータにして、読み込めて完了のままであることを自動テストにします。実データは調べません。
✅ 自動テストだけで済み、ユーザーのデータフォルダを読む必要がありません。
✅ 手順が少なく、実装の流れの中で完結します。
❌ 実データにしかない記録の形があると、アプリを起動するまで気づけません。作業は人で約30分、CCで約3分。

State: approved
Actual answer: A) テストと実データで確認 (D4 の回答)
Accepted scope: effort のない旧形式の記録の固定テストを Task 2 に足す。.app を作り直す前に、実データを読み取り専用で調べ、完了の件数と後処理の状態が変更前と一致することを確かめる
History: none

## Outside voice

OUTSIDE VOICE (Claude subagent): Codex は `gpt-6.2-astra` がこのアカウントで使えず失敗(MODEL_UNUSABLE、確認は未実行)。5分以内に完了した native の報告 8 件、VERDICT: FINDINGS。

| # | 指摘(重要度) | 扱い |
|---|---|---|
| O1 | 「同じ設定」の判定が校正の変更で壊れる(High) | 反映。承認済みの動きを正しく実装するための修正 |
| O2 | モデルの選び直しで既存の結果が未処理になり、完成品が上書きされる(High) | 変更なし。実データの AI の組は codex:gpt-6.1-sol と claude:sonnet だけ(272件を確認)。「完成品は最後に実行した結果」は承認済み |
| O3 | 後処理の作り直しが、手直しを警告なしで消す(High) | R4 |
| O4 | R3 の基準を取る順番が誤り(High) | 反映。Task 0 に移動 |
| O5 | 作り直しの失敗で、正常な前の結果が使えなくなる(Medium) | R5。OCR だけ失敗する場合は、OCR のキャッシュがない時に限るので変更なし(完了表示は「OCRなしで完了」) |
| O6 | 一覧の取得が必須で逃げ道がない(Medium) | 変更なし。固定の一覧で代用しないことは承認済みの設計。claude の一括入力は実機で確認済み |
| O7 | 検出が直列で世代の確認がない(Medium) | 反映(R1 を守るための実装) |
| O8 | Task 6 にテストも分割もない(Medium) | 反映。判定を STTCore に出し、コミットを分ける |

### R4: 校正・構成の作り直しを始める前の確認
Finding: O3, INFORMATIONAL(外部確認は High), confidence 9/10, この計画 Task 6「後処理の開始前の確認は今のまま」、`Sources/STTCore/AI/PostProcessNotice.swift` `return lines.isEmpty ? nil : lines.joined(separator: "\n")`, native outside voice
Plan baseline: 上書きの確認は文字起こしの作り直しだけ。後処理の確認は送信先の説明だけで、両方ローカルなら確認は出ない(original proposal)
Runtime evidence: 今の `requestPostProcess` は message が nil なら確認なしで実行する
Comparison grid:
| Choice | Current | A | B | C | D |
| R4 後処理の作り直しの上書き確認 | なし(提案) | 完了済みを含むとき必ず確認 | なし | 保留して調査 | 保留 |
| 切り替えの状態 | 承認済み(保存せず起動時オフ、実行後はそのまま) | 同じ | 同じ | 同じ | 同じ |
| 文字起こしの確認 | 承認済み | 同じ | 同じ | 同じ | 同じ |
Question D6:
D6 — 校正・構成を作り直す前にも、上書きの確認を出すか
Project/branch/task: STT-GUI の計画レビュー(別のAIの指摘 O3)です。
ELI10: 今の計画で上書きの確認を出すのは、文字起こしの作り直しだけです。校正・構成の作り直しでは、手で直した完成品が説明なしに消えます。校正と構成が手元のAIなら、確認の画面そのものが出ません。
Stakes if we pick wrong: 切り替えがオンのまま忘れてボタンを押すと、手で直した完成品が戻せなくなります。
Recommendation: A。文字起こしと同じ種類の取り返しがつかない操作で、確認を1回足すだけで防げるためです。
Note: options differ in kind, not coverage — no completeness score.
Net: 作り直しのたびの確認の手間を取るか、そのまま実行できる速さを取るかです。<gstack-qid:plan-eng-review-redo-post-confirm>
Header: 上書きの確認
Options:
A) 確認を出す (recommended)
作り直しがオンで対象に完了済みがあるとき、送信先に関係なく確認を出します。「完了済みのN件の校正・構成と完成品を上書きします。手で直した内容は元に戻せません。」を示し、外部に送る場合は、今の送信先の説明と1つの画面にまとめます。
✅ 手で直した完成品が、説明なしに消えることがなくなります。
✅ 外部に送る場合は同じ画面にまとめるので、確認の回数は増えません。
❌ 手元のAIだけの場合は、作り直しのたびに確認が1回増えます。作業は人で約1時間、CCで約5分。
B) 今の計画のまま
後処理の確認は送信先の説明だけにします。手元のAIだけなら、確認なしで実行します。
✅ 切り替えをオンにした時点で意思が分かるので、手順が少なく済みます。
✅ 追加の文言と処理がいらず、計画のまま実装できます。
❌ 切り替えの戻し忘れで、手直しした完成品が説明なしに消えます。作業の追加はありません。
C) 調べてから決める
実装の前に、完成品を手で直すことがどのくらいあるかを確かめます。それまで計画は変えず、この点は未決定のままです。
✅ 実際の使い方に合わせて、確認の要否を決められます。
✅ いま決めきれない場合に、計画を無理に変えずに済みます。
❌ 決まるまで、この部分の実装に入れません。作業は未定です。
D) 今回は見送る
この提案だけを保留にします。計画は変えず、未解決の項目として記録します。
✅ ほかの実装を、この点を待たずに進められます。
✅ 未解決として記録が残るので、後で見直せます。
❌ 上書きの危険が残ったまま実装されます。作業の追加はありません。

State: approved
Actual answer: A) 確認を出す (D6 の回答)
Accepted scope: 作り直しがオンで対象に完了済みがあるとき、送信先に関係なく確認を出す。文言は「完了済みのN件の校正・構成と完成品を上書きします。手で直した内容は元に戻せません。」。外部に送る場合は送信先の説明と1つの画面にまとめる
History: none

### R5: 作り直しが失敗したとき、前の成功の記録をどうするか
Finding: O5, INFORMATIONAL(外部確認は Medium), confidence 9/10, `Sources/STTCore/Jobs/TranscribeJob.swift` `record.state = .failed` と `try? await store.record(record, output: output)`、`Jobs/PostProcessJob.swift` の `recording(` 内の同じ処理、この計画 Task 3「`isComplete == false`、記録は failed」, native outside voice
Plan baseline: 作り直しの失敗は、記録を failed で上書きする(original proposal)
Runtime evidence: 失敗しても前の出力ファイルは書き換わらない。記録だけが failed になり、`isComplete` は false になる
Comparison grid:
| Choice | Current | A | B | C | D |
| R5 完了済みの作り直しが失敗したときの記録 | failed で上書き(提案) | 前の成功の記録を残す | failed で上書き | 保留して調査 | 保留 |
| 未完了の項目の失敗 | 今の動き(failed を記録) | 同じ | 同じ | 同じ | 同じ |
| R2 残りの選び直し | 承認済み | 同じ | 同じ | 同じ | 同じ |
| R4 上書きの確認 | 承認済み | 同じ | 同じ | 同じ | 同じ |
Question D7:
D7 — 作り直しに失敗した項目を、「完了」のままにするか「失敗」にするか
Project/branch/task: STT-GUI の計画レビュー(別のAIの指摘 O5)です。
ELI10: 完了している項目の作り直しが失敗しても、前の結果のファイルは残ります。ただし今の計画では記録が「失敗」になり、使える結果があるのに、文字起こしなら校正に進めなくなります。さらに「失敗を再試行」は未完了として扱うので、確認なしで上書きします。
Stakes if we pick wrong: 手で直した文字起こしが、再試行の1回で確認なしに消えます。
Recommendation: A。前の結果は壊れていないので、完了の扱いも残すのが実態に合い、確認なしの上書きもなくなるためです。
Note: options differ in kind, not coverage — no completeness score.
Net: 失敗を一覧に残して目立たせるか、使える前の結果を守るかです。<gstack-qid:plan-eng-review-redo-failure-record>
Header: 作り直しの失敗
Options:
A) 完了のまま残す (recommended)
完了済みの作り直しが失敗したときは、前の成功の記録を書き換えません。項目は「完了」のままで、失敗はログと進み具合の「失敗」の件数に出し、残りの選び直し(D3)の対象にします。未完了の項目の失敗は、今までどおり「失敗」にします。
✅ 前の結果で校正や構成を続けられ、使える結果が使えなくなることがありません。
✅ 「失敗を再試行」の対象にならないので、確認なしの上書きが起きません。
❌ 実行の後の一覧には失敗が残らず、ログと選択で確認します。作業は人で約2時間、CCで約10分。
B) 今の計画のまま
作り直しの失敗も「失敗」として記録します。もう一度成功するまで、その項目は未完了です。
✅ どの項目が失敗したかが、一覧にそのまま残ります。
✅ 追加の条件がいらず、今の記録の仕組みのまま実装できます。
❌ 前の結果が使えなくなり、再試行は確認なしで上書きします。作業の追加はありません。
C) 調べてから決める
作り直しの失敗がどのくらい起きるかを、実際に使って確かめてから決めます。それまで計画は変えません。
✅ 実際の失敗の起き方を見てから、扱いを決められます。
✅ いま決めきれない場合に、計画を無理に変えずに済みます。
❌ 決まるまで、この部分の実装に入れません。作業は未定です。
D) 今回は見送る
この提案だけを保留にします。計画は変えず、未解決の項目として記録します。
✅ ほかの実装を、この点を待たずに進められます。
✅ 未解決として記録が残るので、後で見直せます。
❌ 確認なしで上書きする道が残ったまま実装されます。作業の追加はありません。

State: approved
Actual answer: 「Aでいいが、完了のまま残しつつ失敗したことがわかり再チャレンジしやすくしたい」(D7 への回答。質問中のメッセージ)
Accepted scope: A に加えて、失敗を一覧で分かるようにし、再実行を簡単にする。下の「R5 の実装」は、この要望を満たすための形(計画の承認時にユーザーが確認する)
History: 最初の選択肢は A〜D。ユーザーは A に要望を足して回答した

#### R5 の実装
- 前の成功の記録が現在の入力と一致している(`matches`)項目の作り直しが失敗したら、記録を done のまま、`StageRecord.redoError: String?` に理由を入れる(manifest に保存するので再起動後も残る)。成功して記録を書き直すと消える。停止(キャンセル)では何も入れない。完了の判定には使わない
- 一致しない場合(例: 校正の作り直しは成功し、構成が失敗して、前の構成が古い校正のもの)は、今までどおり「失敗」にする
- 一覧の該当の列は「! 作り直し失敗」(オレンジ)。重ねると「前の結果は残っています」と理由が出る。「失敗」の絞り込みに含める
- 該当が1件でもあれば、どの絞り込みでも一覧の下に帯を出す:「作り直しに失敗した項目がN件あります。前の結果は残っています。」[表示](失敗の絞り込みにする)[作り直しを再試行]
- 「作り直しを再試行」は、切り替えの状態に関係なく、該当の項目だけを作り直す(文字起こしの失敗があれば文字起こし、後処理の失敗は後処理。両方あるときはボタンを2つ出す)。上書きになるので、文字起こしと R4 の確認を出す

## Section results

### 1. Architecture
- [CRITICAL] (confidence: 8/10) 計画 Task 6 — 一覧の取得に失敗すると保存したエフォートが消える → R1 承認(D2)
- [INFORMATIONAL] (confidence: 7/10) 計画 Task 3 — 途中で止まった作り直しの残りが分からない → R2 承認(D3)
- Design-twice: 実行の条件を `AppModel` のメソッドに置く形と、`STTCore` の `RunPlan` に置く形を比べた。`RunPlan` を選ぶ(画面なしでテストでき、公開するのは3つの関数だけ)。red flags: 隔離の引数が2か所になる(Hand-synced list)→ Task 1 で `claudeIsolationArguments` を共有する(承認済み仕様「同じ隔離の指定」の実装)
Dispositions: 1 accepted (D2)、2 accepted (D3)

### 2. Code quality
- [INFORMATIONAL] (confidence: 8/10) `Sources/STTCore/AI/AIClient.swift` の claude の引数(`"--tools", "", "--setting-sources", "", "--safe-mode", "--no-session-persistence"`)— 一覧の問い合わせで同じ並びを書き写す計画 → 共有する定数にする(上の red flag と同じ件)
Dispositions: accepted(承認済み仕様の実装。質問なし)

### 3. Tests
Framework: swift-testing(`swift test`)。
```
CODE PATHS                                       USER FLOWS
[+] ModelCatalog  claude/codex/agy 解析 [計画]    [+] 起動して一覧を取得 → 失敗表示 [計画: 単体 / 実機]
[+] EffortRule    resolve/blocker/apply [計画]    [+] エフォートを選んで後処理 [→実機: Claude]
[+] AIClient      --effort / -c [計画]            [+] 作り直し → 確認 → 上書き [単体 + 実機は確認画面まで]
[+] Settings      旧JSON、同じ設定 [計画: O1]      [+] 途中停止 → 残りを再選択 [単体 RunPlan.remaining]
[+] OutputStore   旧manifest [計画: R3]、redoError [R5] [+] 作り直し失敗 → 帯 → 再試行 [単体 + 画面は手動]
[+] Jobs          redo/失敗 [計画: R5]             [+] フォルダのドロップ [単体 FolderDrop + 実操作は手動]
[+] RunPlan       ボタン/絞り込み [計画]            [+] SwiftUI の画面 [GAP: UI テストなし。手動確認]
```
- [CRITICAL] (confidence: 9/10) 回帰: 記録に項目を足すと既存の272件が読めなくなるおそれ → R3 承認(D4)
Dispositions: 3 accepted (D4)。UI の自動テストは作らない(判定は STTCore に置いてテストする。O8)

### 4. Performance
No issues found。エフォートの変更では `refreshPhases()` を呼ばない(257件の読み直しを避ける)。一覧の絞り込みは257件のメモリ内の判定。一覧の取得は起動時などに1回で、実測は claude 約2.2秒、codex(app-server)約5.4秒(debug models の時間は未測定)。

## NOT in scope
- AGY の未ログイン時の動きの実機確認(今のログインに影響する可能性があるので行わない。ユーザーがログアウトしたときに確かめる)
- 一覧の前回結果のキャッシュ(O6): 承認済みの「固定の一覧で代用しない」を変えない
- 外部 txt の取り込み: 別の設計書(未承認)。出力先の記述は新しい構成に合わせて直す必要がある
- UI の自動テスト、キーボードショートカット

## What already exists
`JobRunner`(停止と一括停止)、`OutputStore`(記録と完了の判定)、`PostProcessNotice`(送信の確認)、`AIDetector`(CLI の検出)を拡張して使う。作り直す部分はない。

## Failure modes
| 経路 | 起きうる失敗 | テストと扱い | 利用者に見えるか |
|---|---|---|---|
| 一覧の取得 | CLI の更新で形が変わる | 解析の単体テスト。notFound にして後処理を止める | 理由を表示 |
| エフォートの引数 | CLI が値を受け付けない | 引数の単体テスト。実行時は項目の失敗 | 理由を表示。Codex の値が API に届くかは未確認 |
| 作り直し | 利用上限で停止 | R2、R5 の単体テスト | ログ、帯、再選択 |
| 記録の項目の追加 | 旧記録が読めない | R3 の単体テストと実データの前後比較 | 比較が違えば作り直さない |
| ドロップ | 同じ場所を別の表記で指定 | FolderDrop の単体テスト | 理由を表示 |
Critical gaps: 0

## Worktree parallelization strategy
Sequential implementation, no parallelization opportunity.(`STTCore` の型を順に使い、画面が全部に依存する)

## Implementation Tasks
- [ ] **T1 (P1, human: ~1h / CC: ~5min)** — EffortRule — 一覧が分からないときは保存値を変えない
  - Surfaced by: Architecture R1 / Files: AI/ModelCatalog.swift / Verify: swift test --filter ModelCatalogTests
- [ ] **T2 (P1, human: ~1h / CC: ~5min)** — OutputStore — 旧記録の回帰テストと実データの前後比較(Task 0、2、7)
  - Surfaced by: Tests R3、O4 / Files: OutputStoreTests.swift / Verify: swift test、r3-baseline.txt との一致
- [ ] **T3 (P1, human: ~1h / CC: ~5min)** — Settings — 「同じ設定」を読み込み時に確定
  - Surfaced by: Outside voice O1 / Files: Settings.swift / Verify: swift test --filter SettingsTests
- [ ] **T4 (P1, human: ~1h / CC: ~5min)** — 確認ダイアログ — 後処理の作り直しの上書き確認
  - Surfaced by: R4 / Files: PostProcessNotice.swift、AppModel.swift / Verify: swift test
- [ ] **T5 (P1, human: ~4h / CC: ~20min)** — Jobs と画面 — 作り直し失敗を完了のまま記録し、表示と再試行を足す
  - Surfaced by: R5 / Files: OutputStore.swift、Jobs/、RunPlan.swift、ItemListView.swift / Verify: swift test、画面の確認
- [ ] **T6 (P2, human: ~2h / CC: ~10min)** — JobRunner — 途中停止後の残りの再選択
  - Surfaced by: R2 / Files: Jobs/JobRunner.swift、RunPlan.swift、AppModel.swift / Verify: swift test
- [ ] **T7 (P2, human: ~2h / CC: ~10min)** — 検出 — AI ごとの反映と世代の確認、判定を STTCore に置きコミットを分ける
  - Surfaced by: O7、O8 / Files: AppModel.swift、RunPlan.swift / Verify: swift test

- [ ] **T8 (P2, human: ~2h / CC: ~10min)** — MediaScanner と画面 — 対象外の音声・動画を知らせる
  - Surfaced by: レビュー後のユーザーの追加 / Files: MediaScanner.swift / Verify: swift test --filter ScannerTests
- [ ] **T9 (P2, human: ~3h / CC: ~15min)** — LoginStatus と画面 — 未ログインを表示して後処理を止める
  - Surfaced by: 同上 / Files: AI/LoginStatus.swift / Verify: swift test --filter LoginStatusTests

## Completion summary
- Step 0: Scope Challenge — scope accepted as-is
- Reality rows: 7/7 applicable rows emitted、unverified premises 1
- Architecture Review: 2 issues found
- Code Quality Review: 1 issues found
- Test Review: diagram produced, 2 gaps identified(回帰、UI の自動テストなし)
- Performance Review: 0 issues found
- NOT in scope: written / What already exists: written
- TODOS.md updates: 0 items proposed to user
- Failure modes: 0 critical gaps flagged
- Unresolved decisions: 0 in this review
- Outside voice: codex unavailable(gpt-6.2-astra MODEL_UNUSABLE)、native(Claude subagent)completed、8 findings
- Parallelization: 1 lane, 0 parallel / 1 sequential
- Lake Score: 3/3(D2、D3、D4。D1、D5〜D7 は採点なし)

## Decision ledger status
Approval readiness: PASS — R1 (D2)、R2 (D3)、R3 (D4)、R4 (D6)、R5 (D7 への回答メッセージ)

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|--------|---------|-----|------|--------|----------|
| CEO Review | `/plan-ceo-review` | Scope & strategy | 0 | — | — |
| Outside Review | codex → native Claude subagent | Independent 2nd opinion | 1 | unavailable(codex) | native: 8 findings(反映 4、判断 2、変更なし 2) |
| Eng Review | `/plan-eng-review` | Architecture & tests (required) | 1 | ISSUES OPEN(すべて計画の作業に反映済み) | 5 issues, 0 critical gaps |
| Design Review | `/plan-design-review` | UI/UX gaps | 0 | — | impeccable の点検とモックの承認は別に実施 |
| DX Review | `/plan-devex-review` | Developer experience gaps | 0 | — | — |

- **OUTSIDE COVERAGE:** codex、plan-review、unavailable(`gpt-6.2-astra` がこのアカウントで使えない)。native の確認は完了したが、外部の確認には数えない。
- **レビュー後の追加:** Task 5b と 5c はユーザーの指示でレビューの後に足した。このレビュー(外部の確認を含む)の対象に入っていない。実装後のコード全体のレビューで確認する。
- **VERDICT:** eng review の判断はすべて回答済みで、実装タスクに反映した。クリーンではない(issues_open)。実装前にユーザーが計画を確認する。

NO UNRESOLVED DECISIONS
