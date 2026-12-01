"""README の画像の元になる HTML を作る。

画面の文言と配置は Sources/STTGUI の SwiftUI に合わせている。データは架空のもの。
使い方: python3 docs/mock/build.py の後に docs/mock/render.sh で画像にする。
"""
from pathlib import Path

HERE = Path(__file__).parent

FOLDER = ('<svg width="20" height="16" viewBox="0 0 20 16" fill="none" stroke="#0a6cff" stroke-width="1.5" '
          'stroke-linejoin="round"><path d="M1.5 3.2c0-.9.7-1.6 1.6-1.6h4.2l1.8 2h7.8c.9 0 1.6.7 1.6 1.6v8.2c0 '
          '.9-.7 1.6-1.6 1.6H3.1c-.9 0-1.6-.7-1.6-1.6z"/><path d="M1.5 6h17"/></svg>')
BIG_FOLDER = FOLDER.replace('width="20" height="16"', 'width="48" height="40"').replace('1.5"', '1.2"', 1)
TRAY = ('<svg width="20" height="18" viewBox="0 0 20 18" fill="none" stroke="#0a6cff" stroke-width="1.5" '
        'stroke-linecap="round" stroke-linejoin="round"><path d="M10 1.5v8M6.8 6.5 10 9.7l3.2-3.2"/><path d="M5 '
        '5.5H3.6c-.9 0-1.6.7-1.6 1.6v7.3c0 .9.7 1.6 1.6 1.6h12.8c.9 0 1.6-.7 1.6-1.6V7.1c0-.9-.7-1.6-1.6-1.6H15"/></svg>')

MAIN_STYLE = """
  .window { width: 1120px; height: 840px; display: flex; flex-direction: column; }
  .header { padding: 10px 16px; gap: 8px; }
  .well { display: flex; align-items: center; gap: 8px; padding: 5px 12px; border: 1px dashed rgba(134,134,139,.6); border-radius: 6px; }
  .list-row { display: flex; align-items: center; gap: 8px; padding: 5px 16px; height: 30px; }
  .list-row.selected { background: #dce9ff; }
  .stage { width: 108px; font-size: 12px; flex: none; }
  .inspector { width: 316px; padding: 16px; display: flex; flex-direction: column; gap: 8px; overflow: hidden; }
  .box { padding: 8px; border-radius: 6px; font-size: 12px; }
  .empty { margin: 24px; border: 2px dashed #86868b; border-radius: 12px; display: flex; flex-direction: column;
           align-items: center; justify-content: center; gap: 12px; flex: 1; }
  .progress { height: 6px; border-radius: 3px; background: #e4e4e6; overflow: hidden; }
  .progress i { display: block; height: 100%; background: #0a6cff; }
  .alert { position: absolute; left: 50%; top: 120px; transform: translateX(-50%); width: 300px; z-index: 5;
           background: #f6f6f6; border-radius: 14px; padding: 18px 16px 14px; text-align: center;
           box-shadow: 0 0 0 .5px rgba(0,0,0,.2), 0 20px 50px rgba(0,0,0,.35); display: flex; flex-direction: column; gap: 10px; }
  .alert .btn { width: 100%; padding: 5px 10px; }
  .dim { position: absolute; inset: 30px 0 0 0; background: rgba(0,0,0,.12); z-index: 4; }
"""

RESULT_STYLE = """
  .window { width: 920px; height: 520px; display: flex; flex-direction: column; }
  .body { padding: 12px; font-size: 14px; line-height: 1.8; }
  .body p + p { margin-top: 1em; }
  del { color: #e8840c; }
  ins { color: #0a6cff; text-decoration: none; }
  .side { width: 280px; padding: 10px; font-size: 12px; display: flex; flex-direction: column; gap: 8px; }
  .item { display: flex; flex-direction: column; gap: 2px; padding-bottom: 8px; border-bottom: 1px solid #e5e5e5; }
  .rejected { opacity: .7; color: #86868b; }
  .editor { margin: 0 6px 6px; padding: 6px; font-size: 14px; line-height: 1.8; border-top: 1px solid #e5e5e5; flex: 1; }
  .caret { display: inline-block; width: 1.5px; height: 1.1em; background: #0a6cff; vertical-align: -2px; }
"""


def tip(num, text, at):
    """at は吹き出しを置く窓の中の位置(例: "60,400")"""
    return f' data-tip="{num}|{text}|{at}"'


GUTTER = "body { padding-right: 330px; }"


def page(title, style, body):
    return f"""<!doctype html>
<html lang="ja"><head><meta charset="utf-8"><title>{title}</title>
<link rel="stylesheet" href="mac.css">
<style>{style}</style>
<script src="tips.js"></script></head>
<body>
{body}
</body></html>
"""


def titlebar(text):
    return f'<div class="titlebar"><div class="lights"><i></i><i></i><i></i></div>{text}</div>'


# ---- メイン画面 -------------------------------------------------------------

def header(folder=True, tips=None):
    tips = tips or {}
    if folder:
        input_label, output_label, count = "講義の録音", "講義の録音/STT-GUI出力", '<span class="secondary">6件</span>'
        output_style, finished = "", '<span class="btn">完成品フォルダを開く</span>'
    else:
        input_label, output_label, count = "未選択", "対象を指定すると決まります", ""
        output_style, finished = "; opacity:.5", '<span class="btn disabled">完成品フォルダを開く</span>'
    return f"""
  <div class="row header"{tips.get('header', '')}>
    <div class="well" style="width:260px"{tips.get('input', '')}>{FOLDER}
      <div class="col"><span class="caption secondary">対象フォルダ(ドロップ可)</span><span>{input_label}</span></div></div>
    <div class="well" style="width:320px{output_style}"{tips.get('output', '')}>{TRAY}
      <div class="col"><span class="caption secondary">出力先(ドロップ可)</span><span>{output_label}</span></div></div>
    {count}
    <div class="grow"></div>
    {finished}
    <span class="btn">詳細設定…</span>
  </div>
  <div class="divider-h"></div>"""


DONE = '<span class="stage green">✓ 完了</span>'
TODO = '<span class="stage secondary">—</span>'
FAILED = '<span class="stage red">× 失敗</span>'
RUNNING = '<span class="stage blue">● 処理中</span>'
EDITED = '<span class="stage green">✓ 完了・直しあり</span>'

# 各項目の (文字起こし, 校正, 構成)
BEFORE = {
    "01_はじめに": (DONE, DONE, DONE),
    "02_ゲスト講演": (DONE, DONE, DONE),
    "03_グラフの読み方": (DONE, TODO, TODO),
    "04_まとめと質疑応答": (DONE, FAILED, TODO),
    "05_補足資料の説明": (DONE, DONE, EDITED),
    "06_データの集め方": (TODO, TODO, TODO),
}
AFTER = dict(BEFORE, **{"06_データの集め方": (DONE, TODO, TODO)})
RUN = dict(BEFORE, **{"06_データの集め方": (RUNNING, TODO, TODO)})
FINAL = dict(AFTER, **{"03_グラフの読み方": (DONE, DONE, DONE), "06_データの集め方": (DONE, DONE, DONE)})


def item_list(states, checked=(), selected=None, running=None, footer="接続テスト(校正 claude sonnet): OK",
              counts=(6, 3, 0, 1), tips=None):
    tips = tips or {}
    rows = []
    for title, cells in states.items():
        mark = "on" if title in checked else ""
        sel = " selected" if title == selected else ""
        button = f'<span class="btn small"{tips.get("open", "")}>結果を開く</span>' if title == selected else ""
        rows.append(f'<div class="list-row{sel}"{tips.get("row:" + title, "")}>'
                    f'<span class="check {mark}"{tips.get("check:" + title, "")}></span>'
                    f'<span class="grow">{title}</span>{"".join(cells)}{button}</div>')
    head = f"{len(checked)}件を選択中" if checked else "タイトル"
    all_, todo, attention, failed = counts
    bar = ""
    if running:
        bar = f"""
      <div class="col" style="padding:10px 16px; gap:6px"{tips.get('running', '')}>
        <div class="row" style="gap:12px"><b>{running[0]}</b>
          <span class="grow secondary" style="white-space:nowrap">{running[1]}</span><span class="btn"{tips.get('stop', '')}>停止</span></div>
        <div class="progress"><i style="width:{running[2]}%"></i></div>
      </div>"""
    return f"""
    <div class="col grow">
      <div class="row" style="padding:8px 16px">
        <div class="seg"><span class="on">すべて {all_}</span><span>未処理 {todo}</span><span>要確認 {attention}</span><span>失敗 {failed}</span></div>
        <div class="grow"></div>
        <div class="search">タイトルを検索</div>
      </div>
      <div class="row callout secondary" style="padding:6px 16px; gap:8px">
        <span class="check"></span>
        <span class="grow">{head}</span>
        <span class="stage">文字起こし</span><span class="stage">校正</span><span class="stage">構成</span>
      </div>
      <div class="divider-h"></div>
      <div class="col grow"{tips.get('list', '')}>{''.join(rows)}</div>{bar}
      <div class="divider-h"></div>
      <div class="row" style="padding:6px 16px; gap:8px">
        <span class="btn">ログを表示</span>
        <span class="grow secondary callout" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">{footer}</span>
        <span class="btn">再読み込み</span>
      </div>
    </div>"""


def inspector(asr=("Qwen3-ASR", "mlx-community/Qwen3-ASR-1.7B-8bit"), transcribe=("1件を文字起こし", None),
              post=("校正・構成を開始", "文字起こしがまだの項目が1件あります。先に文字起こししてください。"),
              tested=True, examples=(3, 1), tips=None):
    tips = tips or {}

    def button(title, blocker, key):
        cls = "btn prominent disabled" if blocker else "btn prominent"
        note = f'<div class="callout secondary">{blocker}</div>' if blocker else ""
        return f'<span class="{cls}"{tips.get(key, "")}>{title}</span>{note}'

    test = '<div class="caption green">接続テスト: OK</div>' if tested else ""
    model_width = ' style="width:220px"' if len(asr[1]) > 20 else ""
    return f"""
    <div class="inspector">
      <div class="col" style="gap:8px"{tips.get('asr-area', '')}>
      <div class="headline">文字起こし</div>
      <div class="field"><span class="label">認識</span><span class="popup"{tips.get('engine', '')}><span>{asr[0]}</span></span></div>
      <div class="field"><span class="label">モデル</span><span class="popup"{model_width}><span>{asr[1]}</span></span></div>
      <div class="row"><span class="green callout grow">✓ 使用可</span><span class="link callout">モデルの管理</span></div>
      <div class="toggle-row"><span class="check"></span>完了済みも作り直す</div>
      {button(transcribe[0], transcribe[1], 'transcribe')}
      </div>
      <div class="divider-h" style="margin:8px -16px"></div>
      <div class="col" style="gap:8px"{tips.get('post-area', '')}>
      <div class="headline">校正と文章構成</div>
      <div class="row"><span class="subhead grow">校正</span><span class="btn small"{tips.get('test', '')}>接続テスト</span></div>
      {test}
      <div class="field"><span class="label">AI</span><span class="popup"{tips.get('ai', '')}><span>Claude Code</span></span></div>
      <div class="field"><span class="label">モデル</span><span class="popup"><span>sonnet(Sonnet 5.5)</span></span></div>
      <div class="field"><span class="label">エフォート</span><span class="popup"><span>medium</span></span></div>
      <div class="row callout"><span class="green grow">● 検出</span><span class="btn small">再確認</span></div>
      <div class="subhead" style="margin-top:4px">文章構成</div>
      <div class="toggle-row"><span class="check on"></span>校正と同じ設定を使う</div>
      <div class="box" style="background:rgba(134,134,139,.12)">文章とスライドの読み取り結果を <b>Anthropic(外部サービス)</b>に送ります。開始前に確認します。</div>
      <div class="box" style="border:1px solid rgba(134,134,139,.3)">人の直しから学んだ例: 校正に {examples[0]}件、文章構成に {examples[1]}件を渡します<br><span class="link">学習材料を管理…</span></div>
      <div class="toggle-row"><span class="check"></span>完了済みも作り直す(校正と構成)</div>
      {button(post[0], post[1], 'post')}
      </div>
    </div>"""


def main_window(left, right, extra="", folder=True, tips=None):
    return f"""<div class="window">
  {titlebar("STT-GUI")}
  {header(folder, tips)}
  <div class="row grow" style="align-items:stretch; min-height:0">
    {left}
    <div class="divider-v"></div>
    {right}
  </div>
  {extra}
</div>"""


def empty_list(tips):
    return f"""
    <div class="col grow">
      <div class="empty"{tips.get('drop', '')}>
        <div>{BIG_FOLDER}</div>
        <div style="font-size:20px; font-weight:700">音声や動画のフォルダを、ここにドロップ</div>
        <div class="secondary">出力先は、そのフォルダの中の「STT-GUI出力」になります。</div>
        <span class="btn"{tips.get('choose', '')}>フォルダを選ぶ…</span>
      </div>
    </div>"""


# ---- 結果の窓 ---------------------------------------------------------------

PROOFREAD_BODY = ('今日はデータの集め方について話します。<del>えー、</del>まず<del>アンケード</del><ins>アンケート</ins>を作るときは、'
                  '質問の数を絞ることが大切です。質問が多いと、答える人が途中で疲れてしまい、最後のほうの回答が雑になります。'
                  '次に<del>ひょうほん</del><ins>標本</ins>調査の考え方です。全員に聞くのではなく、一部の人を選んで聞きます。'
                  '選び方に偏りがあると、結果も偏ります。そこで<del>無作意</del><ins>無作為</ins>に選ぶことが大事になります。')
P1 = '今日はデータの集め方について話します。まずアンケートを作るときは、質問の数を絞ることが大切です。質問が多いと、答える人が途中で疲れてしまい、最後のほうの回答が雑になります。'
P2 = '次に標本調査の考え方です。全員に聞くのではなく、一部の人を選んで聞きます。選び方に偏りがあると、結果も偏ります。そこで無作為に選ぶことが大事になります。'


def result_window(active, content, tips=None):
    tips = tips or {}
    tabs = "".join(f'<span class="{"on" if name == active else ""}"{tips.get("tab:" + name, "")}>{name}</span>'
                   for name in ["文字起こし", "校正", "文章構成", "完成品"])
    return f"""<div class="window">
  {titlebar("06_データの集め方")}
  <div class="row" style="padding:10px">
    <div class="seg">{tabs}</div>
    <div class="grow"></div><span class="btn">Finderで表示</span>
  </div>
  <div class="divider-h"></div>
  <div class="row grow" style="align-items:stretch; min-height:0">{content}</div>
</div>"""


def proofread_content():
    return f"""
    <div class="body grow">{PROOFREAD_BODY}</div>
    <div class="divider-v"></div>
    <div class="side">
      <div class="headline">AIの直し 4件</div>
      <div class="row caption" style="gap:8px"><del>消した文字</del><ins>加えた文字</ins></div>
      <div class="item"><span class="caption secondary">00:00:00</span><span>えー、まず → まず</span><span class="caption secondary">文脈</span></div>
      <div class="item"><span class="caption secondary">00:00:00</span><span>アンケード → アンケート</span><span class="caption secondary">スライド</span></div>
      <div class="item"><span class="caption secondary">00:00:30</span><span>ひょうほん調査 → 標本調査</span><span class="caption secondary">スライド</span></div>
      <div class="item"><span class="caption secondary">00:01:00</span><span>無作意 → 無作為</span><span class="caption secondary">文脈</span></div>
      <div class="headline" style="margin-top:8px">反映しなかった直し 1件</div>
      <div class="caption secondary">AIが挙げましたが、本文には入れていません。</div>
      <div class="item rejected"><span style="text-decoration:line-through">相関関数 → 相関係数</span><span class="caption">理由: 該当なし</span></div>
    </div>"""


def finished_content(tips):
    return f"""
    <div class="col grow">
      <div class="row" style="padding:10px"><span class="headline grow">AIの版を写したもの</span><span class="btn"{tips.get('edit', '')}>直す</span></div>
      <div class="body"><p>{P1}</p><p>{P2}</p></div>
    </div>
    <div class="divider-v"></div>
    <div class="side">
      <div class="headline">AIの版を写したもの</div>
      <div>後処理で作り直すと、新しいAIの版で上書きします。</div>
      <div class="secondary">「直す」で直して保存すると、AIの版との違いから直しを学びます。</div>
    </div>"""


def editing_content(tips):
    edited = P2.replace("標本調査", "サンプリング<span class=\"caret\"></span>調査")
    return f"""
    <div class="col grow">
      <div class="row" style="padding:10px; gap:8px"><span class="headline grow">編集中</span>
        <span class="btn">取り消す</span><span class="btn"{tips.get('save', '')}>保存</span></div>
      <div class="editor"{tips.get('editor', '')}><p>{P1}</p><p style="margin-top:1em">{edited}</p></div>
    </div>
    <div class="divider-v"></div>
    <div class="side">
      <div class="headline">学べる直し 1件</div>
      <div class="item"><span>標本 → サンプリング</span><span class="caption secondary">学べる直し(用語)</span></div>
      <div class="caption secondary">学習に使うかは保存のときに選びます。改行だけの直しや、近くで言葉を2つ以上変えた言い回しの変更は学びません。</div>
    </div>"""


# ---- 画像ごとの組み立て -------------------------------------------------------

def build():
    pages = {}

    pages["overview"] = page("メイン画面", MAIN_STYLE + GUTTER, main_window(
        item_list(BEFORE, checked={"03_グラフの読み方", "06_データの集め方"}, selected="02_ゲスト講演",
                  tips={"list": tip(2, "一覧。進み具合が出ます", "40,370")}),
        inspector(tips={"asr-area": tip(3, "文字起こしの設定", "1140,180"),
                        "post-area": tip(4, "校正と段落分けの設定", "1140,520")}),
        tips={"header": tip(1, "対象フォルダと出力先", "642,46")}))

    pages["step1-folder"] = page("フォルダを選ぶ", MAIN_STYLE, main_window(
        empty_list({"drop": tip(1, "フォルダをここにドラッグ", "70,150"),
                    "choose": tip(2, "または、ここを押して選ぶ", "490,512")}),
        inspector(asr=("Apple Speech", "ja-JP"), transcribe=("文字起こしを開始", "一覧で項目を選んでください。"),
                  post=("校正・構成を開始", "一覧で項目を選んでください。"), tested=False, examples=(0, 0)),
        folder=False))

    pages["step2-transcribe"] = page("文字起こしする", MAIN_STYLE + GUTTER, main_window(
        item_list(BEFORE, checked={"06_データの集め方"},
                  tips={"check:06_データの集め方": tip(1, "文字起こししたい項目にチェック", "40,372")}),
        inspector(tips={"engine": tip(2, "エンジンを選ぶ(そのままでも可)", "1140,134"),
                        "transcribe": tip(3, "押すと始まる", "1140,256")})))

    pages["step3-running"] = page("文字起こし中", MAIN_STYLE, main_window(
        item_list(RUN, checked={"06_データの集め方"}, footer="",
                  running=("文字起こし中 0 / 1件", "処理中: 06_データの集め方 (経過 01:23)", 0),
                  tips={"running": tip(1, "進み具合。ここが消えたら完了", "40,650"),
                        "stop": tip(2, "途中でやめるときに押す", "520,650")}),
        inspector(transcribe=("文字起こしを開始", "実行中は開始できません。"),
                  post=("校正・構成を開始", "実行中は開始できません。"))))

    pages["step4-post"] = page("校正と段落分けをする", MAIN_STYLE + GUTTER, main_window(
        item_list(AFTER, checked={"03_グラフの読み方", "06_データの集め方"}, counts=(6, 3, 0, 1),
                  tips={"check:06_データの集め方": tip(3, "文字起こし済みの項目にチェック", "40,372")}),
        inspector(transcribe=("文字起こしを開始", "選んだ項目は文字起こし済みです。"), post=("2件を校正・構成", None),
                  tips={"ai": tip(1, "使うAIを選ぶ", "1140,420"), "test": tip(2, "押して「OK」と出るか確かめる", "1140,330"),
                        "post": tip(4, "押すと始まる", "1140,742")})))

    confirm = """
  <div class="dim"></div>
  <div class="alert">
    <div style="font-size:34px">⚠️</div>
    <div class="headline">外部サービスへ送信して後処理を始めますか?</div>
    <div class="callout">Claude Code(Anthropic)へ、文字起こしの全文とスライドのOCR結果が送信されます。<br>人が直した例4件も送ります。<br>対象: 2件</div>
    <span class="btn prominent" style="font-size:13px; padding:5px 10px" data-tip="5|内容を読んで、よければ押す|725,318">送信して開始</span>
    <span class="btn">キャンセル</span>
  </div>"""
    pages["step5-confirm"] = page("送信の確認", MAIN_STYLE, main_window(
        item_list(AFTER, checked={"03_グラフの読み方", "06_データの集め方"}),
        inspector(transcribe=("文字起こしを開始", "選んだ項目は文字起こし済みです。"), post=("2件を校正・構成", None)),
        extra=confirm))

    pages["step6-open"] = page("結果を開く", MAIN_STYLE, main_window(
        item_list(FINAL, selected="06_データの集め方", counts=(6, 1, 0, 1),
                  tips={"row:06_データの集め方": tip(1, "見たい項目の行をクリック", "40,372"),
                        "open": tip(2, "押すと結果の窓が開く", "620,372")}),
        inspector(transcribe=("文字起こしを開始", "一覧で項目を選んでください。"),
                  post=("校正・構成を開始", "一覧で項目を選んでください。"))))

    pages["result-proofread"] = page("校正の結果", RESULT_STYLE, result_window(
        "校正", proofread_content(), {"tab:校正": tip(1, "見たい結果を選ぶ", "330,44")}))
    pages["result-finished"] = page("完成品", RESULT_STYLE, result_window(
        "完成品", finished_content({"edit": tip(1, "押すと直せる", "380,44")})))
    pages["result-editing"] = page("完成品を直す", RESULT_STYLE, result_window(
        "完成品", editing_content({"editor": tip(2, "文章を直す", "200,330"), "save": tip(3, "押して保存", "330,44")})))

    for name, html in pages.items():
        (HERE / f"{name}.html").write_text(html, encoding="utf-8")
    return list(pages)


if __name__ == "__main__":
    print("\n".join(build()))
