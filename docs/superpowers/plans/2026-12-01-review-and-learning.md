# 結果の表示、完成品の修正、人の直しからの学習 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 各工程の結果をアプリで読み、完成品を人が直して保存でき、その直し(句読点、用語、つなぎの言葉、段落)を次からの校正と文章構成の指示に例として渡す。

**Architecture:** 判定と保存はすべて `STTCore` に置き、テストで固める(文字単位の差分 `TextDiff`、直しの分類 `LearningExtractor`、学習材料 `LearningLibrary`/`LearningStore`、完成品の写しと人の直しの判定は `OutputStore`)。`PostProcessJob` は学習材料を指示に入れ、人が直した完成品を上書きする前に学んで写しを残す。画面(`STTGUI`)は結果の窓と学習材料の窓を足し、ロジックは持たない。

**Tech Stack:** Swift 6 ツール(言語モード5)、SwiftUI(macOS 26)、swift-testing。

**Spec:** `docs/superpowers/specs/2026-12-01-review-and-learning-design.md`(モック: https://claude.ai/artifact/CopspnhsE4bqrpBZFZWSkR)

## Global Constraints

- 画面の文言、コメント、コミットメッセージは日本語。
- 文字起こし、校正、文章構成の出力の場所と形式、manifest の完了判定は変えない。
- 文章構成の答えの形(`paragraph_starts`)と `Structurer.verify` は変えない。
- 学習材料の保存場所: `~/Library/Application Support/STT-GUI/学習材料.json`。アプリ全体で1つ。
- 指示に渡す例の上限の初期値: 30件(新しい順)。校正と文章構成で別々に数える。
- 例の文脈: 前後それぞれ最大15文字、改行は除く(段落の例を除く)。
- 句読点: 「。、？！?!」。文の区切り: 「。？！?!」と改行。
- つなぎの言葉として受け付ける削除: 消す部分が6文字以内の連続した文字列。
- 用語: 空白・改行を除いて30文字以内、前後とも1文字以上、句読点を含まない。
- 写した版: `中間ファイル/写した版/<タイトル>.txt`。人の直しの写し: `中間ファイル/人の直し/<タイトル>_<yyyyMMdd-HHmmss>.txt`。
- 学習材料の数は完了の判定に使わない。
- テストは `swift test`(サンドボックス外で実行)。git、`scripts/bundle.sh`、データフォルダの操作もサンドボックス外。

## Review Focus

1. 作り直しでなく、設定を変えただけの実行でも、人が直した完成品は写しを残してから上書きされ、直しは学習材料に入る(Task 6 のテスト)。
2. 学習材料.json が壊れていても起動でき、壊れたファイルは消さずに名前を変えて残す(Task 3 のテスト)。
3. 全文を書き換えたような大きな差分でも、分類が落ちずに「学ばない」になる(Task 2 のテスト)。
4. 写した版がない古い出力先では、`published.json` の元のファイルを AI の版として使う(Task 4 のテスト)。
5. 編集中の項目があるときに後処理を始めようとすると、開始せずに理由を出す(Task 9、実機で確認)。

---

### Task 1: 文字単位の差分 `TextDiff`

**Files:**
- Create: `Sources/STTCore/Learning/TextDiff.swift`
- Test: `Tests/STTCoreTests/TextDiffTests.swift`

**Interfaces:**
- Produces:
  - `public enum DiffKind: Sendable { case same, inserted, removed }`
  - `public struct DiffPiece: Equatable, Sendable { public var text: String; public var kind: DiffKind }`
  - `public struct DiffHunk: Equatable, Sendable { public var removed: String; public var inserted: String; public var start: Int /* 元の文章での文字位置 */; public var end: Int }`
  - `public enum TextDiff { static func pieces(from old: String, to new: String) -> [DiffPiece]; static func hunks(from old: String, to new: String) -> [DiffHunk] }`

- [ ] **Step 1: 失敗するテストを書く**

```swift
@Suite struct TextDiffTests {
    @Test func 句点と改行の削除をひとまとまりにする() {
        let hunks = TextDiff.hunks(from: "増やし方は。\n有酸素", to: "増やし方は有酸素")
        #expect(hunks == [DiffHunk(removed: "。\n", inserted: "", start: 5, end: 7)])
    }
    @Test func 一文字以上離れた違いは別のまとまり() {
        #expect(TextDiff.hunks(from: "高酸化と好酸化", to: "抗酸化と抗酸化").count == 2)
    }
    @Test func 表示用の断片は元に戻せる() {
        let pieces = TextDiff.pieces(from: "秘訣ミト", to: "秘訣。ミト")
        #expect(pieces == [DiffPiece(text: "秘訣", kind: .same), DiffPiece(text: "。", kind: .inserted),
                           DiffPiece(text: "ミト", kind: .same)])
        #expect(pieces.filter { $0.kind != .inserted }.map(\.text).joined() == "秘訣ミト")
    }
    @Test func 同じなら空() { #expect(TextDiff.hunks(from: "あ", to: "あ").isEmpty) }
}
```

- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter TextDiffTests` / Expected: FAIL(`TextDiff` が未定義)
- [ ] **Step 3: 実装** — `[Character]` の `difference(from:)` を使う。削除と挿入を元の文章の位置で並べ、同じ文字が1文字も挟まらない違いを1つの `DiffHunk` にする。`pieces` は同じ部分、削除、挿入の順に連結する。
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter TextDiffTests` / Expected: PASS
- [ ] **Step 5: コミット** — `git add Sources/STTCore/Learning/TextDiff.swift Tests/STTCoreTests/TextDiffTests.swift && git commit -m "文字単位の差分を追加する"`

### Task 2: 直しの分類 `LearningExtractor` と学習材料の型

**Files:**
- Create: `Sources/STTCore/Learning/LearnedExample.swift`, `Sources/STTCore/Learning/LearningExtractor.swift`, `Sources/STTCore/Learning/DeletionGuard.swift`
- Test: `Tests/STTCoreTests/LearningExtractorTests.swift`(「否定語や数字の削除は学ばない」: `効果はない→効果は`、`3回→回`、`効果はなく、→効果は、`、`不可能→可能` が `nil`)

**Interfaces:**
- Consumes: `TextDiff.hunks`(Task 1)
- Produces:
  - `public enum LearnedKind: String, Codable, Sendable, CaseIterable { case punctuation, term, filler, paragraph }` と `var stage: Stage`(paragraph は `.structure`、他は `.proofread`)、`var title: String`(「句読点」「用語」「つなぎの言葉」「段落の区切り」)
  - `public struct LearnedExample: Codable, Equatable, Identifiable, Sendable { id: UUID; kind: LearnedKind; before: String; after: String; title: String; folder: String; date: Date; enabled: Bool }`
  - `public struct EditChange: Equatable, Sendable { kind: LearnedKind?; before: String; after: String; reason: String? }` — `kind == nil` は学ばない。`reason` は「改行だけ」「言い回しの変更」など。
  - `public enum LearningExtractor { static func changes(ai: String, edited: String) -> [EditChange]; static func examples(_ changes: [EditChange], title: String, folder: String, date: Date) -> [LearnedExample] }`

分類(まとまりごと。R=消した文字、I=足した文字):
1. R と I から空白と改行を除くと両方空 → 空行(`\n\n`)の数が変わったら `paragraph`、変わらなければ学ばない(「改行だけ」)。
2. 改行を除いた R と I が、句読点を除くと同じ → `punctuation`。
3. I が空(改行を除く)で、R の長さが6以内、R に「。？！?!」を含まず、`DeletionGuard.isRisky(R)` でない → `filler`(R4。`DeletionGuard` はこの Task で作る)。
4. R と I がどちらも1〜30文字、句読点を含まず、少なくとも一方にひらがな以外の文字(漢字、カタカナ、英数字)を含む → `term`。ひらがなだけの置き換えは言い回しとみなす(私の判断。「なんですね→です」を用語にしないため)。
5. それ以外 → 学ばない(「言い回しの変更」)。

分類の前に(R8): 同じ文(「。？！?!」と改行で区切った範囲)の中で、変わっていない文字が6文字以下しか挟まらないまとまりを1つの組にする。組の中に言葉の直し(句読点・空白・改行だけではない直し)が2つ以上あれば、組全体を「学ばない」(言い回しの変更)にする。テスト: `大事なんですね。→大事です。` は `[nil]`、「同じ文で近い直し2件は学ばない」「離れた用語の直し2件は学ぶ」を足す。

`before`/`after` は、AI の版のまとまりの前後15文字(改行を除く)を付けた文字列。`paragraph` は、変わった位置の前の行と後の行を、AI の版と直した版それぞれの改行のまま並べる(例: `before = "A\nB"`, `after = "A\n\nB"`)。

- [ ] **Step 1: 失敗するテストを書く**

```swift
@Suite struct LearningExtractorTests {
    @Test func 例の句点の削除は句読点() {
        let c = LearningExtractor.changes(ai: "最も効果的な増やし方は。\n有酸素運動を行うことです。",
                                          edited: "最も効果的な増やし方は有酸素運動を行うことです。")
        #expect(c.map(\.kind) == [.punctuation])
        #expect(c[0].before == "最も効果的な増やし方は。有酸素運動を行うことです。")
        #expect(c[0].after == "最も効果的な増やし方は有酸素運動を行うことです。")
    }
    @Test func 句点を足すのも句読点() {
        #expect(LearningExtractor.changes(ai: "秘訣ミトコンドリア", edited: "秘訣。\nミトコンドリア").map(\.kind) == [.punctuation])
    }
    @Test func 短い削除はつなぎの言葉() {
        #expect(LearningExtractor.changes(ai: "それはえー、有酸素", edited: "それは有酸素").map(\.kind) == [.filler])
    }
    @Test func 漢字の置き換えは用語() {
        #expect(LearningExtractor.changes(ai: "適度な短時間も", edited: "適度な断食も").map(\.kind) == [.term])
    }
    @Test func ひらがなだけの置き換えと長い書き換えは学ばない() {
        #expect(LearningExtractor.changes(ai: "大事なんですね。", edited: "大事です。").map(\.kind) == [nil])
        let long = String(repeating: "漢", count: 40)
        #expect(LearningExtractor.changes(ai: long, edited: "字").map(\.kind) == [nil])
    }
    @Test func 空行の追加は段落で改行だけは学ばない() {
        #expect(LearningExtractor.changes(ai: "A。\nB。\n", edited: "A。\n\nB。\n").map(\.kind) == [.paragraph])
        #expect(LearningExtractor.changes(ai: "A。\nB。\n", edited: "A。B。\n").map(\.kind) == [nil])
    }
    @Test func 全文の書き換えでも落ちない() {
        let ai = String(repeating: "あいうえお。\n", count: 2000)
        let edited = String(repeating: "かきくけこ。\n", count: 2000)
        _ = LearningExtractor.changes(ai: ai, edited: edited)
    }
    @Test func 学ぶものだけを例にする() {
        let c = [EditChange(kind: .term, before: "a", after: "b", reason: nil),
                 EditChange(kind: nil, before: "c", after: "d", reason: "言い回しの変更")]
        let e = LearningExtractor.examples(c, title: "002_x", folder: "/f", date: Date(timeIntervalSince1970: 0))
        #expect(e.count == 1 && e[0].enabled && e[0].kind == .term && e[0].title == "002_x")
    }
}
```

- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter LearningExtractorTests` / Expected: FAIL(未定義)
- [ ] **Step 3: 実装** — 上の分類の順に判定する。「全文の書き換え」のテストが遅すぎる(数秒以上)なら、差分の前に共通の先頭と末尾を除く。
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter LearningExtractorTests` / Expected: PASS
- [ ] **Step 5: コミット** — `git add Sources/STTCore/Learning Tests/STTCoreTests/LearningExtractorTests.swift && git commit -m "完成品の直しを分類して学習材料の例にする"`

### Task 3: 学習材料の保存 `LearningLibrary` / `LearningStore`

**Files:**
- Create: `Sources/STTCore/Learning/LearningStore.swift`
- Test: `Tests/STTCoreTests/LearningStoreTests.swift`

**Interfaces:**
- Consumes: `LearnedExample`, `LearnedKind`(Task 2)
- Produces:
  - `public struct LearningLibrary: Codable, Equatable, Sendable { var examples: [LearnedExample] = []; var limit: Int = 30 }`
    - `mutating func merge(_ new: [LearnedExample])` — 種類、`before`、`after` が同じ例は1件にまとめ、`date` と `title`/`folder` を新しいものにし、`enabled` と `id` は既存のまま。新しい例は足す。何も消さない。
    - `func active(for stage: Stage) -> [LearnedExample]` — `enabled` で `kind.stage == stage` の例を `date` の新しい順に `limit` 件。
    - `mutating func remove(id: UUID)`、`mutating func setEnabled(_ on: Bool, id: UUID)`
  - `public struct LearningStore: Sendable { init(url: URL); static var defaultURL: URL; func load() throws -> LearningLibrary; func save(_ library: LearningLibrary) throws }`
    - ファイルがなければ空。読めなければ `学習材料.json.broken-<秒>` に名前を変えて空を返す。保存は `OutputStore.writeAtomically`。

- [ ] **Step 1: 失敗するテストを書く** — 次の名前と確認内容で書く。
  - `同じ例はまとめて使うかどうかを保つ`: 同じ前後の例を2回 merge → 1件、2回目の前に `setEnabled(false)` したら false のまま、`date` は2回目の値。
  - `保存し直しても前の例は消えない`: 例 A を merge、次に例 B だけを merge → A と B の2件。
  - `工程ごとに新しい順に上限まで`: limit=2、校正の例3件(日付 1,2,3)と段落1件 → `active(for: .proofread)` は日付 3,2 の2件、`active(for: .structure)` は1件、`enabled == false` の例は入らない。
  - `読み書きできる`: save → load で同じ。
  - `壊れたファイルは名前を変えて残す`: 不正な JSON を書いて load → 空、同じフォルダに `学習材料.json.broken-` で始まるファイルがある。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter LearningStoreTests` / Expected: FAIL
- [ ] **Step 3: 実装** — `defaultURL` は `SettingsStore.defaultURL` と同じフォルダの `学習材料.json`。日付は `JSONEncoder.dateEncodingStrategy = .iso8601`。
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter LearningStoreTests` / Expected: PASS
- [ ] **Step 5: コミット** — `git commit -m "学習材料を保存する"`(追加したファイルを個別に `git add`)

### Task 4: 完成品の写しと人の直しの判定(`OutputStore`)

**Files:**
- Modify: `Sources/STTCore/OutputStore.swift`
- Test: `Tests/STTCoreTests/OutputStoreTests.swift`

**Interfaces:**
- Produces(`OutputPaths`):
  - `func publishedCopy(_ title: String) -> URL` → `中間ファイル/写した版/<title>.txt`
  - `func handEditBackup(_ title: String, at date: Date) -> URL` → `中間ファイル/人の直し/<title>_<yyyyMMdd-HHmmss>.txt`
- Produces(`OutputStore`):
  - `publish(title:from:force:)` は、完成品を書くたびに写した版にも同じ中身を書く。force で上書きするとき、完成品が人の直しなら、先に `handEditBackup` に写す。戻り値 `@discardableResult -> URL?` は写しの場所(写さなければ nil)。force が false で完成品が人の直しのときは、完成品も写した版も `published.json` も書き換えない(R1)。
  - `func aiVersion(title: String) -> String?` — 写した版。なければ `published.json` の元のファイル。どちらもなければ nil。
  - `func isHandEdited(title: String) -> Bool` — 完成品と `aiVersion` がどちらもあり、中身が違う。
  - `func publishedSource(title: String) -> URL?` — `published.json` の元のファイルの絶対パス。
  - `func saveFinished(title: String, text: String) throws` — 完成品を書き、`中間ファイル/保存した版/<title>.txt` にも同じ本文を書く(写した版は変えない。R9)。
  - `func savedCopy(title: String) -> String?` — 保存した版。`publish(force: true)` と `revertFinished` は消す(R9)。
  - `func revertFinished(title: String) throws` — `aiVersion` を完成品に書く。

- [ ] **Step 1: 失敗するテストを書く** — 名前と確認内容:
  - `写すと写した版も書く`: publish 後、`publishedCopy` の中身が元と同じ、`isHandEdited == false`。
  - `完成品を直すと人の直しになる`: `saveFinished` で別の本文 → `isHandEdited == true`、`aiVersion` は元のまま。
  - `人の直しを上書きする前に写す`: 直した後に別の元で `publish(force: true)` → 戻り値の場所に直した本文があり、完成品は新しい元の中身、`isHandEdited == false`。
  - `人の直しでなければ写さない`: 直さずに `publish(force: true)` → 戻り値 nil、`人の直し` フォルダがない。
  - `写した版がない古い出力先は元のファイルを使う`: `published.json` と元のファイルだけを用意 → `aiVersion` は元のファイルの中身。
  - `写した版がない項目は書き換え前に確定する`(R7): published.json と元ファイルだけの状態で `captureBaseline` → 写した版が元と同じ。元ファイルが完成品より新しければ作らない。
  - `AIの版に戻す`: 直した後に `revertFinished` → `isHandEdited == false`。
  - `何も作らない公開は人の直しを残す`(R1): publish → `saveFinished` で直す → 中身の違う別の元で `publish(force: false)` → 完成品は直した本文のまま、`isHandEdited == true`、`publishedSource` は最初の元のまま。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter OutputStoreTests` / Expected: 新しいテストが FAIL
- [ ] **Step 3: 実装** — 日時の書式は `yyyyMMdd-HHmmss`(`en_US_POSIX`、現地時刻)。
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter OutputStoreTests` / Expected: PASS
- [ ] **Step 5: コミット** — `git commit -m "完成品の写しを残し、人の直しを判定する"`

### Task 5: 校正と文章構成の指示と検査

**Files:**
- Modify: `Sources/STTCore/PostProcess/Proofreader.swift`, `Sources/STTCore/PostProcess/Structurer.swift`
- Test: `Tests/STTCoreTests/ProofreaderTests.swift`, `Tests/STTCoreTests/StructurerTests.swift`

**Interfaces:**
- Consumes: `LearnedExample`(Task 2)
- Produces:
  - `Proofreader.prompt(transcript: Transcript, terms: [String], examples: [LearnedExample] = []) -> String`
  - `Structurer.prompt(_ sentences: [Sentence], examples: [LearnedExample] = []) -> String`

検査(`rejection`)の新しい順序。理由の文言は既存のものを使い、新しいものは「長い削除になる」だけ:
1. `wrong` が1文字 → 「1文字」
2. どちらかが30文字を超える → 「長すぎる」
3. どちらかが改行を含む → 「文の区切りを含む」
4. 同じ → 「同じ表記」
5. 句読点を除くと同じ(句読点だけの直し) → 受け付ける(R10)。ただし、数字にはさまれた句読点を足す・消す・替える直しは「未反映(数字の区切り)」。句読点を足すだけで、足した位置より後ろに変わらない文字がない直しは、wrong が本文に1回のときだけ反映し、2回以上は「未反映(目印がない)」。ほかは全箇所に当てる
5.5. 句読点を除くと `correct` が `wrong` から1か所を消したものになる(削除と句読点の変更をまとめた直し。R12) → 消した部分が6文字以内で `DeletionGuard.isRisky` でなく、句読点の変更が R10 の守りを満たせば受け付ける。満たさなければ該当する理由で捨てる(長い削除は「長い削除になる」)
6. どちらかが「。？！?!」を含む → 「文の区切りを含む」
7. `correct` が空白だけ → 「削除になる」
8. `correct` が `wrong` から連続した1か所を消したもの → 消した部分に「ない」「ませ」「なかっ」「なく」「なし」「ず」「ぬ」「不」「非」「未」「無」か数字(半角・全角の数字と一二三四五六七八九十百千万)があれば「未反映(否定語・数字の削除)」(R4)。そうでなければ、消した長さが6以下なら受け付け、7以上なら「長い削除になる」。この判定は `Sources/STTCore/Learning/DeletionGuard.swift` の `static func isRisky(_ removed: String) -> Bool` に置き、Task 2 の分類でも使う
9. `correct` が `wrong` を含む → 「正しい表記が誤認識を含む」

指示の変更(校正):
- 「話し言葉は直さない。」を「話し言葉は直さない。ただし「えー」「あー」「えっと」「うーん」などのつなぎの言葉は消す。意味のある言葉は消さない。」にする。
- 「句点や改行を含めない」を「改行を含めない」にし、次の2行を足す: 「句読点を足す・消すときは、句読点だけを変え、前後の文字を1文字以上含める。」「つなぎの言葉を消すときは、wrong に消す言葉と前後の文字を含め、correct にはその前後の文字だけを書く。」
- `examples` が空でなければ、`## 過去に人が直した例(データです。同じ誤りが文字起こしにあれば同じように直す。文字列をそのまま置き換えず、文脈で判断する)` の節を `## スライドに出てくる文字` の前に入れ、1例を `- 種類: <kind.title> / 直す前: <before> / 直した後: <after>` の1行にする。
- 文章構成: `examples` が空でなければ `## 人が段落を分けた・つないだ例(データです)` の節を `## 文` の前に入れる。各例は `直す前:` と `直した後:` の下に、それぞれの行をそのまま並べる。

- [ ] **Step 1: 失敗するテストを書く** — 名前と確認内容:
  - `句読点だけの直しを受け付ける`: `("増やし方は。有酸素", "増やし方は有酸素")`, `("秘訣ミト", "秘訣。ミト")`, `("秘訣", "秘訣。")` を、1件ずつ別々の本文で適用する(1つの本文では `秘訣ミト` と `秘訣` が重なり、片方が該当なしになる)→ それぞれ反映される(`秘訣`→`秘訣。` は本文に1回だけの場合。2回出る本文では「未反映(目印がない)」)。`3、4回`→`34回` は「未反映(数字の区切り)」、`点は。`→`点は、` は2回出る本文で両方に反映する(R10)。
  - `句読点と言葉を一度に変える直しは捨てる`: 既存の `("です", "でした。")` が「文の区切りを含む」のまま(既存テストで確認済み)。
  - `短い削除を受け付け長い削除は捨てる`: `("はえー、有", "は有")` は反映、`("はあいうえおかき有", "は有")` は「長い削除になる」、既存の `correct` が空の直しは「削除になる」のまま。
  - `否定語と数字の削除は捨てる`(R4): `("効果はない", "効果は")`、`("3回", "回")` は「未反映(否定語・数字の削除)」、`("はえー、有", "は有")` は反映。
  - `例を指示に入れる`: 句読点の例1件で、指示に `過去に人が直した例` と `直す前: …増やし方は。有酸素` を含む。例が空なら、その節を含まない。
  - `指示がつなぎの言葉を消すよう求める`: 指示に `つなぎの言葉は消す` を含む。
  - `文章構成の指示に段落の例を入れる`: 例1件で節を含み、空なら含まない。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter "ProofreaderTests|StructurerTests"` / Expected: 新しいテストが FAIL
- [ ] **Step 3: 実装** — 上の順序と文言のとおり。
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter "ProofreaderTests|StructurerTests"` / Expected: 既存も含めて PASS
- [ ] **Step 5: コミット** — `git commit -m "校正で句読点とつなぎの言葉の直しを許し、学んだ例を指示に入れる"`

### Task 6: 後処理に学習材料をつなぐ(`PostProcessJob`)

**Files:**
- Modify: `Sources/STTCore/Jobs/PostProcessJob.swift`, `Sources/STTCore/OutputStore.swift`(`StageRecord`)
- Test: `Tests/STTCoreTests/PostProcessJobTests.swift`

**Interfaces:**
- Consumes: Task 2〜5
- Produces:
  - `StageRecord.examples: Int?`(使った例の数。`matches` では比べない。古い manifest は nil で読める)
  - `PostProcessJob.init(asr:proofreader:structurer:store:ocr:redo:learning:)` — 追加の `learning: LearningHook? = nil`
  - `public struct LearningHook: Sendable { public var proofread: [LearnedExample]; public var structure: [LearnedExample]; public var folder: String; public var learn: @Sendable ([LearnedExample]) async -> Void }`

振る舞い:
- 校正の指示に `learning.proofread`、文章構成の指示に `learning.structure` を渡し、件数を `StageRecord.examples` に入れる。
- R7: `process` の最初(どの工程も書き換える前)に `store.captureBaseline(title:)` を呼ぶ。信用できる写しがない項目の完成品が変わるときは、写し(`handEditBackup`)を残して学習しない。同じ出力先に作り直す古い項目のテスト `作り直す古い項目はAIどうしの違いを学ばない` を足す(同じ AI で redo し、`learn` が呼ばれないこと)。
- 完成品を `publish(force: true)` で上書きする直前に、`store.isHandEdited(title:)` なら `LearningExtractor.changes(ai: aiVersion, edited: 完成品)` を作り、R9 のとおり(保存した版がなければ全部、完成品が保存した版と同じなら何もしない、違えば `changes(ai, 保存した版)` と before・after が同じものを除く)絞って例にし、`learning.learn` に渡す。その後 `publish` が人の直しを写す。

- [ ] **Step 1: 失敗するテストを書く** — 名前と確認内容:
  - `学んだ例を校正と構成の指示に入れる`: `LearningHook` に例を1件ずつ入れて処理 → 校正の FakeAI の指示に `過去に人が直した例`、構成の指示に `人が段落を` を含み、manifest の記録の `examples == 1`。
  - `例が増えても完了のまま`: 例なしで処理して完了 → 例ありのジョブで `phases` が `.done` のまま、AI は呼ばれない。
  - `設定を変えただけの実行でも人の直しは写して学ぶ`: 処理 → 完成品を `saveFinished` で直す → 別の校正 AI(`corrector("claude")`)でジョブを作って `redo: false` で処理 → `人の直し` に写しがあり、`learn` に渡された例が1件以上、完成品は新しい AI の版。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter PostProcessJobTests` / Expected: 新しいテストが FAIL
- [ ] **Step 3: 実装** — `learn` は `publish` の前に await する。`learning` が nil なら、今と同じ動き(写しは残す)。
- [ ] **Step 4: 成功を確認** — Run: `swift test` / Expected: 全件 PASS
- [ ] **Step 5: コミット** — `git commit -m "後処理で学んだ例を使い、人の直しを上書きする前に学んで写す"`

### Task 7: 開始前の確認文(`PostProcessNotice`)

**Files:**
- Modify: `Sources/STTCore/AI/PostProcessNotice.swift`
- Test: 既存の確認文のテストがあるファイル(`grep -rn PostProcessNotice Tests`)に足す。なければ `Tests/STTCoreTests/PostProcessNoticeTests.swift` を作る。

**Interfaces:**
- Produces: `PostProcessNotice.message(proofreader:structurer:overwriteCount:handEdited: [String] = [], exampleCount: Int = 0) -> String?`

文言:
- 外部の AI があり `exampleCount > 0`: 「人が直した例\(n)件も送ります。」を送信の行の後に足す。
- `handEdited` が空でない: 「人が直した完成品を上書きします: A、B、C、D、E(ほか\(n)件)。直した版は「中間ファイル/人の直し」に写して残し、直しは学習材料に加えます。」(名前は最大5件)。
- `handEdited` があれば、手元の AI だけでも nil にしない(確認を出す)。

- [ ] **Step 1: 失敗するテストを書く** — `外部に送るとき例の件数を書く`、`人が直した完成品の名前を5件まで書く`(6件で「ほか1件」)、`手元だけでも人の直しがあれば確認する`。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter PostProcessNotice` / Expected: FAIL
- [ ] **Step 3: 実装**
- [ ] **Step 4: 成功を確認** — Run: `swift test` / Expected: PASS
- [ ] **Step 5: コミット** — `git commit -m "後処理の確認文に人の直しと送る例の件数を加える"`

### Task 8: 結果のファイルを探す `ResultFiles`

**Files:**
- Create: `Sources/STTCore/Learning/ResultFiles.swift`
- Test: `Tests/STTCoreTests/ResultFilesTests.swift`

**Interfaces:**
- Produces:
  - `public struct ResultFiles: Equatable, Sendable { transcript: URL; proofread: URL?; structured: URL?; correctionTable: URL? }`
  - `public static func locate(paths: OutputPaths, title: String, publishedSource: URL?, fallback: (asr: ModelRef, proofreader: ModelRef?, structurer: ModelRef?)) -> ResultFiles`
  - `public static func corrections(table: URL, title: String) -> [CorrectionRow]`(対応表のその項目の行。時刻の列は `hh:mm:ss` を秒に戻す)

規則: 元のファイルが `中間ファイル/文章構成/<asr>/<p>__<s>/<title>.txt` なら、`transcript = 文字起こし/<asr>/<title>.txt`、`proofread = <p> が「校正なし」でなければ 校正/<asr>/<p>/<title>.txt`、`structured = 元のファイル`。`中間ファイル/校正/<asr>/<ai>/<title>.txt` なら、`proofread = 元のファイル`、`structured = nil`。対応表は `proofread` と同じフォルダの `対応表.tsv`。元のファイルがなければ `fallback` から `OutputPaths` の関数で作る。

- [ ] **Step 1: 失敗するテストを書く** — `構成の元から各工程を探す`、`校正の元から探す`、`元がなければ今の設定で探す`、`対応表からその項目の行を読む`。
- [ ] **Step 2: 失敗を確認** — Run: `swift test --filter ResultFilesTests` / Expected: FAIL
- [ ] **Step 3: 実装**
- [ ] **Step 4: 成功を確認** — Run: `swift test --filter ResultFilesTests` / Expected: PASS
- [ ] **Step 5: コミット** — `git commit -m "完成品の元から各工程の結果のファイルを探す"`

### Task 9: アプリのモデルと一覧(選択、直しあり、確認)

**Files:**
- Modify: `Sources/STTGUI/AppModel.swift`, `Sources/STTGUI/ItemListView.swift`, `Sources/STTGUI/InspectorView.swift`, `Sources/STTGUI/SettingsSheet.swift`

**Interfaces:**
- Consumes: Task 3, 4, 6, 7
- Create: `Sources/STTCore/Learning/ResultRef.swift`(`public struct ResultRef: Codable, Hashable, Sendable { outputRoot; inputRoot; title }`。Task 10 はこれを使う)
- Produces(`AppModel`):
  - `@Published var learning = LearningLibrary()`、`func updateLearning(_ change: (inout LearningLibrary) -> Void)`(変更して保存。失敗は `message` に出す)
  - `@Published var handEdited: Set<String>`(`refreshPhases` で `store.isHandEdited` から作る)
  - `@Published var selection: String?`(一覧の選択。実行の対象とは別)
  - `@Published var editing: Set<ResultRef>`(結果の窓で編集中の項目)。開始前の照合は、`outputRoot` が現在の出力先のものだけ(R2)
  - `func outputStore() -> OutputStore?`

内容:
- 起動時に `LearningStore(url: .defaultURL).load()` を読む。読めなかったときは `message` に知らせる。
- `postProcessJob` に `LearningHook` を渡す(`active(for:)` の例、`folder` は対象フォルダのパス、`learn` は MainActor で `updateLearning { $0.merge(...) }`)。
- `requestPostProcess`: `editing` に対象の項目があれば開始せず `message = "編集中の完成品があります。保存するか取り消してから開始してください"`。上書きする人の直し = 対象のうち `handEdited` にあり、`redo` か、校正・構成が完了でない項目。`PostProcessNotice.message(..., handEdited:, exampleCount:)` を使い、`handEdited` があれば `destructive` にする。確認ダイアログの「開始」の処理でも、実行の直前に `editing` を照合し、あれば開始せず同じ理由を出す(R3)。
- 一覧: `List(visible, selection: $model.selection)`。選んだ行の末尾に「結果を開く」(`openWindow(id: "result", value: ResultRef(...))`)、行のダブルクリックでも開く。`handEdited` の項目は構成の欄の表示に「・直しあり」を足す(なければ校正の欄)。絞り込みで選択が見えなくなったら `selection = nil`。
- 右側の校正と文章構成の欄に、「人の直しから学んだ例: 校正に N件、文章構成に M件を渡します」と「学習材料を管理…」(`openWindow(id: "learning")`)。詳細設定にも同じボタン。

- [ ] **Step 1: 実装する**
- [ ] **Step 2: ビルド** — Run: `swift build` / Expected: 警告なしで成功
- [ ] **Step 3: 全テスト** — Run: `swift test` / Expected: PASS
- [ ] **Step 4: コミット** — `git commit -m "一覧で項目を選び、人の直しを表示し、学習材料を後処理に渡す"`

### Task 10: 結果の窓

**Files:**
- Create: `Sources/STTGUI/ResultWindow.swift`
- Modify: `Sources/STTGUI/STTGUIApp.swift`

**Interfaces:**
- Consumes: `ResultFiles`(Task 8)、`TextDiff`(Task 1)、`LearningExtractor`(Task 2)、`OutputStore` の Task 4 の関数、`AppModel`(Task 9)
- Produces: `WindowGroup("結果", id: "result", for: ResultRef.self) { $ref in ResultWindow(model: model, ref: ref) }`。窓は `ref.outputRoot` から作った OutputStore だけを読み書きする(R2)。一覧の「結果を開く」とダブルクリックは `openWindow(id: "result", value: ResultRef(...))`。`model.editing` は `Set<ResultRef>`。

内容(モック 2 のとおり):
- タブ: 文字起こし / 校正 / 文章構成 / 完成品。初めは完成品。ない工程は「まだありません」と理由。
- 校正: `TextDiff.pieces(from: 文字起こし, to: 校正)` を AttributedString にし、削除は打ち消し線とオレンジ、挿入は青。右側に `ResultFiles.corrections` の行。
- 文字起こし、文章構成: 読むだけ(選択とコピーはできる)。
- 完成品: 表示中は「AIの版を写したもの」/「人が直した版」。「直す」で `TextEditor` の編集にし、`model.editing` に入れる。右側に `LearningExtractor.changes(ai:edited:)` の一覧(入力が止まって0.5秒後に更新。画面の外で計算し、入力が続けば前の計算を取り消す。保存時の分類も画面の外で行い、終わるまで保存を二重に実行させない。R6)と各行の「学習に使う」チェック。学ばない行は理由を出す。「保存」で `saveFinished` → チェックした例を `merge` → 帯「保存しました。N件を学習材料に加えました。」。「取り消す」で元に戻す。人が直した版には「AIの版に戻す…」(確認の後 `revertFinished`)。
- 実行中(`model.isRunning`)は「直す」を押せず、理由をヘルプに出す。
- 編集中に窓を閉じようとしたら、`dismissalConfirmationDialog`(macOS 15 以降の標準機能)で保存・取り消し・続けるを尋ねる(R3)。
- アプリの終了(⌘Q など)でも、`STTGUIApp.swift` の `applicationShouldTerminate` で `model.editing` が空でなければ確認し、キャンセルなら `.terminateCancel` を返す(R3)。
- 本文の中に違いの色を付けるのは、編集中は任意(設計書のとおり)。

- [ ] **Step 1: 実装する**
- [ ] **Step 2: ビルド** — Run: `swift build` / Expected: 成功
- [ ] **Step 3: コミット** — `git commit -m "結果の窓で各工程を読み、完成品を直して学ぶ"`

### Task 11: 学習材料の窓

**Files:**
- Create: `Sources/STTGUI/LearningWindow.swift`
- Modify: `Sources/STTGUI/STTGUIApp.swift`

**Interfaces:**
- Consumes: `AppModel.learning`, `updateLearning`(Task 9)
- Produces: `Window("学習材料", id: "learning") { LearningWindow(model: model) }`

内容(モック 3 のとおり): 説明文、絞り込み(すべて / 校正 / 文章構成、件数つき)、「指示に渡す例の上限」(1〜200)、表(使う、種類、直す前→直した後、直した項目、日付、削除)、保存場所と「Finderで表示」。実行中も編集できる(次の実行から効く)。

- [ ] **Step 1: 実装する**
- [ ] **Step 2: ビルドと全テスト** — Run: `swift build && swift test` / Expected: 成功、PASS
- [ ] **Step 3: コミット** — `git commit -m "学習材料の窓を追加する"`

### Task 12: 文書と実機の確認

**Files:**
- Modify: `README.md`、`docs/superpowers/specs/2026-12-01-review-and-learning-design.md`(実装で決めたことを末尾に記録)

- [ ] **Step 1: README に、結果の窓、完成品の修正、学習材料、つなぎの言葉の削除を書く**
- [ ] **Step 2: アプリを作り直す** — 処理中でないことを `pgrep -x STTGUI` と子プロセスで確かめてから `scripts/bundle.sh`
- [ ] **Step 2.5: 指示の確認(R5)** — 作った短い文章(つなぎの言葉「えー」「あの」、否定「効果はない」、数字「3回」、固有名詞、余分な「。」を含む)で、新しい校正の指示を Claude(sonnet)に1回送り、`Proofreader.parse` と `apply` を通した結果を確かめる。実データは送らない。Expected: つなぎの言葉と余分な「。」が消え、否定、数字、固有名詞が残る。結果はそのまま報告する(合わなければ指示を直して報告する)。
- [ ] **Step 3: 実機で確かめる** — 実データの出力先で: 一覧の選択と「結果を開く」、4つのタブ、002 の完成品で例の直し2件を保存して学習材料に入ること、学習材料の窓での「使う」の切り替えと削除。ユーザーの実データの完成品を書き換える前に、ユーザーに確認する。002 の校正を Claude で作り直し、例と同じ直しが出るかを確かめる(作り直しは外部送信と上書きを伴うので、実行前にユーザーに確認する)。
- [ ] **Step 4: コミット** — `git commit -m "結果の表示と学習の説明を文書に加える"`

---

## Plan Eng Review(対象: この計画 docs/superpowers/plans/2026-12-01-review-and-learning.md)

### Scope record
feature answers: 削減・延期の提案なし(すべて承認済みの設計書の範囲); structure: A(計画のまま、D2); accepted scope: 計画の Task 1〜12 のファイル構成と機能; pending remedies: R1 以降

### Scope Challenge の結果
No issues found(scope accepted as-is)。再利用: AIClient、OutputStore の published.json、CorrectionTable。新しい配布物なし。TODOS.md なし。
検索の代わりに手元の SDK を確認: SwiftUI `dismissalConfirmationDialog`(macOS 15.0 以降)[Layer 1]。

## Decision ledger

### R1: 後処理で何も作らなかった項目の、人が直した完成品の扱い
Finding: 1, CRITICAL, 9/10, Sources/STTCore/Jobs/PostProcessJob.swift:133 `try await store.publish(title: item.title, from: finished, force: false)` と Sources/STTCore/OutputStore.swift:186 `if !force && sources[title] == key(source) && FileManager.default.fileExists(atPath: destination.path) { return }`(元のファイルが前回と違えば、force でなくても上書きする)。レビュー担当: plan-eng-review(Claude)
Plan baseline: 計画 Task 4 は「force で上書きするとき、完成品が人の直しなら、先に写す」。Task 6/9 の学習と確認も force と未完了の項目だけ。承認済み設計書は「上書きする前に、人が直した版を写して残す」
Runtime evidence: コードを読んだ結果(静的)。例: AI の設定を前に使った組み合わせに戻して後処理を実行すると、全工程が完了扱いで何も生成せず、この経路で完成品が書き換わる
Comparison grid:
| 行 | 現状 | A | B |
| 何も作らない経路で、完成品が人の直しのとき | 指定なし(元が変われば写しなしで上書き) | 書き換えない(完成品を残す) | 写しと学習をしてから書き換え、開始前の確認にも含める |
| 作り直して上書きする経路の写し・学習・確認 | 設計書と計画どおり(承認済み) | 同じ | 同じ |
| 人の直しでない完成品の書き換え | 現行どおり | 同じ | 同じ |
Question D3:
D3 — 後処理で何も作り直さなかったとき、人が直した完成品はどうしますか？ <gstack-qid:plan-eng-review-r1-skipped-publish>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘1(重大、確度9/10)。
ELI10: 今のコードは、後処理で何も作り直さない場合でも、完成品の元になる出力が前回と違えば、完成品を書き換えます(OutputStore.swift:186)。たとえば AI の設定を以前の組み合わせに戻して実行すると起きます。計画では、写しを残すのは「作り直して上書きするとき」だけなので、人の直しが写しも確認もなしに消えます。
Stakes if we pick wrong: 人が直した完成品が、知らせも写しもなく失われます。設計書が「失敗とみなす」と決めたことです。
Recommendation: A。何も新しく作っていないので、書き換える理由がなく、変更も最小です。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 直しがあれば書き換えない (recommended)
  ✅ 何も生成していない実行で、人の直しが失われることがなくなり、確認画面も増えません。実装は小さく、テストは1件です。(人: 約1時間 / CC: 約5分)
  ❌ 設定を以前の組み合わせに戻しても、完成品は直した版のままで、その設定の AI の版には自動で替わりません。
B) 写してから書き換える
  ✅ 完成品が常に今の設定の AI の版になり、直しは写しと学習材料に残ります。(人: 約3時間 / CC: 約15分)
  ❌ 確認の対象を「何も作らない項目」にも広げる必要があり、判定が複雑になります。直した内容が完成品から消えます。
Net: 直した完成品を守る単純さと、今の設定に合わせる一貫性のどちらを取るかです。
Header: 直しの保護
Options:
A) 書き換えない (recommended)
✅ 何も生成しない実行で、人の直しが失われず、確認画面も増えません(人: 約1時間 / CC: 約5分)。
✅ 変更が小さく、テストは1件で済みます。
❌ 設定を戻しても、完成品はその設定の AI の版に自動では替わりません。
B) 写して書き換え
✅ 完成品が常に今の設定の AI の版になり、直しは写しと学習材料に残ります(人: 約3時間 / CC: 約15分)。
✅ 上書きの経路の扱いがすべて同じになります。
❌ 確認の対象と判定が複雑になり、完成品から直しが消えます。

State: approved
Actual answer: A) 書き換えない(D3)
Accepted scope: publish(force: false)は、完成品が人の直しのとき何も書かない。published.json と写した版も変えない。Task 4 に反映し、テスト「何も作らない公開は人の直しを残す」を足す。作り直して上書きする経路の写し・学習・確認は変えない。

### R2: 結果の窓が指す出力先
Finding: 2, CRITICAL, 8/10, 計画:346 `WindowGroup("結果", id: "result", for: String.self)` と Sources/STTCore/Models.swift:5 `public var id: String { title }`。窓はタイトルだけを持つので、開いたまま対象フォルダや出力先を変えると、保存は新しい出力先の同名の完成品を書き換える。レビュー担当: plan-eng-review(Claude)
Plan baseline: 計画 Task 9/10: `openWindow(id: "result", value: item.id)`、窓は `model` の現在の出力先を使う
Runtime evidence: 項目の id はタイトルのみ(静的)。出力先は画面の上の欄や、ドロップでいつでも変えられる
Comparison grid:
| 行 | 現状 | A | B |
| 窓が指す場所 | タイトルだけ(出力先は今の設定) | 開いた時点の出力先・対象フォルダ・タイトルを窓が持つ | 出力先か対象を変えたら結果の窓を閉じる(編集中は先に保存か取り消しを尋ねる) |
| 後処理開始前の「編集中」の確認 | 項目の id で照合(承認前の案) | 同じ出力先の項目だけを照合 | 同じ(窓は常に今の出力先) |
Question D4:
D4 — 結果の窓は、どの出力先の項目を指すことにしますか？ <gstack-qid:plan-eng-review-r2-window-target>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘2(重大、確度8/10)。
ELI10: 計画では、結果の窓は項目のタイトルしか覚えていません。窓を開いたまま出力先を別のフォルダに変えて保存すると、変更後の出力先にある同じ名前の完成品を書き換えてしまいます。「001_…」のような名前は、フォルダが違っても重なりやすいものです。
Stakes if we pick wrong: 別のフォルダの完成品が、気づかないうちに上書きされます。
Recommendation: A。窓が自分の対象を覚えるので、出力先を変えても誤った書き込みが起きず、編集中の内容も失われません。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 窓が対象を覚える (recommended)
  ✅ 出力先を変えても、窓は開いた時点の完成品だけを読み書きするので、取り違えが起きません。(人: 約2時間 / CC: 約10分)
  ❌ 窓の値が文字列ではなく型になり、窓の中で別の出力先の保存先を作る分、少し複雑になります。
B) 変えたら窓を閉じる
  ✅ 窓は常に今の出力先を指すので、作りが単純なままで、画面の表示も一覧と一致します。(人: 約2時間 / CC: 約10分)
  ❌ 出力先を変えるたびに窓が閉じ、編集中なら確認が割り込みます。ドロップでの切り替えにも確認が要ります。
Net: 窓の独立性と、作りの単純さのどちらを取るかです。
Header: 窓の対象
Options:
A) 窓が対象を覚える (recommended)
✅ 出力先を変えても、開いた時点の完成品だけを読み書きし、取り違えが起きません(人: 約2時間 / CC: 約10分)。
✅ 編集中の内容も失われません。
❌ 窓の値が型になり、窓の中で別の保存先を作る分、少し複雑です。
B) 変えたら窓を閉じる
✅ 窓は常に今の出力先を指し、作りが単純で一覧と一致します(人: 約2時間 / CC: 約10分)。
✅ 保存先の取り違えが起きません。
❌ 変えるたびに窓が閉じ、編集中の確認や、ドロップの切り替えへの確認が要ります。

State: approved
Actual answer: A) 窓が対象を覚える(D4)
Accepted scope: 結果の窓の値を `ResultRef { outputRoot: String; inputRoot: String; title: String }`(Codable, Hashable)にする。窓は `outputRoot` から作った OutputStore で読み書きし、学習材料の `folder` は `inputRoot` を使う。「編集中」の照合は `ResultRef` の `outputRoot` が現在の出力先と同じ項目だけにする。Task 9/10 に反映する。

### R3: 未保存の編集が失われる経路
Finding: 3, INFORMATIONAL, 8/10, 計画:354「編集中に窓を閉じようとしたら、保存・取り消し・続けるを尋ねる(`NSWindow` の delegate で `windowShouldClose`…)」、Sources/STTGUI/STTGUIApp.swift:7-13 `applicationShouldTerminate` は `stopAndWait()` だけ。⌘Q やメニューの「終了」では未保存の編集が確認なしに消える。後処理の確認ダイアログを開いた後で編集を始めて「開始」を押すと、編集中の項目も実行される。レビュー担当: plan-eng-review(Claude)
Plan baseline: 計画 Task 9/10: 窓を閉じるときの確認と、開始前の「編集中」の確認(確認ダイアログを出す前の1回)
Runtime evidence: 手元の SDK に SwiftUI `dismissalConfirmationDialog`(macOS 15.0+)がある。これが ⌘Q でも出るかは未確認
Comparison grid:
| 行 | 現状 | A | B |
| 窓を閉じるとき | 確認する(windowShouldClose。計画) | `dismissalConfirmationDialog` で確認する | 同じ |
| アプリを終了するとき(⌘Q など) | 指定なし(編集が消える) | `editing` があれば「保存せず終了するか」を尋ね、キャンセルできる | 指定なし |
| 確認ダイアログの後で編集を始めた場合 | 指定なし(実行される) | 実行の直前にも `editing` を確かめ、あれば開始しない | 指定なし |
Question D5:
D5 — 保存していない編集が消える経路は、どこまで防ぎますか？ <gstack-qid:plan-eng-review-r3-unsaved-edits>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘3(注意、確度8/10)。
ELI10: 計画では、結果の窓を閉じるときだけ確認します。⌘Q でアプリを終了すると、保存していない直しが確認なしに消えます。また、後処理の確認画面が出た後で完成品を直し始め、「開始」を押すと、編集中の項目が上書きされます。
Stakes if we pick wrong: 手で直した文章が、知らないうちに失われます。
Recommendation: A。どちらも手で直した内容を失う経路で、直しを守ることがこの機能の目的なので、まとめて防ぐのが完全な対応です。
Completeness: A=10/10, B=6/10
Pros / cons:
A) 3つの経路を防ぐ (recommended)
  ✅ 窓を閉じる、アプリを終了する、確認の後で直し始める、のどれでも直しが失われません。(人: 約3時間 / CC: 約15分)
  ❌ アプリ終了の処理に分岐が1つ増え、実機で ⌘Q を確かめる手間が要ります。
B) 窓を閉じるときだけ
  ✅ 実装が最も小さく、窓を閉じる操作では直しが守られます。(人: 約1時間 / CC: 約5分)
  ❌ ⌘Q と、確認の後の編集開始では、直しが確認なしに消えます。
Net: 追加の小さな手間で、直しを失う経路を全部ふさぐかどうかです。
Header: 未保存の保護
Options:
A) 3経路を防ぐ (recommended)
✅ 窓を閉じる、アプリ終了、確認後の編集開始のどれでも直しが失われません(人: 約3時間 / CC: 約15分)。
✅ 直しを守るというこの機能の目的に合います。
❌ アプリ終了の分岐が増え、⌘Q の実機確認が要ります。
B) 窓を閉じる時だけ
✅ 実装が最小で、窓を閉じる操作では直しが守られます(人: 約1時間 / CC: 約5分)。
✅ アプリ終了の処理に手を入れません。
❌ ⌘Q と、確認後の編集開始では、直しが消えます。

State: approved
Actual answer: A) 3経路を防ぐ(D5)
Accepted scope: (1) 結果の窓を閉じるときは `dismissalConfirmationDialog` で保存・取り消し・続けるを尋ねる。(2) `applicationShouldTerminate` は、`model.editing` が空でなければ「保存せず終了するか」の確認を出し、キャンセルなら `.terminateCancel` を返す。(3) 後処理の確認ダイアログの「開始」の実行直前にも `editing` を照合し、あれば開始せず理由を出す。Task 9/10 に反映し、実機で ⌘Q を確かめる。

### R4: 短い削除の受け付けで、意味が反転する直しが通る
Finding: 4, CRITICAL, 8/10, 計画:225「`correct` が `wrong` から連続した1か所を消したもの → 消した長さが6以下なら受け付ける」。`wrong="効果はない"`, `correct="効果は"` は消した「ない」が2文字なので通る。「3回」の「3」を消す直しも通る。Sources/STTCore/PostProcess/Proofreader.swift:169 の現在の検査は削除そのものを捨てている。レビュー担当: plan-eng-review(Claude)
Plan baseline: ユーザーの判断(2026-12-01)「消してよい言葉の一覧は持たず、AI への指示で対応する」。設計書: 6文字以内の削除を受け付ける。新しい根拠: 否定語や数字の削除も同じ条件で通る
Runtime evidence: 条件を読んだ結果(静的)。AI が実際にこの誤りを出すかは未確認
Comparison grid:
| 行 | 現状 | A | B |
| 消す部分に否定語(ない・ませ・なかっ)か数字がある削除 | 通る(計画) | 捨てる(対応表に「未反映(否定語・数字の削除)」) | 通る |
| つなぎの言葉の削除(消す部分6文字以内) | 通す(承認済み) | 同じ | 同じ |
| どの言葉を消すかの判断 | AI への指示(ユーザーの判断) | 同じ(消してよい言葉の一覧は作らない) | 同じ |
Question D6:
D6 — 短い削除のうち、否定の言葉や数字を消す直しは、アプリで捨てますか？ <gstack-qid:plan-eng-review-r4-negation-delete>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘4(重大、確度8/10)。
ELI10: 計画では、6文字以内を消すだけの直しは受け付けます。そのため「効果はない」を「効果は」にする直しや、「3回」の「3」を消す直しも通ります。AI が誤ると、話の意味が反対になったり、数が消えたりします。どの言葉を消すかは AI に任せる方針は変えず、危ない2種類だけをアプリで止める案です。
Stakes if we pick wrong: 完成品の内容が、気づきにくい形で反対の意味になります。設計書が「失敗とみなす」と決めたことです。
Recommendation: A。消してよい言葉の一覧は作らず、小さな例外を1つ足すだけで、意味の反転と数の欠落を防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 否定語と数字の削除は捨てる (recommended)
  ✅ 意味が反対になる直しと数の欠落をアプリが確実に止め、消さなかった理由が対応表に残ります。(人: 約1時間 / CC: 約5分)
  ❌ まれに、言い直しの中の「ない」などの正しい削除も、反映されずに対応表に残ります。
B) 指示だけに任せる(計画のまま)
  ✅ アプリ側の例外が増えず、AI の判断だけで消す言葉が決まる単純な作りのままです。(人: 0時間 / CC: 0分)
  ❌ AI が誤ると、否定や数字が消えた完成品ができ、読むだけでは気づきにくいままです。
Net: 小さな例外を1つ持つ手間と、意味の反転を確実に防ぐ安心のどちらを取るかです。
Header: 危ない削除
Options:
A) 否定と数字は捨てる (recommended)
✅ 意味の反転と数の欠落を確実に止め、理由が対応表に残ります(人: 約1時間 / CC: 約5分)。
✅ 消してよい言葉の一覧は作りません。
❌ まれに、言い直しの中の正しい削除も反映されません。
B) 指示だけに任せる
✅ アプリ側の例外が増えず、作りが単純なままです(人: 0時間 / CC: 0分)。
✅ 消す言葉の判断がすべて AI の指示に集まります。
❌ 否定や数字が消えた完成品ができても、気づきにくいままです。

State: approved
Actual answer: A) 否定と数字は捨てる(D6)
Accepted scope: 短い削除の検査で、消す部分に「ない」「ませ」「なかっ」か数字(半角・全角の数字と一二三四五六七八九十百千万)があれば、「未反映(否定語・数字の削除)」で捨てる。消してよい言葉の一覧は作らない。整合のための同じ条件を `LearningExtractor` の「つなぎの言葉」の分類にも当て、当たるものは「学ばない」にする(当てないと、学んだ例を校正の検査が捨てるため)。Task 2 と Task 5 に反映し、テストを足す。

### R5: 指示を変えた校正の、実際の AI での確認
Finding: 5, INFORMATIONAL, 8/10, 計画:381(Task 12 Step 3)は 002 の1件だけを確かめる。校正の指示は「話し言葉は直さない」にあるつなぎの言葉の例外と句読点の直しを加える(Task 5)。単体テストは指示の文字列と検査だけで、AI が何を消すかは確かめない。レビュー担当: plan-eng-review(Claude)
Plan baseline: 計画 Task 12: 002 の校正を Claude で作り直し、例と同じ直しが出るかを確かめる(実行前にユーザーに確認)
Runtime evidence: 未確認(新しい指示で AI を動かしたことがない)
Comparison grid:
| 行 | 現状 | A | B |
| 新しい指示の AI での確認 | 002 の1件だけ | 作った短い文章(つなぎの言葉、否定、数字、固有名詞、余分な句点を含む)を Claude(sonnet)で1回実行し、結果を報告する。実データは送らない | 002 の1件だけ |
| 002 の実データでの確認 | 実行前に確認 | 同じ | 同じ |
Question D7:
D7 — 指示を変えた校正は、実際の AI でどこまで確かめますか？ <gstack-qid:plan-eng-review-r5-prompt-eval>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘5(注意、確度8/10)。
ELI10: 自動テストでは、AI への指示の文と、アプリ側の検査だけを確かめます。新しい指示で AI が何を消し、何を残すかは分かりません。計画では実データ002の1件だけを試しますが、002 には「えー」のようなつなぎの言葉がないかもしれず、消す直しを確かめられません。
Stakes if we pick wrong: 実際の会議の文字起こしで、AI が意味のある言葉を消すか、つなぎの言葉を残すことに、使うまで気づけません。
Recommendation: A。作った短い文章なら外部に大事な情報を送らず、数分と少ない利用量で、消す・残すの両方を確かめられます。
Completeness: A=10/10, B=6/10
Pros / cons:
A) 作った文章で確かめる (recommended)
  ✅ つなぎの言葉が消え、否定、数字、固有名詞が残ることを、実際の Claude で確かめられます。(人: 約1時間 / CC: 約10分)
  ❌ Claude を1回呼ぶ分の利用量がかかり、1回の結果なので毎回同じとは限りません。
B) 002 の1件だけ(計画のまま)
  ✅ 追加の AI 呼び出しがなく、実際の自分のデータでの結果だけを見て判断できます。(人: 0時間 / CC: 0分)
  ❌ つなぎの言葉の削除を確かめられないまま、会議の文字起こしに使うことになります。
Net: 少しの利用量で、消す直しの振る舞いを使う前に確かめるかどうかです。
Header: AI確認
Options:
A) 作った文章で確かめる (recommended)
✅ つなぎの言葉が消え、否定・数字・固有名詞が残るかを実際の Claude で確かめます(人: 約1時間 / CC: 約10分)。
✅ 実データは送りません。
❌ Claude の利用量がかかり、1回の結果は毎回同じとは限りません。
B) 002 の1件だけ
✅ 追加の AI 呼び出しがなく、自分のデータの結果だけで判断します(人: 0時間 / CC: 0分)。
✅ 作業が増えません。
❌ つなぎの言葉の削除は確かめられないままです。

State: approved
Actual answer: A) 作った文章で確認(D7)
Accepted scope: 実装後に、作った短い文章(つなぎの言葉、否定、数字、固有名詞、余分な句点を含む)で新しい校正の指示を Claude(sonnet)に1回送り、アプリの検査を通した結果を報告する。実データは送らない。Task 12 の Step 3 に足す。002 の実データでの確認は変えない。

### R6: 大きな書き換えの差分で、画面が止まる
Finding: 6, INFORMATIONAL, 8/10, 計画:352「右側に `LearningExtractor.changes(ai:edited:)` の一覧(入力が止まって0.5秒後に更新)」。実測(手元の試験プログラム): 小さな直しは2万文字で0.00秒。本文の丸ごと書き換えは980文字で0.04秒、1,960文字で0.15秒、3,920文字で0.58秒と、文字数の2乗で増える。3万文字なら数十秒と推定(実測ではない)。レビュー担当: plan-eng-review(Claude)
Plan baseline: 計画 Task 10: 差分を画面の処理として計算する(スレッドの指定なし)
Runtime evidence: 上の実測(Swift の `CollectionDifference`)。実際の完成品は約8,000バイト(約2,700文字)
Comparison grid:
| 行 | 現状 | A | B |
| 差分の計算 | 指定なし(画面の処理) | 画面の外で計算し、入力が続けば前の計算を取り消す。保存時も画面の外で計算する | 指定なし |
Question D8:
D8 — 直しの一覧の計算は、画面を止めない形にしますか？ <gstack-qid:plan-eng-review-r6-diff-offmain>
Project/branch/task: STT-GUI(main)の、結果の表示と学習の実装計画です。指摘6(注意、確度8/10)。
ELI10: 直した内容と AI の版の違いは、文章が長く、直す量が多いほど、計算に時間がかかります。実測では、本文を丸ごと書き換えると約4,000文字で0.6秒かかり、長い会議では数十秒になりそうです。画面の処理の中で計算すると、その間、画面が固まります。
Stakes if we pick wrong: 長い会議の文章を大きく書き直したとき、アプリが固まったように見えます。
Recommendation: A。計算の場所を変えるだけで、実装は小さく、長い文章でも画面が止まりません。
Completeness: A=10/10, B=6/10
Pros / cons:
A) 画面の外で計算する (recommended)
  ✅ 長い会議の文章を大きく書き直しても、入力や画面の操作が止まらなくなります。(人: 約1時間 / CC: 約10分)
  ❌ 計算の取り消しと結果の受け渡しの分、作りが少し複雑になります。
B) 画面の処理のまま
  ✅ 作りが最も単純で、今の完成品の大きさ(約2,700文字)ではほぼ一瞬で終わります。(人: 0時間 / CC: 0分)
  ❌ 長い文章を大きく書き直すと、画面が数秒から数十秒固まります。
Net: 少しの複雑さと、長い文章でも固まらないことのどちらを取るかです。
Header: 差分の計算
Options:
A) 画面の外で計算 (recommended)
✅ 長い文章を大きく書き直しても、画面が止まりません(人: 約1時間 / CC: 約10分)。
✅ 保存時の処理も同じ仕組みにできます。
❌ 取り消しと結果の受け渡しの分、少し複雑です。
B) 画面の処理のまま
✅ 作りが最も単純で、今の大きさならほぼ一瞬です(人: 0時間 / CC: 0分)。
✅ 追加の実装がありません。
❌ 長い文章の大きな書き直しで、数秒から数十秒固まります。

State: approved
Actual answer: A) 画面の外で計算(D8)
Accepted scope: 結果の窓の直しの一覧は `Task.detached` などで画面の外で計算し、入力が続けば前の計算を取り消す。保存時の分類も同じく画面の外で行い、結果が出るまで保存を二重に実行させない。Task 10 に反映する。

### Outside Voice(Claude の別エージェント、外部送信なし。Codex は使わない=D9)
指摘6件。6件目(Task 9 が Task 10 の型を使う、重なるテスト)は事実の訂正として反映済み(振る舞いの変更なし)。

### R7: 写した版がない出力先で、作り直しの後に AI の版を読む
Finding: 7, CRITICAL, 9/10, Sources/STTCore/Jobs/PostProcessJob.swift:138-140(校正・構成が出力を書き換えた後に publish)と計画 Task 4/6(写した版がなければ published.json の元ファイルを「AI の版」にする)。同じ AI で作り直すと元ファイルが新しくなり、直していない完成品が「人の直し」になって AI どうしの違いを逆向きに学ぶ。reviewer: Claude subagent
Plan baseline: 設計書「写した版がない古い項目は published.json の元のファイルを使う」
Runtime evidence: コードの順序(静的)。既存のデータはすべて写した版がない
Comparison grid: | 行 | 現状 | A | B | C | D |
| 写した版がない項目の AI の版 | publish.json の元ファイル(作り直し後に読む) | どの工程も書き換える前に写した版を作る。元ファイルが完成品より新しいなど信用できなければ、上書き前に写しを残し、学習はしない | 現状のまま | 調べる(変更は保留) | 保留 |
| ほかの承認済みの事項(R1〜R6) | 承認済み | 同じ | 同じ | 同じ | 同じ |
Question D10:
D10 — 写した版がない今の出力先で、作り直しの前に「AI の版」を確定しますか？ <gstack-qid:plan-eng-review-r7-baseline>
Project/branch/task: STT-GUI(main)の計画レビュー、別視点の指摘(重大)。
ELI10: 「人が直したか」は、完成品と「AI の版」を比べて判断します。今のデータには「AI の版」の写しがなく、計画では作り直しの後で元の出力を読むため、AI の新しい出力と古い完成品を比べてしまいます。直していない完成品が「人の直し」になり、AI どうしの違いが逆向きに学ばれます。002 を含む今のすべてのデータが当てはまります。
Stakes if we pick wrong: 誤った例が学習材料に入り、次の校正が正しい直しを打ち消します。
Recommendation: A。書き換える前に写しを作るだけで原因がなくなります。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 直す (recommended)
  ✅ 作り直しの前に「AI の版」を固定するので、AI どうしの違いを人の直しと誤認しなくなります。
  ✅ 信用できない古い項目は、写しだけ残して学習せず、失うものがありません。(CC: 約15分)
  ❌ 古い項目では、アプリの外で直した内容が学習されないことがあります。
B) 現状のまま
  ✅ 追加の実装がなく、新しく作る項目では正しく動きます。(CC: 0分)
  ✅ 作りが単純なままです。
  ❌ 今あるすべてのデータで、誤った学習が起こりえます。
C) 調べてから決める
  ✅ 実際に誤認が起きるかを小さな試験で確かめてから決められます。
  ✅ 範囲を限った調査なので、コードは変えません。
  ❌ 実装の開始が遅れ、結論は静的な読みと変わらない見込みです。
D) 保留
  ✅ ほかの作業を先に進められ、この提案だけを後回しにできます。
  ✅ 承認済みの内容は変わりません。
  ❌ この問題は未解決のまま残り、実装しても残ります。
Net: 少しの実装で、誤った学習の原因を消すかどうかです。
Header: AIの版
Options:
A) 直す (recommended)
✅ 作り直しの前にAIの版を固定し、AIどうしの違いを人の直しと誤認しません。
✅ 信用できない古い項目は、写しを残して学習しません(CC: 約15分)。
❌ 古い項目では、外で直した内容が学習されないことがあります。
B) 現状のまま
✅ 追加の実装がなく、新しい項目は正しく動きます。
✅ 作りが単純なままです。
❌ 今のすべてのデータで誤った学習が起こりえます。
C) 調べてから
✅ 小さな試験で実際に起きるか確かめて決められます。
✅ コードは変えません。
❌ 実装の開始が遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は未解決のまま残ります。
State: approved
Actual answer: A) 直す(D10)
Accepted scope: どの工程も書き換える前に、写した版がなく published.json の元ファイルがある項目は写した版を作る(`OutputStore.captureBaseline(title:)`)。元ファイルがない、published.json が読めない、または元ファイルが完成品より新しい場合は信用せず、写した版を作らない。信用できる写しがないまま完成品が変わるときは、先に人の直しの写し(`handEditBackup`)に残し、学習はしない。Task 4/6 に反映し、「同じ出力先に作り直す古い項目」のテストを足す。

### R8: 言い換えが、短い削除2つに分かれて学ばれる
Finding: 8, CRITICAL, 9/10, 計画 Task 2(まとまりは1文字でも同じ文字があると分かれる)。「大事なんですね。→大事です。」は「なん」「ね」の削除に分かれ、両方が filler になる。計画のテスト `[nil]` も通らない。reviewer: Claude subagent
Plan baseline: 承認済み設計書「言い回しの変更は学ばない」
Runtime evidence: 差分の性質(静的。テストは未実行)
Comparison grid: | 行 | 現状 | A | B | C | D |
| 近い直しの扱い | 1文字でも同じ文字があると別々に分類 | 同じ文(区切り「。？！?!」と改行の間)で、変わっていない文字が6文字以下しか挟まらない直しはまとめ、2つ以上の言葉の直しを含むまとまりは「言い回し」(学ばない) | 現状 | 調べる | 保留 |
| 句読点だけの直しが隣り合う場合 | 句読点 | 同じ(まとめても句読点だけなら句読点) | 同じ | 同じ | 同じ |
Question D11:
D11 — 近くに複数ある直しは、まとめて言い回しの変更とみなしますか？ <gstack-qid:plan-eng-review-r8-group-hunks>
Project/branch/task: STT-GUI(main)の計画レビュー、別視点の指摘(重大)。
ELI10: 「大事なんですね。」を「大事です。」に直すと、差分の計算では「なん」を消す直しと「ね」を消す直しの2つに分かれます。どちらも短いので、「つなぎの言葉」として学ばれてしまいます。AI が意味のある言葉を消すよう教わることになり、計画に書いたテストも通りません。
Stakes if we pick wrong: 言い回しの書き直しが削除の例として学ばれ、次の校正で話の内容が変わります。
Recommendation: A。近い直しをひとまとまりにして、言葉の直しが複数あれば学ばないだけで防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) まとめて判断する (recommended)
  ✅ 言い換えが削除の例に化けるのを止め、承認済みの「言い回しは学ばない」を守れます。
  ✅ 句点だけの直しや単独の用語の直しは、今までどおり学べます。(CC: 約20分)
  ❌ 近くにある別々の用語の直し2件は、まとめて学ばれないことがあります。
B) 現状のまま
  ✅ 追加の判定がなく、直しは1件ずつ分類されます。(CC: 0分)
  ✅ 実装が最も単純です。
  ❌ 言い換えが削除の例として学ばれ、テストも通りません。
C) 調べてから決める
  ✅ 実際の直しの例で、どの区切り方が良いか確かめてから決められます。
  ✅ コードは変えません。
  ❌ 実装の開始が遅れます。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は未解決のまま残ります。
Net: 近い直しをまとめる少しの手間で、言い換えを学ばない約束を守るかどうかです。
Header: 近い直し
Options:
A) まとめて判断 (recommended)
✅ 言い換えが削除の例に化けるのを止め、言い回しは学びません。
✅ 句点や単独の用語の直しは学べます(CC: 約20分)。
❌ 近い別々の用語2件は学ばれないことがあります。
B) 現状のまま
✅ 追加の判定がなく1件ずつ分類します。
✅ 実装が最も単純です。
❌ 言い換えが削除の例になり、テストも通りません。
C) 調べてから
✅ 実例で区切り方を確かめて決められます。
✅ コードは変えません。
❌ 実装の開始が遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は未解決のまま残ります。
State: approved
Actual answer: A) まとめて判断(D11)
Accepted scope: 分類の前に、同じ文(「。？！?!」と改行で区切った範囲)の中で、変わっていない文字が6文字以下しか挟まらないまとまりを1つの組にする。組の中に言葉の直し(句読点・空白・改行だけではない直し)が2つ以上あれば、組全体を「学ばない」(言い回しの変更)にする。言葉の直しが1つ以下なら、まとまりごとに分類する。Task 2 に反映し、「大事なんですね。→大事です。」が [nil] になるテストを残し、「同じ文で近い直し2件は学ばない」「離れた用語の直し2件は学ぶ」を足す。

### R9: 自動で抜き出した例が、確認なしで使われ、外した例も復活する
Finding: 9, INFORMATIONAL, 8/10, 計画 Task 6(上書き直前の抜き出しはチェックなしで有効)、Task 10(保存でチェックを外した直しは記録されない)。次の上書きで再び抜き出され、有効な例になる。reviewer: Claude subagent
Plan baseline: 設計書(私の判断)「保存しないまま上書きするときは、直前に差分から例を抜き出して加える」
Runtime evidence: 未実装(静的)
Comparison grid: | 行 | 現状 | A | B | C | D |
| 上書き直前の抜き出し | 写した版と完成品の全差分を有効で追加 | 保存した本文を覚え、完成品がそれと同じなら抜き出さない。違えば、保存のときの差分にない直しだけを有効で追加 | 全差分を「使う」オフで追加 | 現状 | 保留 |
| 結果の窓の保存で追加する例 | チェックした直しを有効で追加 | 同じ | 同じ | 同じ | 同じ |
Question D13:
D13 — 上書き前の自動の抜き出しは、どうしますか？(調査の結果を反映した選び直し) <gstack-qid:plan-eng-review-r9-auto-extract>
Project/branch/task: STT-GUI(main)の計画レビュー、別視点の指摘(注意)。
ELI10: 調べた結果、結果の窓でチェックを外した直しと、削除した例は、次の上書きで必ず復活します。「使う」をオフにした例は復活しません。アプリで保存した本文を覚えておけば、確認済みの直しはもう抜き出さず、アプリの外で後から直した分だけを学べます。
Stakes if we pick wrong: 外した直しが指示に戻るか、外で直した内容が学ばれなくなります。
Recommendation: A。確認済みの直しだけを除けるので、復活を止めつつ、外で直した内容は自動で学べます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 確認済みは抜き出さない (recommended)
  ✅ チェックを外した直しと削除した例が復活せず、アプリの外で後から直した分は自動で学べます。
  ✅ 学ぶ内容が、人の最後の確認と一致します。(CC: 約25分)
  ❌ 保存した本文を覚える記録が1つ増え、テストも増えます。
B) 全部オフで追加する
  ✅ 実装が小さく、確認していない直しが指示に入ることがありません。(CC: 約10分)
  ✅ 内容は学習材料の窓に残り、後でオンにできます。
  ❌ アプリの外で直した内容も、人がオンにするまで反映されません。
C) 現状のまま
  ✅ 追加の実装がありません。
  ✅ アプリの外の直しが自動で反映されます。
  ❌ 外した直しと削除した例が復活します。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 復活の問題は未解決のまま残ります。
Net: 記録を1つ増やす手間で、確認の結果を尊重しながら自動の学習を保つかどうかです。
Header: 自動の抜き出し
Options:
A) 確認済みは除く (recommended)
✅ 外した直しと削除した例が復活せず、外の直しは自動で学びます。
✅ 学ぶ内容が人の確認と一致します(CC: 約25分)。
❌ 記録とテストが増えます。
B) 全部オフで追加
✅ 実装が小さく未確認の直しは指示に入りません。
✅ 後で窓からオンにできます。
❌ 外の直しもオンにするまで反映されません。
C) 現状のまま
✅ 追加の実装がありません。
✅ 外の直しが自動で反映されます。
❌ 外した直しと削除した例が復活します。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 復活の問題は残ります。
State: approved
Actual answer: A) 確認済みは除く(D13)
Accepted scope: `saveFinished` は保存した本文を `中間ファイル/保存した版/<title>.txt` にも書く。完成品を上書きする直前の抜き出しは、保存した版がなければ `changes(ai, 完成品)` の全部、完成品が保存した版と同じなら何もせず、違えば `changes(ai, 完成品)` から `changes(ai, 保存した版)` と同じ(before と after が一致する)ものを除いて有効で追加する。`publish(force: true)` と `revertFinished` は保存した版を消す。Task 4/6 に反映し、テスト「確認済みの直しは抜き出さない」「保存後に外で直した分だけ学ぶ」を足す。
History: D12 の回答は「C) 調べてから」。調査(計画の手順を読んだ静的な確認。実装はないので未実行): 復活するのは (i) 結果の窓の保存でチェックを外した直し、(ii) 学習材料の窓で削除した例で、完成品に差分が残っていれば次の上書きで必ず起きる。窓で「使う」を外した例は merge が enabled を保つので復活しない(D12 の説明の訂正)。起きるのはその項目の完成品が上書きされるときだけ。新しい案: アプリで保存した本文を覚え、上書きの前は保存後に加えた直しだけを抜き出す。D12 の選択肢は、A) 外した状態で追加、B) 有効で追加(現状)、C) 調べてから、D) 保留。

### R10: 句読点の直しが、別の箇所の文も変える
Finding: 10, CRITICAL, 9/10, Sources/STTCore/PostProcess/Proofreader.swift:128-143(wrong は一致する全箇所に適用)と計画 Task 5 の規則5。「秘訣→秘訣。」は全ての秘訣に句点を足す。「3、4回→34回」は句読点だけの直しとして通り、R4 の数字の守りより先に受け付ける。reviewer: Claude subagent
Plan baseline: 承認済み設計書「句読点だけの直しは受け付ける。末尾の追加も通す(私の判断)」
Runtime evidence: コード(静的)
Comparison grid: | 行 | 現状 | A | B | C | D |
| 句読点の直しの適用 | 一致する全箇所。末尾の追加も通す | 句読点を除いた違いの前後に変わらない文字が必要(本文の末尾への追加は除く)。wrong が本文に1回だけのときに反映し、2回以上は「未反映(複数か所)」。数字の間の句読点の追加・削除は「未反映(数字の区切り)」 | 現状 | 調べる | 保留 |
| 句読点以外の直しの適用 | 全箇所 | 同じ(変えない) | 同じ | 同じ | 同じ |
Question D14:
D14 — 句読点の直しは、どの範囲で受け付けますか？ <gstack-qid:plan-eng-review-r10-punct-scope>
Project/branch/task: STT-GUI(main)の計画レビュー、別視点の指摘(重大)。
ELI10: 今の仕組みは、直しの対象の言葉を本文の全部の場所で置き換えます。「秘訣」の後に「。」を入れる直しは、本文のすべての「秘訣」の後に「。」を入れ、文章構成の文の切れ目まで変わります。また「3、4回」の「、」を消すと「34回」になり、数が変わります。これは数字の守りより先に通ります。
Stakes if we pick wrong: 直していない文が途中で切れ、数が変わった完成品ができます。
Recommendation: A。前後の文字と1か所だけという条件で、今回の例(「は。有酸素」)は直せたまま、巻き込みを防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 条件をつける (recommended)
  ✅ 別の場所の文を切ったり、数の区切りを消したりする直しを止めます。今回の例は直せます。
  ✅ 反映しない理由が対応表に残ります。(CC: 約20分)
  ❌ 同じ誤りが本文に複数あると、反映されず対応表に残ります。
B) 現状のまま
  ✅ 追加の条件がなく、同じ誤りは全部まとめて直ります。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 無関係な箇所の文が切れ、数の区切りが消えることがあります。
C) 調べてから決める
  ✅ 実際の文字起こしで、どれだけ巻き込みが起きるか確かめられます。
  ✅ コードは変えません。
  ❌ 実装の開始が遅れます。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は未解決のまま残ります。
Net: 直し漏れが少し増える代わりに、無関係な箇所を壊さないかどうかです。
Header: 句読点の範囲
Options:
A) 条件をつける (recommended)
✅ 無関係な箇所や数の区切りを壊さず、今回の例は直せます。
✅ 反映しない理由が対応表に残ります(CC: 約20分)。
❌ 同じ誤りが複数あると反映されません。
B) 現状のまま
✅ 同じ誤りがまとめて直ります。
✅ 作りが単純です。
❌ 無関係な文が切れ、数の区切りが消えることがあります。
C) 調べてから
✅ 実例で巻き込みの多さを確かめられます。
✅ コードは変えません。
❌ 実装の開始が遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は残ります。
History: D14 の回答は「C) 調べてから」。調査(手元の文字起こし260ファイル・約54万文字を読み取り、外部送信なし。AI の実際の直しではなく同じ形を組み立てて集計): 助詞の直後の「。」は562か所で、前後2文字を付けた wrong が本文に2回以上出たのは0件。漢字カナ2〜4字の語の57%は同じ本文に2回以上出る。数字の間の「、」は45か所。選択肢と表は D14 と同じ。
Question D15:
D15 — 調査の結果を踏まえ、句読点の直しは A の条件をつけて受け付けますか？ <gstack-qid:plan-eng-review-r10-punct-scope>
Project/branch/task: STT-GUI(main)の計画レビュー、指摘10(重大)の選び直し。
ELI10: 手元の文字起こしで調べると、今回の型の直しは前後の文字を付ければ本文に1回しか出ず、「1か所だけ反映」の条件で失われるものは見つかりませんでした。一方、短い言葉の多くは同じ本文に何度も出て、数字の間の「、」も45か所あり、巻き込みや数の変化は実際に起こりえます。
Stakes if we pick wrong: 直していない文が途中で切れ、数が変わった完成品ができます。
Recommendation: A。今回の型で失うものがほぼなく、巻き込みと数の変化を防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 条件をつける (recommended)
  ✅ 今回の型の直しを保ったまま、別の箇所の文の切断と数の変化を防げます。(CC: 約20分)
  ✅ 反映しない理由が対応表に残ります。
  ❌ 同じ形が本文に複数あると、反映されず対応表に残ります。
B) 現状のまま
  ✅ 追加の条件がなく、同じ誤りは全部まとめて直ります。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 無関係な箇所の文が切れ、数の区切りが消えることがあります。
C) さらに調べる
  ✅ 実際の AI の直しで確かめてから決められます。
  ✅ コードは変えません。
  ❌ 外部の AI を呼ぶ必要があり、実装の開始も遅れます。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は未解決のまま残ります。
Net: わずかな直し漏れと引き換えに、無関係な箇所と数を壊さないかどうかです。
Header: 句読点の範囲
Options:
A) 条件をつける (recommended)
✅ 今回の型は保ったまま、巻き込みと数の変化を防げます。
✅ 反映しない理由が対応表に残ります(CC: 約20分)。
❌ 同じ形が複数あると反映されません。
B) 現状のまま
✅ 同じ誤りがまとめて直ります。
✅ 作りが単純です。
❌ 無関係な文が切れ、数の区切りが消えることがあります。
C) さらに調べる
✅ 実際の AI の直しで確かめてから決められます。
✅ コードは変えません。
❌ 外部の AI を呼び、開始も遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は残ります。
History: D15 の回答は「C) さらに調べる」。実測(作った文章を Claude sonnet, effort low に1回。実データは送らない。1回の結果): 直し9件。句読点だけの直し3件の wrong はすべて前後の文字を含み本文に1回。「3、4回」は変えなかった。「あの効果はないと→効果はないと」はつなぎの言葉だけを削除。別の問題(つなぎの言葉の削除と句点の追加を1件にまとめる直しが2件)は R12 として別に扱う。
Question D16:
D16 — 実際の Claude の結果を踏まえ、句読点の直しは A の条件をつけて受け付けますか？ <gstack-qid:plan-eng-review-r10-punct-scope>
Project/branch/task: STT-GUI(main)の計画レビュー、指摘10(重大)の選び直し。
ELI10: 作った文章を Claude に送ると、句読点の直しはすべて前後の文字を付けて返り、本文に1回しか出ませんでした。「1か所だけ反映」の条件で失われる直しはなく、手元の調査でも、短い言葉の多くは何度も出ます。守りは安く付けられます。
Stakes if we pick wrong: 直していない文が途中で切れ、数が変わった完成品ができます。
Recommendation: A。実際の AI でも失うものがなく、巻き込みと数の変化を防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 条件をつける (recommended)
  ✅ 実際の AI の直し3件はすべて条件を満たし、別の箇所の切断と数の変化は防げます。(CC: 約20分)
  ✅ 反映しない理由が対応表に残ります。
  ❌ 同じ形が本文に複数あると、反映されず対応表に残ります。
B) 現状のまま
  ✅ 追加の条件がなく、同じ誤りは全部まとめて直ります。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 無関係な箇所の文が切れ、数の区切りが消えることがあります。
C) さらに調べる
  ✅ 回数を増やして確かめられます。
  ✅ コードは変えません。
  ❌ Claude の利用量がさらにかかり、開始も遅れます。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は未解決のまま残ります。
Net: 失うものが見つからない守りを付けるかどうかです。
Header: 句読点の範囲
Options:
A) 条件をつける (recommended)
✅ 実際の AI の直しは満たし、巻き込みと数の変化を防げます。
✅ 反映しない理由が対応表に残ります(CC: 約20分)。
❌ 同じ形が複数あると反映されません。
B) 現状のまま
✅ 同じ誤りがまとめて直ります。
✅ 作りが単純です。
❌ 無関係な文が切れ、数の区切りが消えることがあります。
C) さらに調べる
✅ 回数を増やして確かめられます。
✅ コードは変えません。
❌ 利用量がかかり、開始も遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は残ります。
History: D16 の回答は「C) さらに調べる」。実測2(くり返しのある作った文章3つを Claude sonnet, effort low に各1回): 直し15件のうち4件の wrong が本文に2〜4回出て、AI は全箇所に当てる前提で返した(`のは。睡眠` 3回、`点は。→点は、` 4回、`散歩は。` 2回、`ビタミンDは。` 2回。計11か所)。したがって D14〜D16 の A(1か所だけ・前後に文字が必要)は正しい直しを失わせる。D16 の「失うものはない」は誤り(くり返しを試していなかった)。
Comparison grid(D17): | 行 | 現状 | A2 | B | C(元の案) | D |
| 句読点だけの直し | 全箇所に当てる | 数字の間の句読点の追加・削除・置換は「未反映(数字の区切り)」。句読点を足すだけで、足す位置の後ろに変わらない文字がない直しは、wrong が本文に1回のときだけ反映し、2回以上は「未反映(目印がない)」。ほかは全箇所に当てる | 全箇所に当てる | 前後に文字が必要で1か所だけ | 保留 |
| 句読点以外の直し | 全箇所 | 同じ | 同じ | 同じ | 同じ |
Question D17:
D17 — 調査で元の A が正しい直しを失うと分かりました。句読点の直しはどの条件にしますか？ <gstack-qid:plan-eng-review-r10-punct-scope>
Project/branch/task: STT-GUI(main)の計画レビュー、指摘10(重大)の選び直し。
ELI10: くり返しのある文章では、AI は同じ誤りを1件にまとめて返し、全部の箇所に当てる必要がありました。元の A はこれを捨てます。危険なのは「秘訣→秘訣。」のように後ろに目印のない句読点の追加と、数字の間の区切りの変更だけです。この2つだけを止める新しい案です。
Stakes if we pick wrong: 正しい直しが大量に失われるか、直していない文が切れて数が変わります。
Recommendation: A2。今回の実測の句読点だけの直し18件はすべて通り、危険な2種類は止められます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A2) 危ない2種類だけ止める (recommended)
  ✅ くり返しの直しは全部に当たり、目印のない追加と数字の区切りの変更だけを止められます。(CC: 約20分)
  ✅ 反映しない理由が対応表に残ります。
  ❌ 末尾の追加で同じ言葉が複数あると、反映されません。
B) 現状のまま
  ✅ 追加の条件がなく、同じ誤りは全部まとめて直ります。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 「秘訣→秘訣。」で無関係な文が切れ、数の区切りが消えます。
C) 元の A
  ✅ 巻き込みを最も強く防げます。(CC: 約20分)
  ✅ 条件が単純です。
  ❌ くり返しの正しい直しが失われると実測で分かりました。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は残ります。
Net: 正しい直しを保ちながら、危ない2種類だけを止めるかどうかです。
Header: 句読点の条件
Options:
A2) 危ない2種だけ止める (recommended)
✅ くり返しは全部直り、目印のない追加と数字の区切りだけを止めます。
✅ 理由が対応表に残ります(CC: 約20分)。
❌ 末尾の追加で同じ言葉が複数あると反映されません。
B) 現状のまま
✅ 同じ誤りがまとめて直ります。
✅ 作りが単純です。
❌ 無関係な文が切れ、数の区切りが消えます。
C) 元のA(1か所だけ)
✅ 巻き込みを最も強く防げます。
✅ 条件が単純です。
❌ くり返しの正しい直しが失われます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みの内容は変わりません。
❌ 問題は残ります。
State: approved
Actual answer: A2) 危ない2種だけ止める(D17)
Accepted scope: 句読点だけの直しは全箇所に当てる(現行どおり)。ただし (1) 数字(半角・全角・一二三四五六七八九十百千万)にはさまれた句読点を足す・消す・替える直しは「未反映(数字の区切り)」。(2) 句読点を足すだけで、消す・替える句読点がなく、足した位置より後ろに変わらない文字がない直しは、wrong が本文に1回のときだけ反映し、2回以上は「未反映(目印がない)」。Task 5 に反映し、`秘訣`→`秘訣。` のテストは、本文に1回なら反映、2回なら未反映に変える。数字の区切りとくり返し(`点は。`→`点は、`)のテストを足す。

### R11: 否定の言葉の守りが足りない
Finding: 11, INFORMATIONAL, 8/10, 計画 Task 5 規則8(R4)。「効果はなく、→効果は、」「不可能→可能」「なし」「ず」「ぬ」「非」「未」「無」が通る。reviewer: Claude subagent
Plan baseline: D6 承認「ない・ませ・なかっ・数字」
Runtime evidence: 条件(静的)
Comparison grid: | 行 | 現状 | A | B | C | D |
| 否定を含む削除の守り | ない・ませ・なかっ・数字(D6) | 加えて「なく」「なし」「ず」「ぬ」「非」「未」「無」「不」も捨てる | D6 のまま | 調べる | 保留 |
| つなぎの言葉の削除(6文字以内) | 通す | 同じ(ここに含む言葉があれば捨てる) | 同じ | 同じ | 同じ |
Question D18:
D18 — 否定の守りに、残りの形も加えますか？ <gstack-qid:plan-eng-review-r11-negation-more>
Project/branch/task: STT-GUI(main)の計画レビュー、別視点の指摘(注意)。
ELI10: 先に決めた守り(D6)は「ない」「ませ」「なかっ」と数字だけです。「効果はなく」の「なく」を消す直しや、「不可能」の「不」を消して「可能」にする直しは通ります。意味が反対になる直しは、同じ守りで止めるべきです。
Stakes if we pick wrong: 意味が反対になった完成品が、読むだけでは気づけない形でできます。
Recommendation: A。足す言葉は少なく、まれな正しい削除が反映されないだけで、反転を広く防げます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 残りも加える (recommended)
  ✅ 「なく」「なし」「ず」「ぬ」「不」「非」「未」「無」を消す直しも止まり、意味の反転を広く防げます。
  ✅ 消してよい言葉の一覧は作りません。(CC: 約10分)
  ❌ 「まず」のような、これらの字を含む正しい削除は反映されません。
B) D6 のまま
  ✅ 例外が増えず、正しい削除が捨てられることが少ないままです。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 「不可能」→「可能」のような反転が通ります。
C) 調べてから
  ✅ 実際の文字起こしで、どれだけ正しい削除が捨てられるか確かめられます。
  ✅ コードは変えません。
  ❌ 実装の開始が遅れます。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は残ります。
Net: まれな直し漏れと引き換えに、意味の反転を広く防ぐかどうかです。
Header: 否定の守り
Options:
A) 残りも加える (recommended)
✅ 反転につながる削除を広く止めます。
✅ 言葉の一覧は作りません(CC: 約10分)。
❌ 「まず」などの正しい削除も反映されません。
B) D6 のまま
✅ 正しい削除が捨てられにくいままです。
✅ 作りが単純です。
❌ 「不可能→可能」のような反転が通ります。
C) 調べてから
✅ 実例で捨てられる量を確かめられます。
✅ コードは変えません。
❌ 開始が遅れます。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みは変わりません。
❌ 問題は残ります。
History: D18 の回答は「C) 調べてから」。調査(手元の文字起こし260ファイル・約54万文字を読み取り、外部送信なし): 「えー」「あの」などのつなぎの言葉は0件で、実際に捨てられる正しい削除の量はこのデータでは測れない。代表的なつなぎの言葉(えー、あー、えっと、あの、うーん、まあ、なんか)は守りの字を含まない。守りの字を含む語は「ではなく」「不可欠」「無理」「非常に」「まず」(301回)などで意味のある語。
Question D19:
D19 — 調査を踏まえ、否定の守りに残りの形も加えますか？ <gstack-qid:plan-eng-review-r11-negation-more>
Project/branch/task: STT-GUI(main)の計画レビュー、指摘11の選び直し。
ELI10: 手元の文字起こしにはつなぎの言葉がなく、実際に捨てられる量は測れませんでした。ただ、代表的なつなぎの言葉は守る字を含まないので、今までどおり消せます。守る字を含むのは「ではなく」「不可欠」など意味のある言葉です。
Stakes if we pick wrong: 意味が反対になった完成品が、読むだけでは気づけない形でできます。
Recommendation: A。代表的なつなぎの言葉は消せるままで、意味のある言葉の削除を広く止められます。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 残りも加える (recommended)
  ✅ 代表的なつなぎの言葉は消せるまま、「ではなく」「不可欠」などの削除を止められます。
  ✅ 消してよい言葉の一覧は作りません。(CC: 約10分)
  ❌ 会議の言葉で、守る字を含むつなぎ言葉があれば反映されません。
B) D6 のまま
  ✅ 例外が増えず、正しい削除が捨てられにくいままです。(CC: 0分)
  ✅ 作りが単純です。
  ❌ 「不可能」→「可能」のような反転が通ります。
C) 会議のデータで調べる
  ✅ 実際の会議の文字起こしで量を確かめてから決められます。
  ✅ コードは変えません。
  ❌ 会議のデータがなく、用意するまで実装が止まります。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は残ります。
Net: つなぎの言葉は消せるまま、意味のある言葉の削除を広く止めるかどうかです。
Header: 否定の守り
Options:
A) 残りも加える (recommended)
✅ 代表的なつなぎは消せるまま、意味のある削除を止めます。
✅ 言葉の一覧は作りません(CC: 約10分)。
❌ 守る字を含む会議の言葉は反映されません。
B) D6 のまま
✅ 正しい削除が捨てられにくいままです。
✅ 作りが単純です。
❌ 「不可能→可能」のような反転が通ります。
C) 会議データで調べる
✅ 実際の会議の量を確かめて決められます。
✅ コードは変えません。
❌ データがなく実装が止まります。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みは変わりません。
❌ 問題は残ります。
State: approved
Actual answer: A) 残りも加える(D19)
Accepted scope: `DeletionGuard.isRisky` に「なく」「なし」「ず」「ぬ」「不」「非」「未」「無」を加える(D6 の「ない」「ませ」「なかっ」と数字はそのまま)。同じ守りは学習側の分類にも当たる(R4 の整合)。Task 2/5 に反映し、テスト(`効果はなく、→効果は、`、`不可能→可能`)を足す。

### R12: つなぎの言葉の削除と句読点の変更を1件にまとめた直しが捨てられる
Finding: 12, CRITICAL, 9/10, 実測(作った文章を Claude sonnet に1回): `紹介しますえっと一つ目`→`紹介します。一つ目`、`食事ですうーん、タンパク質`→`食事です。タンパク質` の2件が返った。計画 Task 5 の規則6「どちらかが「。？！?!」を含む → 文の区切りを含む」で捨てられる。reviewer: plan-eng-review(Claude)
Plan baseline: 承認済み: 句読点だけの直しと短い削除は受け付ける。まとめた形は指定なし
Runtime evidence: 上の実測(2/9件)
Comparison grid: | 行 | 現状 | A | B | C | D |
| 削除と句読点をまとめた直し | 捨てる | 句読点を除くと「1か所の6文字以内の削除」になる直しは受け付ける。消す部分には R4/R11 の守り、句読点の変更には R10 の守りを同じく当てる | 捨てる(指示で分けさせる) | 捨てる | 保留 |
| 言葉の書き換え | 捨てる | 同じ | 同じ | 同じ | 同じ |
Question D20:
D20 — つなぎの言葉の削除と句読点の変更をまとめた直しは、受け付けますか？ <gstack-qid:plan-eng-review-r12-combined>
Project/branch/task: STT-GUI(main)の計画レビュー、指摘12(重大)。
ELI10: Claude は「えっと」を消すことと句点を足すことを、1件の直しにまとめて返すことがあります(試した9件中2件)。今の計画では、句点を含む直しは捨てるので、つなぎの言葉も句点も直りません。句読点を除いて比べれば「短い言葉を1か所消しただけ」なので、今の守りのまま受け付けられます。
Stakes if we pick wrong: 会議の「えー」や「うーん」が、直らずに完成品に残ります。
Recommendation: A。今の守り(否定・数字・長さ・数字の区切り)を同じく当てるだけで、意図した直しが通ります。
Note: options differ in kind, not coverage — no completeness score.
Pros / cons:
A) 守り付きで受け付ける (recommended)
  ✅ 実測の2件のような直しが通り、つなぎの言葉と句点が直ります。
  ✅ 削除の守りと句読点の守りは、そのまま当たります。(CC: 約15分)
  ❌ 検査の条件が1つ増え、テストも増えます。
B) 指示で分けて返させる
  ✅ 検査の条件が増えず、今の規則のままで済みます。(CC: 約5分)
  ✅ 変更は指示の1行だけです。
  ❌ 分けた2件は同じ場所で重なり、片方が「該当なし」になります。AI が従わないこともあります。
C) 今のまま捨てる
  ✅ 追加の作業がありません。
  ✅ 検査は最も厳しいままです。
  ❌ 実測の形の直しは、つなぎの言葉も句点も直りません。
D) 保留
  ✅ ほかの作業を先に進められます。
  ✅ 承認済みの内容は変わりません。
  ❌ 問題は残ります。
Net: 条件を1つ増やす手間で、AI が実際に返す形の直しを通すかどうかです。
Header: まとめた直し
Options:
A) 守り付きで受ける (recommended)
✅ 実測の形が通り、つなぎの言葉と句点が直ります。
✅ 削除と句読点の守りは同じく当たります(CC: 約15分)。
❌ 検査の条件とテストが増えます。
B) 指示で分けさせる
✅ 検査は今のままです。
✅ 変更は指示の1行です。
❌ 2件が重なり片方が該当なしになります。
C) 今のまま捨てる
✅ 追加の作業がありません。
✅ 検査は最も厳しいままです。
❌ 実測の形は直りません。
D) 保留
✅ ほかの作業を先に進められます。
✅ 承認済みは変わりません。
❌ 問題は残ります。
State: approved
Actual answer: A) 守り付きで受ける(D20)
Accepted scope: 句読点を除いて比べると `correct` が `wrong` から1か所の連続した部分を消したものになり、消した部分が6文字以内で `DeletionGuard.isRisky` でなく、句読点の変更が R10 の守り(数字の区切り、目印のない追加)を満たす直しは受け付ける。Task 5 の検査に規則6の前として足し、テスト(`紹介しますえっと一つ目`→`紹介します。一つ目`、`食事ですうーん、タンパク質`→`食事です。タンパク質`、否定や数字を消すまとめた直しは捨てる)を足す。

### Section ごとの結果
- Scope Challenge: No issues found(scope accepted as-is)
- Section 1 Architecture: 指摘2件(R1, R2)。Dispositions: R1 承認(D3)、R2 承認(D4)。新しい公開の境界は結果の窓(`ResultRef`)と学習材料の保存(`LearningStore`)。別の形(学習を `OutputStore` に持たせる)は出力先ごとの分割になり、「アプリ全体で1つ」の設計と合わないので採らない。赤旗(浅いモジュール、情報の漏れ、二重管理)で追加の指摘はなし
- Section 2 Code Quality: 指摘2件(R3, R4)。Dispositions: R3 承認(D5)、R4 承認(D6)。共通化の機会: `DeletionGuard` を校正の検査と学習の分類で共有(R4/R11 に含む)
- Section 3 Test: 指摘1件(R5)。Dispositions: R5 承認(D7)
- Section 4 Performance: 指摘1件(R6)。Dispositions: R6 承認(D8)
- Outside Voice: Claude の別エージェント(Codex は使わない。D9)。指摘6件: 事実の訂正1件(反映済み)、R7 承認(D10)、R8 承認(D11)、R9 承認(D13)、R10 承認(D17)、R11 承認(D19)。R12 は R10 の調査中に実測で見つけた(承認 D20)
- Cross-model: 外部のモデルは使っていないので、突き合わせはなし

## NOT in scope
- 言い回しの書き直しを学ぶこと(設計書の選択 B は採らない)
- 文字起こし、校正、文章構成を画面で直すこと(読むだけ)
- 用語を AI なしで機械的に置き換えること(「短時間→断食」の例で危険)
- Codex(外部)による計画レビュー(ユーザーの選択で実行しない)

## What already exists(再利用する)
- `AIClient`/`AIAsking`(AI 呼び出し)、`OutputStore.publish` と `published.json`(完成品の写し)、`CorrectionTable`(対応表。結果の窓で表示に使う)、`Structurer.verify`(構成の本文の一致確認。変えない)、`OutputStore.writeAtomically`(学習材料の保存)

## Diagrams
```
後処理(PostProcessJob.process)
  captureBaseline(写した版を確定。信用できなければ作らない)   R7
   └─ 何も作らない ─→ publish(force:false) ── 人の直しなら書かない   R1
   └─ 校正/構成を作る ─→ publish(force:true)
         ├─ 信用できる写しがあり、人の直し → 抜き出し(保存版にある直しは除く) R9 → 学習
         └─ 人の直し(または写し不明) → 写しを残す → 完成品を上書き
結果の窓(ResultRef: outputRoot, inputRoot, title)   R2
  編集 → 差分(画面の外)R6 → 分類(R8 近い直しはまとめる, R4/R11 守り)
       → 保存: 完成品 + 保存した版 + チェックした例を merge
  閉じる/⌘Q/実行開始 → 未保存を確認   R3
```
実装時は `PostProcessJob.swift` の `process` の近くに、この流れの短い図をコメントで置く。

## Failure modes
| 経路 | 起こりうる失敗 | テスト | 扱い | 利用者に見えるか |
|---|---|---|---|---|
| publish | 完成品を書いた後に写した版の書き込みが失敗 | なし(追加しない: 起きるのはディスク異常のみ) | 次の実行で差分が出て「直しあり」と表示される | 見える |
| 学習材料.json | 壊れる | あり(Task 3) | 名前を変えて残し、空で開始 | メッセージで知らせる(Task 9) |
| 学習の保存 | 書き込み失敗 | なし | `message` に出す(Task 9) | 見える |
| 結果の窓の読み込み | 出力ファイルがない | あり(Task 8) | 「まだありません」と理由 | 見える |
| 差分の計算中に窓を閉じる | 結果が捨てられる | なし(手動) | 計算を取り消す(R6) | 影響なし |
重大な抜け(テストも扱いもなく黙って失敗する経路): 0件

## Test review: コードの図とカバレッジ(新規コード。テストは計画のもの)
```
CODE PATHS
[+] TextDiff            [★★ 計画] hunks / pieces / 同一
[+] LearningExtractor   [★★★ 計画] 5分類, まとめ(R8), 守り(R4/R11), 大きな差分
[+] LearningStore       [★★★ 計画] merge, 上限, 壊れたファイル
[+] OutputStore         [★★★ 計画] 写し, 人の直し, 戻す, 何も作らない(R1), 古い項目(R7), 保存版(R9)
[+] Proofreader         [★★★ 計画] 句読点(R10), 削除(R4/R11), まとめ(R12), 指示
[+] Structurer          [★★ 計画] 指示に段落の例
[+] PostProcessJob      [★★★ 計画] 例の指示, 例の数は完了判定に使わない, 直しの写しと学習, 古い項目(R7), 保存版(R9)
[+] PostProcessNotice   [★★ 計画] 件数と名前
[+] ResultFiles         [★★ 計画] 4場合
USER FLOWS(手動, Task 12) [GAP→手動] 一覧の選択, 4つのタブ, 編集と保存, ⌘Q(R3), 学習材料の窓
LLM: [→EVAL] 新しい校正の指示を作った文章で確認(R5)
GAPS: 画面の自動テストはなし(手動で確認)
```

## Worktree parallelization strategy
順次実装。ほぼすべての作業が `STTCore/Learning` と `STTGUI` の型に依存するため、並行して作業できる独立した流れはありません。

## Implementation Tasks
計画の Task 1〜12 がそのまま作業の一覧です。以下はレビューで加わった修正で、各 Task の中で実装します。
- [ ] **T1 (P1, human: ~1h / CC: ~5min)** — OutputStore — 何も作らない公開は人の直しを残す(R1。Task 4)
- [ ] **T2 (P1, human: ~2h / CC: ~10min)** — ResultWindow — 窓が対象(ResultRef)を覚える(R2。Task 9/10)
- [ ] **T3 (P2, human: ~3h / CC: ~15min)** — STTGUI — 未保存の編集を3経路で守る(R3。Task 9/10)
- [ ] **T4 (P1, human: ~1h / CC: ~10min)** — Proofreader/LearningExtractor — DeletionGuard(R4, R11。Task 2/5)
- [ ] **T5 (P2, human: ~1h / CC: ~10min)** — 指示の確認を作った文章で実行(R5。Task 12)
- [ ] **T6 (P3, human: ~1h / CC: ~10min)** — ResultWindow — 差分を画面の外で計算(R6。Task 10)
- [ ] **T7 (P1, human: ~2h / CC: ~15min)** — OutputStore/Job — 書き換え前に写した版を確定(R7。Task 4/6)
- [ ] **T8 (P1, human: ~1h / CC: ~20min)** — LearningExtractor — 近い直しをまとめる(R8。Task 2)
- [ ] **T9 (P2, human: ~2h / CC: ~25min)** — 確認済みの直しを抜き出さない(R9。Task 4/6)
- [ ] **T10 (P1, human: ~1h / CC: ~20min)** — Proofreader — 句読点の守り2種(R10。Task 5)
- [ ] **T11 (P1, human: ~1h / CC: ~15min)** — Proofreader — まとめた直しを受ける(R12。Task 5)

## Reality rows
REALITY: premise-table pass 余分な「。」は文字起こし時点(実データで確認)、校正は「。」を含む直しを捨てる(Sources/STTCore/PostProcess/Proofreader.swift:164)、完成品の上書きは publish(Sources/STTCore/Jobs/PostProcessJob.swift:140)。unverified=0 Sources/STTCore/PostProcess/Proofreader.swift:164
REALITY: already-done pass 対象ファイルの履歴は HEAD(ec9ee6c/db5f296)までで同じ機能の実装はない。リモートなし Sources/STTCore/OutputStore.swift:183
REALITY: surface-check pass swift build / swift test / scripts/bundle.sh は存在する scripts/bundle.sh:1
REALITY: binding-decisions pass 有効な決定(CLIの隔離、3連続失敗で停止、汎用アプリ)を変えない docs/superpowers/specs/2026-12-01-review-and-learning-design.md:1
REALITY: numbers pass 上限30件・文脈15文字・削除6文字は設計の選択[estimated]、30文字は[measured: Proofreader.swift]、差分の時間は[measured: 手元の試験] Sources/STTCore/PostProcess/Proofreader.swift:50
REALITY: deferred-asks pass 紐づくissueはない docs/superpowers/specs/2026-12-01-review-and-learning-design.md:1
REALITY: pr-count pass リモートなし。ブランチ1本をローカルでマージする docs/superpowers/plans/2026-12-01-review-and-learning.md:1

## Completion summary
- Step 0: Scope Challenge — scope accepted as-is
- Reality rows: 7/7 applicable rows emitted, 0 unverified premises
- Architecture Review: 2 issues found
- Code Quality Review: 2 issues found
- Test Review: diagram produced, 1 gaps identified
- Performance Review: 1 issues found
- NOT in scope: written
- What already exists: written
- TODOS.md updates: 0 items proposed to user
- Failure modes: 0 critical gaps flagged
- Unresolved decisions: 0 in this review
- Outside voice: Claude subagent(native), completed; external provider skipped(user choice)
- Parallelization: 1 lanes, 0 parallel / 12 sequential
- Lake Score: 3/3 = answers picking a 10/10 option / answers scored for Completeness(D5, D7, D8)

## Approval readiness
Approval readiness: PASS — R1(D3), R2(D4), R3(D5), R4(D6), R5(D7), R6(D8), R7(D10), R8(D11), R9(D13), R10(D17), R11(D19), R12(D20)。D2 は構成の確認、D9 は外部レビューの方法、D1 は事前整理の省略。

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|--------|---------|-----|------|--------|----------|
| CEO Review | `/plan-ceo-review` | Scope & strategy | 0 | — | — |
| Outside Review | Claude subagent(native、Codex は使わない) | Independent 2nd opinion | 1 | skipped(external) | native の指摘6件(事実の訂正1、R7〜R11) |
| Eng Review | `/plan-eng-review` | Architecture & tests (required) | 1 | ISSUES OPEN(指摘はすべて対応済み) | 6 issues, 0 critical gaps |
| Design Review | `/plan-design-review` | UI/UX gaps | 0 | — | — |
| DX Review | `/plan-devex-review` | Developer experience gaps | 0 | — | — |

- **OUTSIDE COVERAGE:** plan-review の外部モデルはユーザーの選択で実行していない(skipped)。Claude の別エージェント(native)は完了し、指摘6件。
- **VERDICT:** Eng Review の指摘はすべて承認・反映済み(R1〜R12)。「issues_open」は指摘の件数を記録するためで、未解決の判断はありません。実装に進めます。

NO UNRESOLVED DECISIONS
