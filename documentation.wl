(* documentation.wl -- Documentation Authoring Package
   This file is encoded in UTF-8.
   Load via: Block[{$CharacterEncoding = "UTF-8"}, Get["documentation.wl"]]

   アウトラインプロセッサ拡張: アイデア → パラグラフ展開システム。

   規約:
   - セル内容へのアクセスはすべて NBAccess` の公開関数経由で行う。
   - LLM 呼び出しは NBAccess`NBCellTransformWithLLM 経由で行う。
     (プライバシーレベルに応じた LLM 自動選択はNBAccessが担当)
   - パレット UI のためのノートブック/セルインデックス解決のみ内部で行う。

   依存: NBAccess` (セルアクセス・LLM ルーティング), ClaudeCode` (LLM コールバック)

   サブモジュール:
   - documentation_paper2nb.wl -- 論文 PDF → ノートブック逆変換 (DocImportPaper)。
     本ファイル末尾で自動ロード。順変換 (LaTeX/Word/Markdown エクスポート) の逆向き。
*)

BeginPackage["Documentation`"];

(* ---- 依存パッケージ ---- *)
Needs["NBAccess`"];
Needs["ClaudeCode`"];

(* ---- 公開API ---- *)

DocExpandIdea::usage =
  "DocExpandIdea[nb, cellIdx] は指定セルのアイデアテキストを\n" <>
  "LLM を使って文章品質のパラグラフに展開する。\n" <>
  "元のアイデアはセルの TaggingRules に保存される。\n" <>
  "既にパラグラフ表示中の場合は、プロンプト・指示・文脈に従い\n" <>
  "現在のパラグラフ文章を尊重しつつインプレース更新する。\n" <>
  "Options: Fallback -> False\n" <>
  "例: DocExpandIdea[EvaluationNotebook[], 3]";

DocToggleView::usage =
  "DocToggleView[nb, cellIdx] はセルのアイデアとパラグラフの表示を切り替える。\n" <>
  "現在表示中の内容（編集済みでも）を保存してから切り替える。\n" <>
  "例: DocToggleView[EvaluationNotebook[], 5]";


DocInsertNote::usage =
  "DocInsertNote[nb] は現在のカーソル位置に Note スタイルのセルを挿入する。\n" <>
  "既にスタイル \"Note\" が定義されている場合はそれを使い、\n" <>
  "なければカスタム定義のNoteセルを挿入する。";

DocInsertDictionary::usage =
  "DocInsertDictionary[nb] は現在のカーソル位置に Dictionary スタイルのセルを挿入する。\n" <>
  "翻訳時に用語の対応を指定するための辞書セル。\n" <>
  "形式: {{<<Japanese>>, <<English>>, <<Context>>}, {\"用語1\", \"term1\", \"文脈\"}, ...}\n" <>
  "1行目はヘッダー（<<>> で囲む）、2行目以降が Context における用語対応。";

DocInsertDirective::usage =
  "DocInsertDirective[nb] は現在のカーソル位置に Directive スタイルのセルを挿入する。\n" <>
  "展開・翻訳・同期の実行時に LLM が順守すべき指示を記載するセル。\n" <>
  "複数の Directive セルを配置可能。";

DocInsertBibliography::usage =
  "DocInsertBibliography[nb] は現在のカーソル位置に Bibliography スタイルのセルを挿入する。\n" <>
  "参考文献リストを管理する。\n" <>
  "形式: {{<<Key>>, <<Author>>, <<Year>>, <<Title>>}, {\"key\", \"author\", \"year\", \"title\"}, ...}\n" <>
  "本文中で <<cite:key>> と記述するとエクスポート時に自動変換される。";

DocEditFigureMeta::usage =
  "DocEditFigureMeta[nb, cellIdx] は画像セルの図メタデータを編集する。\n" <>
  "ラベル（参照用キー）とキャプションを設定するダイアログを表示する。\n" <>
  "本文中で <<fig:label>> と記述するとエクスポート時に自動変換される。";

DocEditRefSources::usage =
  "DocEditRefSources[nb, cellIdx] はセルの依存資料を編集する。\n" <>
  "アタッチされた PDF のうち、そのセルの内容生成に使われた資料と\n" <>
  "参照ページ番号を設定する。LaTeX+Math エクスポート時に\n" <>
  "該当ページのみを LLM に送付してトークン消費を削減する。";

DocAutoInsertCitations::usage =
  "DocAutoInsertCitations[nb] はノートブック内の全セルに自動引用を挿入する。\n" <>
  "依存資料（refSources）から文献リストを構築し、\n" <>
  "LLM が本文中の適切な位置に <<cite:key>> マーカーを挿入する。\n" <>
  "Bibliography セルが存在しなければ末尾に自動生成する。";

DocExportMarkdown::usage =
  "DocExportMarkdown[nb] はノートブックを Markdown 形式でエクスポートする。\n" <>
  "出力先: NotebookDirectory[] / <ノートブック名>_md/\n" <>
  "Note, Dictionary, Directive, Bibliography スタイルのセルは出力から除外される。\n" <>
  "画像: ラスター→PNG, ベクター/計算結果→PDF で保存。\n" <>
  "<<fig:label>> と <<cite:key>> は自動変換される。\n" <>
  "Input セルはコードブロック、数式は TeX に変換される。";

DocExportLaTeX::usage =
  "DocExportLaTeX[nb] はノートブックを LaTeX 形式でエクスポートする。\n" <>
  "出力先: NotebookDirectory[] / <ノートブック名>_LaTeX/\n" <>
  "Note, Dictionary, Directive, Bibliography スタイルのセルは出力から除外される。\n" <>
  "画像: ラスター→PNG, ベクター/計算結果→PDF で保存。\n" <>
  "<<fig:label>> は \\ref{fig:label} に、<<cite:key>> は \\cite{key} に変換される。\n" <>
  "本文中の Unicode 数学記号 (添字・ギリシャ文字・∈ → × ⌈ 等) は決定的に LaTeX 数式へ変換し、\n" <>
  "_ ^ # % & 等はエスケープする (LLM 不要)。\\cite/\\ref のキーは ASCII に正規化される。\n" <>
  "プリアンブルは pLaTeX/upLaTeX (jsarticle+dvipdfmx, Overleaf の和文設定) と pdfLaTeX (CJKutf8) の\n" <>
  "両方で通るよう iftex で自動切替する。図は [!htbp] + 高さ制限で参照位置付近に置く。\n" <>
  "図セルの TaggingRules documentation/figFullPage -> True で独立ページ [p] の全ページ図にする (付録の一覧図など)。\n" <>
  "Options: \"MathFormat\" -> False（True で LLM による数式自動フォーマットを追加で行う）";

DocExportWord::usage =
  "DocExportWord[nb] はノートブックを Word (.docx) 形式でエクスポートする。\n" <>
  "内部で DocExportMarkdown を実行し、Pandoc で .docx に変換する。\n" <>
  "出力先: NotebookDirectory[] / <ノートブック名>_md/<ノートブック名>.docx\n" <>
  "Pandoc がインストールされている必要がある。\n" <>
  "Options: \"ReferenceDoc\" -> None（テンプレート .docx ファイルのパス）";

ShowDocPalette::usage =
  "ShowDocPalette[] はドキュメント作成用パレットを表示する。";

DocRefine::usage =
  "DocRefine[nb, cellIdx] は選択セルのテキストを LLM で校正する。\n" <>
  "文法的・表現上の不自然さを最小限の修正で訂正し、\n" <>
  "元の意味・構成・文体・トーンを完全に保持する。\n" <>
  "Directive/Dictionary セルの指示は厳守する。\n" <>
  "翻訳付きセルの場合は翻訳も連鎖更新する。\n" <>
  "対象外: idea モード、compute モード、メタセル。\n" <>
  "Options: Fallback -> False\n" <>
  "例: DocRefine[EvaluationNotebook[], 3]";

DocPolish::usage =
  "DocPolish[nb, cellIdx] は選択セルのテキストを LLM でより完璧に書き直す。\n" <>
  "内容（情報・主旨・意図）は保持しつつ、\n" <>
  "文の構成や言い回しを必要に応じて大きく変更する。\n" <>
  "Directive/Dictionary セルの指示は厳守する。\n" <>
  "翻訳付きセルの場合は翻訳も連鎖更新する。\n" <>
  "対象外: idea モード、compute モード、メタセル。\n" <>
  "Options: Fallback -> False\n" <>
  "例: DocPolish[EvaluationNotebook[], 3]";

DocSplitCell::usage =
  "DocSplitCell[nb, cellIdx] はカーソル位置でセルを前半・後半に分割する。\n" <>
  "パラグラフ/翻訳表示中: 表示テキストと保存データを対応位置で分割し、\n" <>
  "プロンプトがあれば LLM で前半・後半用に再生成する。\n" <>
  "普通のセル: テキストを単純に分割する。";

DocMergeCells::usage =
  "DocMergeCells[nb, cellIdxs] は複数セルを単一セルに合併する。\n" <>
  "テキスト・プロンプト・翻訳をそれぞれ結合し、最初のセルに統合する。\n" <>
  "モード・スタイルは最初のセルを維持する。";

DocSyncAll::usage =
  "DocSyncAll[nb] はノートブック内の全 paragraph/idea セルを、\n" <>
  "現在の指示(Directive)・辞書(Dictionary)・プロンプトに従って一括で\n" <>
  "再生成する。翻訳があれば連鎖的に翻訳も更新する。\n" <>
  "指示/辞書セルの最終更新時刻より後に編集された対象セルは\n" <>
  "「既に最新」と判断してスキップする（高速化）。\n" <>
  "確認ダイアログで実行前に警告を表示する。処理は非同期で進行し、\n" <>
  "フロントエンドをブロックしない。\n" <>
  "Options: Fallback -> False";

$DocTranslationLanguage::usage =
  "$DocTranslationLanguage は翻訳先の言語名。\n" <>
  "デフォルト: $Language が英語以外なら \"English\"、英語なら \"Japanese\"。\n" <>
  "ユーザーが任意の言語名に変更可能。\n" <>
  "例: $DocTranslationLanguage = \"French\"";

(* ---- オプション宣言 ---- *)
Options[DocExpandIdea] = {Fallback -> False};
Options[DocTranslate] = {Fallback -> False};
Options[DocSync] = {Fallback -> False};
Options[DocSyncAll] = {Fallback -> False};
Options[DocExportMarkdown] = {"MathFormat" -> False};
Options[DocExportLaTeX] = {"MathFormat" -> False};
Options[DocExportWord] = {"ReferenceDoc" -> None, "MathFormat" -> False};
Options[DocCompute] = {Fallback -> False};
Options[DocRefine] = {Fallback -> False};
Options[DocPolish] = {Fallback -> False};

Begin["`Private`"];

(* 2026-09-02: 応答型契約。展開/翻訳/更新/分割などテキスト変換系の LLM 呼び出しは
   常に "PlainText" 契約で行う。ClaudeQueryAsync 側が出力規則の付加・検証・
   1 回再問合せ・型付き Failure を担当する (<tool_call> 生テキスト等が段落として
   セルに流れた実機不具合への恒久対策)。構造化出力 (文献補完/引用挿入) は対象外。 *)
iDocLLMPlain[args___] := NBAccess`$NBLLMQueryFunc[args, "ResponseFormat" -> "PlainText"];
iDocTransformPlain[args___] := NBAccess`NBCellTransformWithLLM[args, "ResponseFormat" -> "PlainText"];

(* ============================================================
   ローカリゼーション
   ============================================================ *)
iL[ja_String, en_String] := If[$Language === "Japanese", ja, en];

(* ============================================================
   遅延ワンショット実行 (2026-05-13 改修)
   ============================================================
   旧実装は iDocOneShotAfter[expr, {N}] を直接使用していたが、
   これは claudecode の $iSharedPollingTask (3秒周期) と並列に
   独自の ScheduledTask をメインカーネル上に大量に登録するため、
   ClaudeRuntime の非同期実行 (ParallelSubmit + polling) と
   プリエンプティブタスクキューが競合し、相互ブロックの原因となる。

   改修方針: claudecode の ClaudeRegisterPollingTick (3秒周期共有tick)
   に「N秒経過後に1回だけ body を実行し自己解除」するエントリを乗せる。
   これにより documentation.wl は独自の ScheduledTask を一切作らず、
   ClaudeCode/Runtime の polling 機構と統一される。

   シグネチャは iDocOneShotAfter[body, {N}] と同型なので、
   ファイル全体の iDocOneShotAfter を単純な名前置換で
   iDocOneShotAfter に置き換えれば移行完了。

   注意: 共有 tick は 3秒間隔のため、delay の実際の発火タイミングは
   ceil(delay/3)*3 秒前後の粒度になる。UI のステータスメッセージ
   クリア (N=2,3,5) の用途では問題ない。precise な timing が必要な
   場合は使用しないこと (元から RunScheduledTask の粒度も粗い)。

   ClaudeCode\` が未ロードのとき (このパッケージ単体ロード時) は
   従来の iDocOneShotAfter にフォールバック。 *)
$iDocOneShotCounter = 0;

SetAttributes[iDocOneShotAfter, HoldAll];

(* 2026-12-16: 裏のタスクが、割り込んだ評価の FE への書き込みの途中 (外側が CallFrontEnd) に FE を呼ぶと、FE とカーネルが
   待ち合って止まる (claudecode.wl の iClaudeFETalkingQ の注)。下の RunScheduledTask の経路の中身は状態行の消去・
   処理の開始など FE に触るものなので、途中なら 0.5 秒後にやり直す。
   注: 下の ValueQ は関数の定義 (DownValues) だけの記号には False を返すので、claudecode を読み込んでいても
   実際にはいつも RunScheduledTask の経路を通っている (WL 15.0 で実測) *)
SetAttributes[iDocWhenFEFree, HoldFirst];
iDocWhenFEFree[body_] := If[IntersectingQ[Stack[], {MathLink`CallFrontEnd, MathLink`CallFrontEndHeld}],
  SessionSubmit[ScheduledTask[iDocWhenFEFree[body], {0.5}]]; Null,
  body];

iDocOneShotAfter[body_, {delay_?NumericQ}] :=
  Module[{key, startTime, hasRegisterFn, registerFn, unregisterFn,
          heldBody},
    heldBody = HoldComplete[body];
    
    hasRegisterFn = Quiet[
      ValueQ[ClaudeCode`ClaudeRegisterPollingTick] &&
      ValueQ[ClaudeCode`ClaudeUnregisterPollingTick]];
    
    If[!TrueQ[hasRegisterFn],
      (* フォールバック: 従来の iDocOneShotAfter
         (ClaudeCode\` 未ロード時のみ通る経路) *)
      Return[Quiet @ Check[
        RunScheduledTask[iDocWhenFEFree[ReleaseHold[heldBody]], {delay}],
        $Failed]]];
    
    $iDocOneShotCounter += 1;
    key = "DocOneShot_" <> ToString[$iDocOneShotCounter] <>
          "_" <> ToString[Round[1000 * AbsoluteTime[]]];
    startTime = AbsoluteTime[];
    registerFn = ClaudeCode`ClaudeRegisterPollingTick;
    unregisterFn = ClaudeCode`ClaudeUnregisterPollingTick;
    
    Quiet @ Check[
      registerFn[key,
        Function[Null,
          Module[{k = key, st = startTime, d = delay, ufn = unregisterFn,
                  hb = heldBody},
            If[AbsoluteTime[] - st >= d,
              (* 自己解除を先に行い、その後 body を評価する。
                 body 実行中の例外で解除が漏れることを防ぐ。 *)
              Quiet @ Check[ufn[k], Null];
              Quiet @ Check[ReleaseHold[hb], Null]]]],
        "Phase"    -> "DocOneShot",
        "Caller"   -> "Documentation",
        "Priority" -> 1000],
      $Failed]
  ];

iDocOneShotAfter[___] := $Failed;

(* ============================================================
   iDocWithoutRuntime (Phase 32j v2 Revert)
   ============================================================
   Phase 32j v1 で iScheduleAtAsync による非同期化を試みたが
   ClaudeEval 実行時に Mathematica 自体がクラッシュしたため Revert。
   再び Block で $UseClaudeRuntime = False を強制する旧方式に戻す。
   
   documentation の LLM 呼び出しは旧パス (ClaudeQueryAsync) を通り、
   ClaudeRuntime ロード状態でも安定動作する。
   ============================================================ *)

SetAttributes[iDocWithoutRuntime, HoldFirst];
iDocWithoutRuntime[body_] :=
  Block[{ClaudeCode`$UseClaudeRuntime = False}, body];

(* ============================================================
   UI 優先度モード (2026-05-13 Phase 32e 改修)
   ============================================================
   旧設計: documentation のエントリで $claudeProgress を見て
   ClaudeRuntime が稼働中なら abort する「ガード」方式。
   → 問題: ガード後も Notebooks[] 等のフロントエンド同期呼び出しで
     ブロックする。また、UI 操作をブロックすること自体がユーザー体験
     として問題。

   新設計: UI 操作を「高優先度モード」として claudecode に伝え、
   その間 ClaudeRuntime async polling (Priority 10) を共有 tick の
   ループでスキップする。documentation 自身の遅延タスクは
   Priority 1000 で登録されているので継続実行される。
   → UI 操作は中断されず、ClaudeRuntime の負荷だけが下がる。
   → 30秒の自動タイムアウトで通常モードに戻る。
   ============================================================ *)

iDocBeginUIActivity[seconds_:30] :=
  Quiet @ Check[
    ClaudeCode`ClaudeBeginHighPriority[seconds],
    $Failed];

iDocBeginUIActivity[___] := $Failed;

(* ============================================================
   定数: 視覚スタイル
   ============================================================ *)

(* 展開の視覚表現: 左側枠線のみ制御。
   Background と CellDingbat は機密システム (NBAccess) の管轄であり、
   documentation 側では一切触らない。これにより機密背景色が保持される。 *)

(* パラグラフ表示モード: 左側に緑の枠線 *)
$iDocParagraphCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.3, 0.6, 0.5]
};

(* アイデア表示モード: 左側に琥珀色の枠線 *)
$iDocIdeaCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.8, 0.65, 0.3]
};

(* 翻訳表示モード: 左側に青の枠線 *)
$iDocTranslationCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.3, 0.45, 0.75]
};

(* 翻訳付きセル（元テキスト表示中）: 左側に水色の枠線 *)
$iDocTranslatedCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.5, 0.75, 0.9]
};

(* ============================================================
   TaggingRules パス定数
   ============================================================ *)
$iDocTagRoot = "documentation";
$iDocTagAlternate = {$iDocTagRoot, "alternate"};
$iDocTagMode = {$iDocTagRoot, "mode"};
$iDocTagTranslation = {$iDocTagRoot, "translation"};
$iDocTagTranslationSrc = {$iDocTagRoot, "translationSrc"};
$iDocTagShowTranslation = {$iDocTagRoot, "showTranslation"};
$iDocTagExcludeExport = {$iDocTagRoot, "excludeExport"};
$iDocTagFigLabel = {$iDocTagRoot, "figLabel"};
$iDocTagFigCaption = {$iDocTagRoot, "figCaption"};
$iDocTagFigFullPage = {$iDocTagRoot, "figFullPage"}; (* True: LaTeX で独立ページ [p] の全ページ図 *)
(* 図の翻訳 (2026-10-07): 図中の文字を翻訳先言語に置き換えた図を、テキストセルの翻訳と同じ
   mode = "translated" / showTranslation で原語図 ↔ 翻訳図と切り替える。内容は BoxData なので
   図清書と同じく Compress 文字列で TaggingRules に保持する。
   figTranslationBoxes    : 翻訳版の図セル内容 (Compress 文字列)。原語図表示中に必須
   figTranslationSrcBoxes : 原語版の図セル内容 (Compress 文字列)。翻訳図表示中に必須 (切替時に自動保存)
   figCaptionTranslation  : 翻訳先言語のキャプション。エクスポート時に LLM 翻訳の代わりに使う *)
$iDocTagFigTranslationBoxes = {$iDocTagRoot, "figTranslationBoxes"};
$iDocTagFigTranslationSrcBoxes = {$iDocTagRoot, "figTranslationSrcBoxes"};
$iDocTagFigCaptionTranslation = {$iDocTagRoot, "figCaptionTranslation"};
$iDocTagCleanText = {$iDocTagRoot, "cleanText"};
$iDocTagCleanMode = {$iDocTagRoot, "cleanMode"};
$iDocTagRefSources = {$iDocTagRoot, "refSources"};
(* 図清書 (Figure clean-up / 清書): 手書き図 ↔ ベクター清書図 の切替用。
   figOutline   : 元の手書き図セル内容 (Compress 文字列)
   figCleanBoxes: 清書後の Graphics ボックス (BoxData, Compress 文字列)
   figCleanCode : 清書時に LLM が生成した Graphics コード (再編集/参照用)
   モード値は $iDocTagMode に "figClean" / "figOutline" を格納する。 *)
$iDocTagFigOutline = {$iDocTagRoot, "figOutline"};
$iDocTagFigCleanBoxes = {$iDocTagRoot, "figCleanBoxes"};
$iDocTagFigCleanCode = {$iDocTagRoot, "figCleanCode"};

(* ============================================================
   パレット状態
   ============================================================ *)
If[!ValueQ[$docPalette], $docPalette = None];
(* 直前の操作対象セル記憶: {nb, cellIdx}
   セル選択が解除されても、同じノートブック上なら直前のセルを再利用する。
   別セルの選択、別ノートブックへの切替でクリアされる。 *)
$iDocLastTarget = {None, 0};

(* ============================================================
   パレット用: ノートブック/セル解決 (UI メタデータのみ、内容非接触)
   ============================================================ *)

(* キャッシュ: 一度成功した UserNotebook を覚えておき、
   再評価時の Notebooks[] フロントエンド同期呼び出しを最小化する。
   2026-05-13 改修: ClaudeRuntime 等が大量セル書き込みでフロントエンドを
   占有している間に Notebooks[] を呼ぶと「ノートブックコンテンツを
   フォーマットしています」ダイアログでフリーズに見える長時間ブロックが
   発生する。 *)
If[!ValueQ[$iDocCachedUserNb], $iDocCachedUserNb = None];

(* パレットから呼ばれても正しいユーザーノートブックを返す。
   InputNotebook[] を最優先 → キャッシュ → Notebooks[] の順。
   Notebooks[] はフロントエンド占有時に長時間ブロックするため最後の手段。 *)
iDocUserNotebook[] :=
  Module[{nb, nbs},
    nb = Quiet[InputNotebook[]];
    If[Head[nb] === NotebookObject &&
       Quiet[CurrentValue[nb, WindowClickSelect]] =!= False,
      $iDocCachedUserNb = nb;
      Return[nb]];
    
    (* InputNotebook が使えない/パレット側のとき: キャッシュを優先 *)
    If[Head[$iDocCachedUserNb] === NotebookObject &&
       Quiet @ Check[
         CurrentValue[$iDocCachedUserNb, WindowClickSelect] =!= False,
         False],
      Return[$iDocCachedUserNb]];
    
    (* キャッシュもない場合のみ Notebooks[] にフォールバック。
       TimeConstrained で 0.5秒でタイムアウト (フリーズ防止)。
       2026-05-15 fix: Notebooks[] が $TimedOut や $Aborted など atomic な値を
       返した場合 Select::normal が出るため、List であることを明示確認する。 *)
    nbs = TimeConstrained[
      Module[{nbList = Quiet @ Check[Notebooks[], $Failed]},
        If[!ListQ[nbList],
          $Failed,
          Select[nbList,
            Quiet[CurrentValue[#, WindowClickSelect]] =!= False &&
            !TrueQ[Quiet[CurrentValue[#, Saveable] === False &&
                          CurrentValue[#, WindowFloating]]] &]]],
      0.5,
      $TimedOut];
    
    If[nbs === $TimedOut || nbs === $Failed || !ListQ[nbs],
      (* フロントエンド占有中 / Notebooks[] 評価失敗:
         InputNotebook の結果を返す
         (NotebookObject でなくとも下流のチェックで弾かれる) *)
      Return[nb]];
    
    If[Length[nbs] > 0,
      $iDocCachedUserNb = First[nbs];
      First[nbs],
      nb]
  ];

iDocUserNotebook[___] := Quiet[InputNotebook[]];

(* 操作対象セルインデックスを1つ解決する。
   セルブラケット選択があればそれを使い記憶する。
   選択がない場合、同じノートブック上の直前操作セルを再利用する。
   ノートブックが変わったら記憶をクリアする。 *)
iDocResolveTargetCell[] :=
  Module[{nb, idxs},
    nb = iDocUserNotebook[];
    If[Head[nb] =!= NotebookObject, Return[{$Failed, 0}]];
    If[$iDocLastTarget[[1]] =!= None && $iDocLastTarget[[1]] =!= nb,
      $iDocLastTarget = {None, 0}];
    NBAccess`NBInvalidateCellsCache[nb];
    idxs = NBAccess`NBSelectedCellIndices[nb];
    If[Length[idxs] > 0,
      $iDocLastTarget = {nb, First[idxs]};
      {nb, First[idxs]},
      If[$iDocLastTarget[[1]] === nb && $iDocLastTarget[[2]] > 0,
        {nb, $iDocLastTarget[[2]]},
        {nb, 0}]
    ]
  ];

(* 操作対象セルインデックスを複数解決する（セルグループ選択対応）。
   複数選択: そのまま全インデックスを返す。
   単一選択 or カーソル位置: 1要素リストとして返す。
   選択なし: 直前操作セルを再利用。 *)
iDocResolveTargetCells[] :=
  Module[{nb, idxs},
    nb = iDocUserNotebook[];
    If[Head[nb] =!= NotebookObject, Return[{$Failed, {}}]];
    If[$iDocLastTarget[[1]] =!= None && $iDocLastTarget[[1]] =!= nb,
      $iDocLastTarget = {None, 0}];
    NBAccess`NBInvalidateCellsCache[nb];
    idxs = NBAccess`NBSelectedCellIndices[nb];
    If[Length[idxs] > 0,
      $iDocLastTarget = {nb, First[idxs]};
      {nb, idxs},
      If[$iDocLastTarget[[1]] === nb && $iDocLastTarget[[2]] > 0,
        {nb, {$iDocLastTarget[[2]]}},
        {nb, {}}]
    ]
  ];

(* ============================================================
   言語ヘルパー
   ============================================================ *)

(* $Language に基づく出力言語名。展開プロンプトで使用。 *)
iDocOutputLanguage[] := Module[{lang},
  lang = If[StringQ[$Language], $Language, "Japanese"];
  Switch[lang,
    "Japanese", "Japanese",
    "English", "English",
    "ChineseSimplified", "Simplified Chinese",
    "ChineseTraditional", "Traditional Chinese",
    "Korean", "Korean",
    "French", "French",
    "German", "German",
    "Spanish", "Spanish",
    _, lang]
];

(* 翻訳先言語の初期化: $Language が英語以外なら英語に、英語なら日本語に *)
If[!StringQ[$DocTranslationLanguage],
  $DocTranslationLanguage = If[StringQ[$Language] && $Language === "English",
    "Japanese", "English"]];

(* 翻訳先言語を返す（大域変数経由） *)
iDocTranslationTarget[] := $DocTranslationLanguage;

(* テキストの言語をヒューリスティックで検出する。
   ひらがな・カタカナ → "Japanese"
   ハングル → "Korean"
   CJK統合漢字のみ（かな無し）→ "Chinese"
   それ以外 → "English" （ラテン文字系を一括） *)
iDocDetectTextLanguage[text_String] := Module[{sample},
  sample = StringTake[text, Min[500, StringLength[text]]];
  Which[
    StringContainsQ[sample,
      RegularExpression["[\\x{3040}-\\x{309F}\\x{30A0}-\\x{30FF}]"]],
      "Japanese",
    StringContainsQ[sample,
      RegularExpression["[\\x{AC00}-\\x{D7AF}]"]],
      "Korean",
    StringContainsQ[sample,
      RegularExpression["[\\x{4E00}-\\x{9FFF}]"]],
      "Chinese",
    True,
      "English"
  ]
];

(* $Language を検出言語と比較可能な形式に変換 *)
iDocLangCategory[lang_String] := Switch[lang,
  "Japanese", "Japanese",
  "English", "English",
  "Korean", "Korean",
  "ChineseSimplified" | "ChineseTraditional", "Chinese",
  "French" | "German" | "Spanish" | "Italian" | "Portuguese", "European",
  _, "Other"
];

(* 普通のセル用: テキスト言語を検出して翻訳先を決定する。
   テキストの言語が $Language と異なる → $Language に翻訳
   テキストの言語が $Language と同じ → iDocTranslationTarget[] *)
iDocTranslationTargetForText[text_String] := Module[{detected, myLang},
  detected = iDocDetectTextLanguage[text];
  myLang = iDocLangCategory[If[StringQ[$Language], $Language, "Japanese"]];
  If[detected =!= myLang,
    (* テキストの言語が $Language と異なる → $Language に翻訳 *)
    iDocOutputLanguage[],
    (* 同じ → 別の言語に翻訳 *)
    iDocTranslationTarget[]]
];

(* ============================================================
   LLM プロンプト構築関数 (NBCellTransformWithLLM の promptFn として使う)
   ============================================================ *)

(* ノートブックのコンテキスト情報を収集する。
   対象セルの周辺セルテキストとアタッチメント情報を含む。
   LLM がアイデア中の略語・固有名詞を正しく解釈するために使う。 *)
iDocCollectContext[nb_NotebookObject, cellIdx_Integer] :=
  Module[{nCells, texts = {}, mode, text, style, atts, attNames, maxCells = 30},
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];
    (* 周辺セルの要約を収集（自分自身を除く、最大 maxCells セル） *)
    Do[
      If[i =!= cellIdx,
        style = NBAccess`NBCellStyle[nb, i];
        If[MemberQ[{"Text", "Section", "Subsection", "Subsubsection", "Title",
                     "Subtitle", "Chapter"}, style],
          text = Quiet[NBAccess`NBCellGetText[nb, i]];
          If[StringQ[text] && StringLength[text] > 0,
            (* 長すぎるセルは先頭200文字に切り詰め *)
            text = If[StringLength[text] > 200,
              StringTake[text, 200] <> "...", text];
            mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode];
            AppendTo[texts,
              "[Cell " <> ToString[i] <>
              If[StringQ[mode], " (" <> mode <> ")", ""] <>
              "] " <> text]]]],
    {i, Max[1, cellIdx - maxCells], Min[nCells, cellIdx + maxCells]}];
    (* アタッチメント情報: NBAccess 公開 API 経由 *)
    atts = Quiet[NBAccess`NBHistoryGetAttachments[nb, "history"]];
    attNames = If[ListQ[atts] && Length[atts] > 0,
      "Attached files: " <> StringRiffle[FileNameTake /@ atts, ", "],
      ""];
    (* コンテキスト文字列を構築 *)
    If[Length[texts] === 0 && attNames === "", "",
      "=== Document context (use this to disambiguate terms) ===\n" <>
      If[attNames =!= "", attNames <> "\n", ""] <>
      If[Length[texts] > 0,
        "Surrounding cells:\n" <> StringRiffle[texts, "\n"] <> "\n", ""] <>
      "=== End context ===\n\n"]
  ];

(* ノートブック内の Dictionary セルから用語辞書を収集する。
   翻訳時に LLM が用語対応を遵守するために使う。 *)
iDocCollectDictionary[nb_NotebookObject] :=
  Module[{nCells, text, entries = {}},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[iDocIsDictionaryCell[nb, i],
        text = Quiet[NBAccess`NBCellGetText[nb, i]];
        If[StringQ[text] && StringLength[text] > 0,
          AppendTo[entries, text]]],
    {i, nCells}];
    If[Length[entries] === 0, "",
      "=== Dictionary (MUST use these term mappings when translating) ===\n" <>
      StringRiffle[entries, "\n"] <>
      "\n=== End Dictionary ===\n\n"]
  ];

(* ノートブック内の Directive セルから指示を収集する。
   複数の Directive セルがある場合はすべてマージし、
   LLM が各指示を等しく重要と認識できるよう番号付きで提示する。
   展開・翻訳・同期時に LLM が遵守すべき指示。 *)
iDocCollectDirectives[nb_NotebookObject] :=
  Module[{nCells, text, directives = {}, n, body},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[iDocIsDirectiveCell[nb, i],
        text = Quiet[NBAccess`NBCellGetText[nb, i]];
        If[StringQ[text] && StringLength[StringTrim[text]] > 0,
          AppendTo[directives, StringTrim[text]]]],
    {i, nCells}];
    n = Length[directives];
    If[n === 0, Return[""]];
    (* 複数ある場合は番号付き、1つなら番号なしで提示 *)
    body = If[n === 1,
      First[directives],
      StringRiffle[
        MapIndexed[
          "[Directive " <> ToString[First[#2]] <> "]\n" <> #1 &,
          directives],
        "\n\n"]];
    "=== Directives (" <> ToString[n] <> " instruction" <>
      If[n === 1, "", "s"] <> ", MUST follow " <>
      If[n === 1, "strictly", "ALL strictly"] <> ") ===\n" <>
    "These directives apply to ALL content in this document (paragraphs, " <>
    "translations, etc.). If the current content violates " <>
    If[n === 1, "this directive", "ANY of these directives"] <>
    ", it MUST be corrected — even if no other change is " <>
    "requested. Do NOT preserve existing text that violates the directives.\n\n" <>
    body <>
    "\n=== End Directives ===\n\n"
  ];

(* ------------------------------------------------------------
   セルの最終変更時刻取得ヘルパー（一括同期のスキップ判定用）
   ------------------------------------------------------------ *)

(* 指定セルの最終変更時刻 (AbsoluteTime 秒単位)。
   取得できなかった場合は 0 を返す（= 最も古い扱い）。 *)
iDocCellLastModified[nb_NotebookObject, cellIdx_Integer] :=
  Module[{cells, cellObj, times, flat},
    cells = Quiet[Cells[nb]];
    If[!ListQ[cells] || cellIdx < 1 || cellIdx > Length[cells],
      Return[0.]];
    cellObj = cells[[cellIdx]];
    times = Quiet[CurrentValue[cellObj, CellChangeTimes]];
    (* CellChangeTimes は {t1, t2, ...} もしくは {{t1a, t1b}, ...} 形式 *)
    If[!ListQ[times] || Length[times] === 0, Return[0.]];
    flat = Cases[Flatten[{times}], _?NumericQ];
    If[Length[flat] === 0, 0., Max[flat]]
  ];

(* 指示系セル (Directive / Dictionary) の最終変更時刻の最大値。
   これらのセルが更新された時刻を「指示の最終更新時刻」として扱う。
   この時刻より後に編集された対象セルは、既に最新として一括同期をスキップする。 *)
iDocInstructionsLastModified[nb_NotebookObject] :=
  Module[{nCells, maxTime = 0., t},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[iDocIsDirectiveCell[nb, i] || iDocIsDictionaryCell[nb, i],
        t = iDocCellLastModified[nb, i];
        If[NumericQ[t] && t > maxTime, maxTime = t]],
      {i, nCells}];
    maxTime
  ];

(* Directive セルからエクスポート用のスタイル読み替え規則を解析する。
   {Subsection -> Section, Subsubsection -> Subsection} のような WL 式を検出。
   戻り値: Association<|"Subsection" -> "Section", ...|> *)
iDocParseStyleRemap[nb_NotebookObject] :=
  Module[{nCells, text, remap = <||>, matches, parsed},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[iDocIsDirectiveCell[nb, i],
        text = Quiet[NBAccess`NBCellGetText[nb, i]];
        If[StringQ[text],
          (* {A -> B, C -> D} パターンを探す *)
          matches = StringCases[text,
            RegularExpression["\\{[^{}]*->\\s*[^{}]*\\}"]];
          Do[
            parsed = Quiet[ToExpression[m, InputForm, Hold]];
            parsed = parsed /. Hold[x_] :> x;
            If[ListQ[parsed],
              Do[
                If[Head[rule] === Rule,
                  Module[{k = rule[[1]], v = rule[[2]]},
                    (* シンボル名を文字列に変換 *)
                    If[!StringQ[k], k = ToString[k]];
                    If[!StringQ[v], v = ToString[v]];
                    remap[k] = v]],
              {rule, parsed}]],
          {m, matches}]]],
    {i, nCells}];
    remap
  ];

iDocExpandPromptFn[ideaText_String, context_String:""] :=
  context <>
  iL[
    "あなたは熟練したライターです。以下の短いアイデアやフレーズを、" <>
    "よく練られた段落に発展させてください。\n" <>
    "ルール:\n" <>
    "- 元の意味と意図を忠実に保つ\n" <>
    "- 深み、明確さ、プロフェッショナルな文章品質を加える\n" <>
    "- 出力言語: " <> iDocOutputLanguage[] <> "\n" <>
    "- 【最重要】段落の本文テキストのみを出力すること。" <>
    "「Let me」「まず」「では」等の前置き、思考過程、説明、メタコメントは絶対に含めない。" <>
    "出力の最初の文字から最後の文字まですべてが段落の本文でなければならない\n" <>
    "- マークダウン記法は使わない\n" <>
    "- ドキュメントコンテキストがある場合は、略語や固有名詞の意味を文脈から判断する\n" <>
    "- Directives（指示）が提供されている場合は、その内容を厳守して生成する\n" <>
    "- Dictionary（辞書）が提供されている場合は、翻訳時にその用語対応を必ず使用する\n" <>
    "- 前後の文脈を考慮して、文書全体の流れに合った段落を生成する\n" <>
    "- 人名・所属・専門用語・年号・事実関係は正確であること。" <>
    "web検索ツール等の情報源が利用可能な場合は、不確実な固有名詞や事実を" <>
    "必ず検索して裏取りしてから記述し、推測や捏造を避ける\n" <>
    "- アタッチされた資料がコンテキストに含まれる場合は参照してよいが、" <>
    "資料を読む過程（「PDFを読みます」等）は絶対に出力に含めない\n" <>
    "- リクエストを実行できない場合（ファイル未検出・情報不足等）は、段落ではなく [ERROR]: に続けて理由を出力する\n\n" <>
    "アイデア:\n" <> ideaText,
    "You are a skilled writer. Develop the following brief idea or phrase " <>
    "into a well-crafted paragraph.\n" <>
    "Rules:\n" <>
    "- Maintain the original meaning and intent faithfully\n" <>
    "- Add depth, clarity, and professional quality prose\n" <>
    "- Output language: " <> iDocOutputLanguage[] <> "\n" <>
    "- CRITICAL: Output ONLY the paragraph body text. " <>
    "Do NOT include any preamble, thinking, meta-commentary, or explanation " <>
    "such as 'Let me...', 'I will...', 'Here is...', 'Based on...'. " <>
    "The very first character of your output must be the start of the paragraph itself\n" <>
    "- Do not use markdown formatting\n" <>
    "- If document context is provided, use it to disambiguate abbreviations and proper nouns\n" <>
    "- If Directives are provided, strictly follow their instructions\n" <>
    "- If a Dictionary is provided, always use the specified term mappings when translating\n" <>
    "- Consider the surrounding context to produce a paragraph that fits the overall document flow\n" <>
    "- Names, affiliations, technical terms, dates, and factual claims must be accurate. " <>
    "If web search tools or other sources are available, you MUST search to verify " <>
    "uncertain proper nouns and facts before writing, and avoid guessing or fabrication\n" <>
    "- If attached files are mentioned in context, use their content but NEVER output " <>
    "your reading process (e.g. 'Let me read the PDF')\n" <>
    "- If you cannot fulfill the request (file not found, insufficient info, etc.), output ONLY: [ERROR]: followed by the reason\n\n" <>
    "Idea:\n" <> ideaText
  ];

(* 再展開用プロンプト: 修正されたアイデアと以前のパラグラフの両方を渡す *)
iDocReExpandPromptFn[ideaText_String, prevParagraph_String, context_String:""] :=
  context <>
  iL[
    "あなたは熟練したライターです。以下の「修正されたアイデア」に基づいて、" <>
    "「以前の段落」を書き直してください。\n" <>
    "ルール（優先度の高い順）:\n" <>
    "- 【最優先】Directives（指示）が提供されている場合は、その内容を厳守する。" <>
    "**現在の段落が Directives に違反している場合は必ず修正すること** " <>
    "（他に変更指示がなくても修正する）。" <>
    "例: Directives で「ですます調で書く」と指定され、現在の段落が「である調」の場合、" <>
    "段落全体を「ですます調」に書き換える。" <>
    "Directives が文体・トーン・話し方（例: ですます調、である調、敬語等）・" <>
    "表記規則を指定している場合は、以前の段落の文体を破棄して Directives の指定に合わせる\n" <>
    "- Dictionary（辞書）が提供されている場合は、用語対応を必ず使用する\n" <>
    "- Directives で指定されていない範囲では、以前の段落の構成・段落の組み立て・" <>
    "ユーザーの個別編集を可能な限り踏襲する\n" <>
    "- 修正されたアイデアの内容変更に従って必要箇所を書き換える\n" <>
    "- 出力言語: " <> iDocOutputLanguage[] <> "\n" <>
    "- 【最重要】段落の本文テキストのみを出力すること。" <>
    "「Let me」「まず」「では」等の前置き、思考過程、説明、メタコメントは絶対に含めない。" <>
    "出力の最初の文字から最後の文字まですべてが段落の本文でなければならない\n" <>
    "- マークダウン記法は使わない\n" <>
    "- ドキュメントコンテキストがある場合は、略語や固有名詞の意味を文脈から判断する\n" <>
    "- 前後の文脈を考慮して、文書全体の流れに合った段落を生成する\n" <>
    "- アタッチされた資料がコンテキストに含まれる場合は参照してよいが、" <>
    "資料を読む過程は絶対に出力に含めない\n" <>
    "- リクエストを実行できない場合（ファイル未検出・情報不足等）は、段落ではなく [ERROR]: に続けて理由を出力する\n\n" <>
    "修正されたアイデア:\n" <> ideaText <>
    "\n\n以前の段落:\n" <> prevParagraph,
    "You are a skilled writer. Revise the 'Previous paragraph' based on " <>
    "the 'Updated idea' below.\n" <>
    "Rules (in priority order):\n" <>
    "- [HIGHEST PRIORITY] If Directives are provided, strictly follow them. " <>
    "**If the previous paragraph violates the Directives, you MUST correct it** " <>
    "(even if no other change is requested). " <>
    "Example: if Directives say 'use polite form' and the paragraph uses plain form, " <>
    "rewrite the entire paragraph in polite form. " <>
    "If Directives specify a style, tone, voice, register (e.g. polite/plain form), " <>
    "or writing convention, DISCARD the previous paragraph's style and conform to the Directives\n" <>
    "- If a Dictionary is provided, always use the specified term mappings\n" <>
    "- For aspects NOT specified by Directives, preserve the structure, " <>
    "paragraph organization, and individual user edits of the previous paragraph as much as possible\n" <>
    "- Update only the parts that need to change according to the updated idea\n" <>
    "- Output language: " <> iDocOutputLanguage[] <> "\n" <>
    "- CRITICAL: Output ONLY the paragraph body text. " <>
    "Do NOT include any preamble, thinking, meta-commentary, or explanation " <>
    "such as 'Let me...', 'I will...', 'Here is...', 'Based on...'. " <>
    "The very first character of your output must be the start of the paragraph itself\n" <>
    "- Do not use markdown formatting\n" <>
    "- If document context is provided, use it to disambiguate abbreviations and proper nouns\n" <>
    "- Consider the surrounding context to produce a paragraph that fits the overall document flow\n" <>
    "- If attached files are mentioned in context, use their content but NEVER output your reading process\n" <>
    "- If you cannot fulfill the request (file not found, insufficient info, etc.), output ONLY: [ERROR]: followed by the reason\n\n" <>
    "Updated idea:\n" <> ideaText <>
    "\n\nPrevious paragraph:\n" <> prevParagraph
  ];

(* パラグラフ更新プロンプト: パラグラフ表示中に展開ボタンを押した場合、
   現在のパラグラフを尊重しつつ、プロンプト・指示・文脈に従い更新する *)
iDocUpdateParagraphPromptFn[ideaText_String, currentParagraph_String, context_String:""] :=
  context <>
  iL[
    "あなたは熟練したライターです。以下の「現在の段落」を、" <>
    "「プロンプト（アイデア）」の指示に基づいて更新してください。\n" <>
    "ルール（優先度の高い順）:\n" <>
    "- 【最優先】Directives（指示）が提供されている場合は、その内容を厳守する。" <>
    "**現在の段落が Directives に違反している場合は必ず修正すること** " <>
    "（他に変更指示がなくても修正する）。" <>
    "例: Directives で「ですます調で書く」と指定され、現在の段落が「である調」の場合、" <>
    "段落全体を「ですます調」に書き換える。" <>
    "Directives が文体・トーン・話し方（例: ですます調、である調、敬語等）・" <>
    "表記規則を指定している場合は、現在の段落の文体を破棄して Directives の指定に合わせる\n" <>
    "- Dictionary（辞書）が提供されている場合は、翻訳時にその用語対応を必ず使用する\n" <>
    "- Directives で指定されていない範囲では、現在の段落の構成・段落の組み立て・" <>
    "ユーザーの個別編集を可能な限り尊重する\n" <>
    "- プロンプト（アイデア）の内容変更に従って必要箇所を更新する\n" <>
    "- ドキュメントコンテキストや文献情報がある場合は、それに基づいて内容の正確性を向上させる\n" <>
    "- 出力言語: " <> iDocOutputLanguage[] <> "\n" <>
    "- 【最重要】段落の本文テキストのみを出力すること。" <>
    "「Let me」「まず」「では」等の前置き、思考過程、説明、メタコメントは絶対に含めない。" <>
    "出力の最初の文字から最後の文字まですべてが段落の本文でなければならない\n" <>
    "- マークダウン記法は使わない\n" <>
    "- 前後の文脈を考慮して、文書全体の流れに合った段落を生成する\n" <>
    "- アタッチされた資料がコンテキストに含まれる場合は参照してよいが、" <>
    "資料を読む過程は絶対に出力に含めない\n" <>
    "- リクエストを実行できない場合は、段落ではなく [ERROR]: に続けて理由を出力する\n\n" <>
    "プロンプト（アイデア）:\n" <> ideaText <>
    "\n\n現在の段落:\n" <> currentParagraph,
    "You are a skilled writer. Update the 'Current paragraph' below based on " <>
    "the 'Prompt (idea)' and any provided Directives.\n" <>
    "Rules (in priority order):\n" <>
    "- [HIGHEST PRIORITY] If Directives are provided, strictly follow them. " <>
    "**If the current paragraph violates the Directives, you MUST correct it** " <>
    "(even if no other change is requested). " <>
    "Example: if Directives say 'use polite form' and the paragraph uses plain form, " <>
    "rewrite the entire paragraph in polite form. " <>
    "If Directives specify a style, tone, voice, register (e.g. polite/plain form), " <>
    "or writing convention, DISCARD the current paragraph's style and conform to the Directives\n" <>
    "- If a Dictionary is provided, always use the specified term mappings when translating\n" <>
    "- For aspects NOT specified by Directives, preserve the structure, " <>
    "paragraph organization, and individual user edits of the current paragraph as much as possible\n" <>
    "- Update content based on the prompt and Directives\n" <>
    "- If references or literature are available in context, use them to improve accuracy\n" <>
    "- Output language: " <> iDocOutputLanguage[] <> "\n" <>
    "- CRITICAL: Output ONLY the paragraph body text. " <>
    "Do NOT include any preamble, thinking, meta-commentary, or explanation " <>
    "such as 'Let me...', 'I will...', 'Here is...', 'Based on...'. " <>
    "The very first character of your output must be the start of the paragraph itself\n" <>
    "- Do not use markdown formatting\n" <>
    "- Consider the surrounding context to produce a paragraph that fits the overall document flow\n" <>
    "- If attached files are mentioned in context, use their content but NEVER output your reading process\n" <>
    "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
    "Prompt (idea):\n" <> ideaText <>
    "\n\nCurrent paragraph:\n" <> currentParagraph
  ];

(* 翻訳更新プロンプト: 翻訳表示中に翻訳ボタンを押した場合、
   現在の翻訳を尊重しつつ、パラグラフ・指示・文脈に従い更新する *)
iDocUpdateTranslationPromptFn[currentTranslation_String, targetLang_String,
    paragraph_String, ideaText_String, context_String:""] :=
  context <>
  iL[
    "以下の「現在の翻訳」を更新してください。\n" <>
    "「対応するパラグラフ」の内容に忠実に、翻訳の品質を向上させてください。\n" <>
    If[ideaText =!= "", "「プロンプト」は段落の背景情報として参照してください。\n", ""] <>
    "ルール:\n" <>
    "- 現在の翻訳の文体・ユーザーの修正を最大限尊重する\n" <>
    "- 対応するパラグラフの内容に基づいて、翻訳の正確性・流暢さを向上させる\n" <>
    "- Directives（指示）が提供されている場合は、翻訳に関する指示を厳守する\n" <>
    "- Dictionary（辞書）が提供されている場合は、その用語対応を必ず使用する\n" <>
    "- 出力言語: " <> targetLang <> "\n" <>
    "- 【最重要】翻訳テキストのみを出力すること。" <>
    "前置き、思考過程、説明、メタコメントは絶対に含めない\n" <>
    "- マークダウン記法は使わない\n" <>
    "- 前後の文脈を考慮して、文書全体の流れに合った翻訳を生成する\n" <>
    "- リクエストを実行できない場合は、翻訳ではなく [ERROR]: に続けて理由を出力する\n\n" <>
    If[ideaText =!= "", "プロンプト:\n" <> ideaText <> "\n\n", ""] <>
    "対応するパラグラフ:\n" <> paragraph <>
    "\n\n現在の翻訳:\n" <> currentTranslation,
    "Update the 'Current translation' below to improve its quality.\n" <>
    "Base the update on the 'Corresponding paragraph' content.\n" <>
    If[ideaText =!= "", "The 'Prompt' provides background context for the paragraph.\n", ""] <>
    "Rules:\n" <>
    "- Preserve the style and user edits in the current translation as much as possible\n" <>
    "- Improve accuracy and fluency based on the corresponding paragraph\n" <>
    "- If Directives are provided, strictly follow translation-related instructions\n" <>
    "- If a Dictionary is provided, ALWAYS use the specified term mappings\n" <>
    "- Target language: " <> targetLang <> "\n" <>
    "- CRITICAL: Output ONLY the updated translation. " <>
    "Do NOT include any preamble, thinking, or meta-commentary. " <>
    "The very first character must be the start of the translation itself\n" <>
    "- Do not use markdown formatting\n" <>
    "- Consider the surrounding context to produce a translation that fits the overall document flow\n" <>
    "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
    If[ideaText =!= "", "Prompt:\n" <> ideaText <> "\n\n", ""] <>
    "Corresponding paragraph:\n" <> paragraph <>
    "\n\nCurrent translation:\n" <> currentTranslation
  ];

(* ============================================================
   セル書き込みヘルパー: 編集追跡付き
   ============================================================ *)

(* テキストを書き込み、クリーンコピーを保存する。
   切替時に編集検出に使う。 *)
iDocWriteAndTrack[nb_NotebookObject, cellIdx_Integer, text_String] :=
  Module[{savedScroll},
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];
    NBAccess`NBInvalidateCellsCache[nb];
    NBAccess`NBCellWriteText[nb, cellIdx, text];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagCleanText, text];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagCleanMode,
      ToString[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode]] <> ":" <>
      ToString[TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation]]]];
    NBAccess`NBSelectCell[nb, cellIdx];
    Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]]];
DocExpandIdea[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  Module[{mode, prevParagraph, useFallback, promptFn, context, dictionary, directives,
          currentParagraph, ideaText, prompt, privLevel, savedScroll},
    useFallback = TrueQ[OptionValue[Fallback]];

    (* Note/Dictionary/Directive セルは対象外 *)
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];

    (* 自動スクロールを無効化: 非同期LLM呼び出しによるジャンプを防止 *)
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];

    (* 現在のモード確認 (NBAccess 経由) *)
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];

    (* パラグラフ表示中 → パラグラフをインプレース更新 *)
    If[mode === "paragraph",
      NBAccess`NBInvalidateCellsCache[nb];
      currentParagraph = NBAccess`NBCellGetText[nb, cellIdx];
      ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
      If[!StringQ[currentParagraph] || StringTrim[currentParagraph] === "",
        Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
        Return[$Failed]];
      If[!StringQ[ideaText], ideaText = ""];
      (* コンテキスト収集 *)
      directives = iDocCollectDirectives[nb];
      dictionary = iDocCollectDictionary[nb];
      context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
      prompt = iDocUpdateParagraphPromptFn[ideaText, currentParagraph,
        context <> iDocCiteContext[nb, ideaText]];
      privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["パラグラフ更新中...", "Updating paragraph..."]];
      iDocSetJobAnchorCell[nb, cellIdx];
      With[{nb2 = nb, ci = cellIdx, ss = savedScroll},
        iDocLLMPlain[prompt,
          Function[response,
            If[StringQ[response] && !StringStartsQ[response, "Error"] &&
               !StringStartsQ[response, "[ERROR]"],
              NBAccess`NBInvalidateCellsCache[nb2];
              iDocWriteAndTrack[nb2, ci, StringTrim[response]];
              (* 翻訳があれば連鎖更新 *)
              Module[{trans, tl, oldTrans, idea2,
                      ctx2, dict2, dir2},
                trans = NBAccess`NBCellGetTaggingRule[nb2, ci, $iDocTagTranslation];
                If[StringQ[trans] && StringTrim[trans] =!= "",
                  tl = iDocTranslationTargetForText[StringTrim[response]];
                  oldTrans = trans;
                  idea2 = NBAccess`NBCellGetTaggingRule[nb2, ci, $iDocTagAlternate];
                  If[!StringQ[idea2], idea2 = ""];
                  dir2 = iDocCollectDirectives[nb2];
                  dict2 = iDocCollectDictionary[nb2];
                  ctx2 = dir2 <> dict2 <> iDocCollectContext[nb2, ci];
                  iDocLLMPlain[
                    iDocReTranslatePromptFn[StringTrim[response], tl, oldTrans, idea2, ctx2],
                    Function[tResponse,
                      If[StringQ[tResponse] && !StringStartsQ[tResponse, "Error"] &&
                         !StringStartsQ[tResponse, "[ERROR]"],
                        NBAccess`NBCellSetTaggingRule[nb2, ci,
                          $iDocTagTranslation, StringTrim[tResponse]];
                        NBAccess`NBCellSetTaggingRule[nb2, ci,
                          $iDocTagTranslationSrc, StringTrim[response]]];
                      Quiet[CurrentValue[nb2, WindowStatusArea] =
                        iL["更新完了", "Update complete"]];
                      NBAccess`NBSelectCell[nb2, ci];
                      Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                      iDocOneShotAfter[With[{pNb = nb2},
                        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]],
                    nb2, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb2, ci],
                    Fallback -> useFallback],
                  (* 翻訳なし: 完了 *)
                  Quiet[CurrentValue[nb2, WindowStatusArea] =
                    iL["更新完了", "Update complete"]];
                  Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                  iDocOneShotAfter[With[{pNb = nb2},
                    Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
              (* エラー *)
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["更新エラー", "Update error"]];
              NBAccess`NBSelectCell[nb2, ci];
              Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
              iDocOneShotAfter[With[{pNb = nb2},
                Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
          nb, PrivacyLevel -> privLevel, Fallback -> useFallback]];
      (* 非同期呼び出し直後にセル選択を復元: カーソルジャンプ防止 *)
      NBAccess`NBSelectCell[nb, cellIdx];
      Return[]];

    (* ノートブックコンテキスト収集: 周辺セル + アタッチメント情報 + 辞書 + 指示 *)
    context = iDocCollectContext[nb, cellIdx];
    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> context;

    (* プロンプト構築関数の選択 *)
    prevParagraph = If[mode === "idea",
      NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate],
      None];
    promptFn = If[StringQ[prevParagraph] && StringTrim[prevParagraph] =!= "",
      With[{prev = prevParagraph, ctx = context, nbC = nb},
        Function[t, iDocReExpandPromptFn[t, prev,
          ctx <> iDocCiteContext[nbC, t]]]],
      With[{ctx = context, nbC = nb},
        Function[t, iDocExpandPromptFn[t, ctx <> iDocCiteContext[nbC, t]]]]
    ];

    (* 非同期 LLM 変換: カーネルをブロックしない。
       Phase 32f (2026-05-13) 改修: completionFn 本体を iDocOneShotAfter
       (Priority 1000) で遅延実行する。これにより LLM 応答受信直後の
       メインカーネル占有時間を最小化し、ユーザー UI 操作の応答性を確保する。
       また各 NBCellSet 呼び出し間に Pause[0.05] を挟みフロントエンドが
       他のリクエストに応答する隙間を作る。 *)
    iDocSetJobAnchorCell[nb, cellIdx];
    With[{nb2 = nb, cellAtts = iDocGetCurrentAttachments[nb], ss = savedScroll},
      iDocTransformPlain[nb, cellIdx,
        promptFn,
        (* completionFn: LLM 応答後に呼ばれる軽量ラッパー。
           本体処理は iDocOneShotAfter で 0.1秒後に共有 tick 経由実行。 *)
        Function[result,
          With[{r = result},
            iDocOneShotAfter[
              If[AssociationQ[r],
                Module[{ci = r["CellIdx"]},
                  NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagAlternate,
                    r["OriginalText"]]; Pause[0.05];
                  NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagMode, "paragraph"];
                  Pause[0.05];
                  NBAccess`NBCellSetOptions[nb2, ci,
                    Sequence @@ $iDocParagraphCellOpts]; Pause[0.05];
                  (* 編集追跡: 展開結果をクリーンテキストとして記録 *)
                  NBAccess`NBCellSetTaggingRule[nb2, ci,
                    $iDocTagCleanText, r["Response"]]; Pause[0.05];
                  (* 依存資料: 展開時のアタッチメントを記録（既存設定がなければ）。
                     指示テキストに <<cite:key>> があれば、その解決ソース
                     (File/URL/sv URI) を優先して記録する。 *)
                  If[Length[iDocGetRefSources[nb2, ci]] === 0,
                    Module[{citedSrcs, pdfAtts},
                      citedSrcs = Quiet @ Check[
                        iDocCitedRefSources[nb2, r["OriginalText"]], {}];
                      Which[
                        Length[citedSrcs] > 0,
                          iDocSetRefSources[nb2, ci, citedSrcs],
                        Length[cellAtts] > 0,
                          pdfAtts = Select[cellAtts,
                            StringEndsQ[#, ".pdf", IgnoreCase -> True] &];
                          If[Length[pdfAtts] > 0,
                            iDocSetRefSources[nb2, ci,
                              {#, All} & /@ pdfAtts]]]]];
                  (* セル選択位置を復元 *)
                  NBAccess`NBSelectCell[nb2, ci];
                  Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]]],
                (* エラー *)
                Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                (* 2026-09-02: 実エラー文 (NBAccess`$NBLLMLastError) を併記する。
                   これまでは一般文しか出ず、LM Studio の plugin 拒否 400 等が
                   ユーザーに見えなかった。 *)
                MessageDialog[iL[
                  "エラー: LLM 応答を取得できませんでした。",
                  "Error: Could not get LLM response."] <>
                  With[{e = NBAccess`$NBLLMLastError},
                    If[StringQ[e] && StringTrim[e] =!= "",
                      "\n\n" <> StringTake[StringTrim[e], UpTo[600]], ""]]]],
              {0.1}]]],
        Fallback -> useFallback]
    ];
    (* 非同期呼び出し直後にセル選択を復元: カーソルジャンプ防止 *)
    NBAccess`NBSelectCell[nb, cellIdx];
  ];
(* 編集検出の比較: 両側を FrontEnd の InputText 形式 (名前付き文字は長い名前の形、× や ≥ は ASCII) に揃えてから比べる。
   NBCellGetText は書式付きセルでも実文字を返すようになった (2026-11-05) が、それ以前にノートブックへ保存した
   cleanText / translationSrc は InputText 形式のままなので、片側だけの正規化だと未編集のセルを編集済みと誤判定する。 *)
iDocInputTextForm[s_String] :=
  Module[{r},
    r = Quiet[FrontEndExecute[FrontEnd`ExportPacket[Cell[s, "Text"], "InputText"]]];
    If[MatchQ[r, {_String, ___}] && StringTrim[First[r]] =!= "", StringTrim[First[r]], StringTrim[s]]];
iDocTextDiffersQ[current_String, clean_String] :=
  current =!= clean && StringTrim[current] =!= StringTrim[clean] &&
  iDocInputTextForm[current] =!= iDocInputTextForm[clean];

DocToggleView[nb_NotebookObject, cellIdx_Integer] :=
  Module[{currentText, mode, alternate, newMode, showTrans, transSrc,
          storedTranslation, cleanText, wasEdited, prevMode, prevShowTrans},
    (* Note/Dictionary/Directive セルは対象外 *)
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    NBAccess`NBInvalidateCellsCache[nb];
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];

    (* ========================================================
       図清書モード: figClean ↔ figOutline (手書き ↔ 清書済み)
       図はテキストではないため編集検出フローを経由せず専用処理する。
       ======================================================== *)
    If[mode === "figClean" || mode === "figOutline",
      iDocToggleFigureClean[nb, cellIdx, mode];
      Return[]];

    (* 図の翻訳セル (mode="translated" + figTranslationBoxes/figTranslationSrcBoxes):
       原語図 ↔ 翻訳図。図はテキストではないため編集検出フローを経由せず専用処理する。 *)
    If[mode === "translated" && iDocFigureTranslationCellQ[nb, cellIdx],
      iDocToggleFigureTranslation[nb, cellIdx, TrueQ[showTrans]];
      Return[]];

    (* 編集検出: cleanText と現在テキストを比較。
       cleanMode が現在のモードと一致する場合のみ編集ありと判定する。
       モードが変わっていれば cleanText は前のモードの残留値なので無視する。 *)
    cleanText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagCleanText];
    currentText = NBAccess`NBCellGetText[nb, cellIdx];
    Module[{cleanMode, currentMode},
      cleanMode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagCleanMode];
      currentMode = ToString[mode] <> ":" <> ToString[TrueQ[showTrans]];
      wasEdited = StringQ[cleanText] && StringQ[currentText] &&
        StringQ[cleanMode] && cleanMode === currentMode &&
        iDocTextDiffersQ[currentText, cleanText]];
    prevMode = If[StringQ[mode], mode, ""];
    prevShowTrans = TrueQ[showTrans];

    (* ========================================================
       翻訳付きセル (mode="translated"): 元テキスト ↔ 翻訳
       ======================================================== *)
    If[mode === "translated",
      If[TrueQ[showTrans],
        (* 翻訳表示中 → 元テキストに戻す（水色枠） *)
        transSrc = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
        If[StringQ[transSrc],
          (* 編集済みなら翻訳を保存 *)
          If[wasEdited,
            NBAccess`NBCellSetTaggingRule[nb, cellIdx,
              $iDocTagTranslation, currentText],
            NBAccess`NBCellSetTaggingRule[nb, cellIdx,
              $iDocTagTranslation, NBAccess`NBCellGetText[nb, cellIdx]]];
          NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, False];
          NBAccess`NBCellSetOptions[nb, cellIdx,
            Sequence @@ $iDocTranslatedCellOpts];
          iDocWriteAndTrack[nb, cellIdx, transSrc];],
        (* 元テキスト表示中 → 翻訳を表示（青枠） *)
        storedTranslation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "",
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            $iDocTagTranslationSrc, NBAccess`NBCellGetText[nb, cellIdx]];
          NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, True];
          NBAccess`NBCellSetOptions[nb, cellIdx,
            Sequence @@ $iDocTranslationCellOpts];
          iDocWriteAndTrack[nb, cellIdx, storedTranslation];]];
      (* 編集済みならバックグラウンド同期 *)
      If[wasEdited,
        iDocPostToggleSync[nb, cellIdx, "translated", prevShowTrans,
          currentText, ClaudeCode`GetPaletteFallback[]]];
      Return[]];

    (* ========================================================
       翻訳表示中 (paragraph モード): 翻訳 → アイデアに戻す
       ======================================================== *)
    If[TrueQ[showTrans],
      transSrc = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
      If[StringQ[transSrc],
        (* 編集済みなら翻訳を保存 *)
        If[wasEdited,
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            $iDocTagTranslation, currentText],
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            $iDocTagTranslation, NBAccess`NBCellGetText[nb, cellIdx]]];
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, False]];
      alternate = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
      If[mode === "paragraph" && StringQ[alternate],
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagAlternate,
          If[StringQ[transSrc], transSrc,
            NBAccess`NBCellGetText[nb, cellIdx]]];
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "idea"];
        NBAccess`NBCellSetOptions[nb, cellIdx,
          Sequence @@ $iDocIdeaCellOpts];
        iDocWriteAndTrack[nb, cellIdx, alternate];
        (* 編集済みならバックグラウンド同期 *)
        If[wasEdited,
          iDocPostToggleSync[nb, cellIdx, prevMode, True,
            currentText, ClaudeCode`GetPaletteFallback[]]];
        Return[alternate]];
      (* fallback: 翻訳元を復元 *)
      If[StringQ[transSrc],
        NBAccess`NBCellSetOptions[nb, cellIdx,
          CellFrame -> Inherited, CellFrameColor -> Inherited];
        iDocWriteAndTrack[nb, cellIdx, transSrc];];
      If[wasEdited,
        iDocPostToggleSync[nb, cellIdx, prevMode, True,
          currentText, ClaudeCode`GetPaletteFallback[]]];
      Return[]];

    (* ========================================================
       計算モード: compute ↔ computePrompt
       ======================================================== *)
    If[mode === "compute" || mode === "computePrompt",
      currentText = NBAccess`NBCellGetText[nb, cellIdx];
      alternate = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
      If[!StringQ[alternate], Return[$Failed]];

      If[mode === "compute",
        (* コード表示 → プロンプト表示 *)
        (* 編集済みならコードを更新保存 *)
        If[wasEdited,
          NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagComputeCode, currentText]];
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "computePrompt"];
        NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocIdeaCellOpts];
        NBAccess`NBCellSetStyle[nb, cellIdx, "Text"];
        iDocWriteAndTrack[nb, cellIdx, alternate],
        (* プロンプト表示 → コード表示 *)
        Module[{code},
          (* 編集済みならプロンプトを更新保存 *)
          If[wasEdited,
            NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagAlternate, currentText]];
          code = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagComputeCode];
          If[!StringQ[code], Return[$Failed]];
          NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "compute"];
          NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocComputeCellOpts];
          iDocWriteCodeAndTrack[nb, cellIdx, code]]];
      Return[]];

    (* ========================================================
       通常フロー: idea ↔ paragraph (→ 翻訳があれば翻訳)
       ======================================================== *)
    currentText = NBAccess`NBCellGetText[nb, cellIdx];
    alternate = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];

    If[!StringQ[alternate],
      MessageDialog[iL[
        "このセルにはトグル可能なコンテンツがありません。\n先に「展開」を実行してください。",
        "No toggleable content in this cell.\nRun 'Expand' first."]];
      Return[$Failed]];

    (* パラグラフ表示中 → 翻訳があれば翻訳へ、なければアイデアへ *)
    If[mode === "paragraph",
      storedTranslation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
      If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "",
        NBAccess`NBCellSetTaggingRule[nb, cellIdx,
          $iDocTagTranslationSrc, currentText];
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, True];
        NBAccess`NBCellSetOptions[nb, cellIdx,
          Sequence @@ $iDocTranslationCellOpts];
        iDocWriteAndTrack[nb, cellIdx, storedTranslation];
        If[wasEdited,
          iDocPostToggleSync[nb, cellIdx, "paragraph", False,
            currentText, ClaudeCode`GetPaletteFallback[]]];
        Return[storedTranslation]]];

    (* idea ↔ paragraph の2段階トグル *)
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagAlternate,
      If[StringQ[currentText], currentText, ""]];
    newMode = If[mode === "paragraph", "idea", "paragraph"];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, newMode];
    NBAccess`NBCellSetOptions[nb, cellIdx,
      Sequence @@ If[newMode === "paragraph",
        $iDocParagraphCellOpts, $iDocIdeaCellOpts]];
    iDocWriteAndTrack[nb, cellIdx, alternate];

    (* 編集済みならバックグラウンド同期 *)
    If[wasEdited,
      iDocPostToggleSync[nb, cellIdx, prevMode, False,
        currentText, ClaudeCode`GetPaletteFallback[]]];

    alternate
  ];

(* ============================================================
   コア関数: 翻訳
   $Language が英語以外→英語に、英語→日本語に翻訳。
   翻訳結果は TaggingRules に保持し、切替可能。
   
   翻訳可能: パラグラフモード、普通のセル（モード未設定）
   翻訳不可: プロンプト（アイデア）モード、翻訳表示中
   
   再翻訳時は、プロンプト（あれば）を参照しつつ、
   ユーザーが修正した既存翻訳を踏襲して更新する。
   ============================================================ *)

(* 初回翻訳プロンプト: 普通のセル用（言語自動検出）
   テキストが primaryLang なら alternateLang に、それ以外なら primaryLang に翻訳する *)
iDocTranslateAutoPromptFn[text_String, primaryLang_String, alternateLang_String, context_String:""] :=
  context <>
  "Detect the language of the following text, then translate it.\n" <>
  "- If the text is in " <> primaryLang <> ", translate it into " <> alternateLang <> ".\n" <>
  "- If the text is in any other language, translate it into " <> primaryLang <> ".\n" <>
  "Rules:\n" <>
  "- Produce a natural, fluent translation\n" <>
  "- Preserve the original structure and meaning faithfully\n" <>
  "- CRITICAL: Output ONLY the translated text. " <>
  "Do NOT include any preamble, thinking, or meta-commentary " <>
  "such as 'Let me...', 'Here is...', 'The text is in...'. " <>
  "The very first character must be the start of the translation itself\n" <>
  "- Do not use markdown formatting\n" <>
  "- If Directives are provided above, strictly follow their instructions\n" <>
  "- If a Dictionary is provided above, ALWAYS use the specified term mappings for translation\n" <>
  "- Consider the surrounding context to produce a translation that fits the overall document flow\n" <>
  "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
  "Text to translate:\n" <> text;

(* パラグラフ用翻訳プロンプト: 固定ターゲット言語 *)
iDocTranslatePromptFn[text_String, targetLang_String, context_String:""] :=
  context <>
  "Translate the following text into " <> targetLang <> ".\n" <>
  "Rules:\n" <>
  "- Produce a natural, fluent translation\n" <>
  "- Preserve the original structure and meaning faithfully\n" <>
  "- CRITICAL: Output ONLY the translated text. " <>
  "Do NOT include any preamble, thinking, or meta-commentary. " <>
  "The very first character must be the start of the translation itself\n" <>
  "- Do not use markdown formatting\n" <>
  "- If Directives are provided above, strictly follow their instructions\n" <>
  "- If a Dictionary is provided above, ALWAYS use the specified term mappings for translation\n" <>
  "- Consider the surrounding context to produce a translation that fits the overall document flow\n" <>
  "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
  "Text to translate:\n" <> text;

(* 初回翻訳プロンプト（プロンプト参照付き） *)
iDocTranslateWithContextPromptFn[text_String, targetLang_String, ideaText_String, context_String:""] :=
  context <>
  "Translate the following paragraph into " <> targetLang <> ".\n" <>
  "The paragraph was written based on the 'Original prompt' below. " <>
  "Use it as context to improve translation accuracy.\n" <>
  "Rules:\n" <>
  "- Produce a natural, fluent translation\n" <>
  "- Preserve the original structure and meaning faithfully\n" <>
  "- CRITICAL: Output ONLY the translated text. " <>
  "Do NOT include any preamble, thinking, or meta-commentary. " <>
  "The very first character must be the start of the translation itself\n" <>
  "- Do not use markdown formatting\n" <>
  "- If Directives are provided above, strictly follow their instructions\n" <>
  "- If a Dictionary is provided above, ALWAYS use the specified term mappings for translation\n" <>
  "- Consider the surrounding context to produce a translation that fits the overall document flow\n" <>
  "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
  "Original prompt:\n" <> ideaText <>
  "\n\nParagraph to translate:\n" <> text;

(* 再翻訳プロンプト: 既存翻訳のユーザー修正を踏襲しつつ更新 *)
(* 翻訳が編集された場合に、元パラグラフ（同じ言語）を逆更新するためのプロンプト。
   DocSync の Case 3 および iDocPostToggleSync の翻訳→パラグラフ逆同期で使用される。 *)
iDocReverseSyncPromptFn[translation_String, currentParagraph_String,
    ideaText_String, targetLang_String, context_String:""] :=
  context <>
  "The paragraph below was translated, and then the user edited the translation.\n" <>
  "Update the original paragraph (written in " <> targetLang <> ") so that it " <>
  "reflects the meaning of the edited translation, while preserving the original " <>
  "paragraph's structure, tone, and style as much as possible.\n" <>
  "Rules:\n" <>
  "- Output ONLY the updated paragraph text in " <> targetLang <> "\n" <>
  "- No preamble, no explanation, no quotes, no markdown\n" <>
  "- The very first character must be the start of the updated paragraph\n" <>
  "- Preserve edits of the original paragraph that do not correspond to " <>
    "changes in the translation\n" <>
  "- Only modify parts of the paragraph that correspond to the translation edits\n" <>
  "- If Directives are provided above, strictly follow their instructions\n" <>
  "- If a Dictionary is provided above, ALWAYS use the specified term mappings\n" <>
  "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
  If[ideaText =!= "",
    "Original prompt/idea:\n" <> ideaText <> "\n\n", ""] <>
  "Current paragraph (to be updated):\n" <> currentParagraph <>
  "\n\nEdited translation:\n" <> translation;

iDocReTranslatePromptFn[text_String, targetLang_String,
    prevTranslation_String, ideaText_String, context_String:""] :=
  context <>
  "The paragraph below has been updated. Revise the 'Previous translation' accordingly.\n" <>
  If[ideaText =!= "",
    "The 'Original prompt' provides context for what the paragraph is about.\n", ""] <>
  "Rules:\n" <>
  "- Preserve user edits in the previous translation as much as possible\n" <>
  "- Update only the parts that correspond to changes in the paragraph\n" <>
  "- Produce a natural, fluent " <> targetLang <> " translation\n" <>
  "- Output ONLY the revised translation, nothing else\n" <>
  "- CRITICAL: Do NOT include any preamble, thinking, or meta-commentary. " <>
  "The very first character must be the start of the revised translation itself\n" <>
  "- Do not use markdown formatting\n" <>
  "- If Directives are provided above, strictly follow their instructions\n" <>
  "- If a Dictionary is provided above, ALWAYS use the specified term mappings for translation\n" <>
  "- Consider the surrounding context to produce a translation that fits the overall document flow\n" <>
  "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason\n\n" <>
  If[ideaText =!= "",
    "Original prompt:\n" <> ideaText <> "\n\n", ""] <>
  "Updated paragraph:\n" <> text <>
  "\n\nPrevious translation:\n" <> prevTranslation;

DocTranslate[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  Module[{currentText, storedTranslation, storedSrc, showTrans,
          mode, targetLang, useFallback, ideaText, promptFn,
          dictionary, directives, metaContext, privLevel, prompt, paragraph,
          savedScroll},
    useFallback = TrueQ[OptionValue[Fallback]];
    (* Note/Dictionary/Directive セルは対象外 *)
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];

    (* 自動スクロールを無効化: 非同期LLM呼び出しによるジャンプを防止 *)
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];

    NBAccess`NBInvalidateCellsCache[nb];

    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];

    (* 翻訳不可: プロンプト（アイデア）モード *)
    If[mode === "idea",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      MessageDialog[iL[
        "プロンプトモードでは翻訳できません。\n" <>
        "パラグラフに展開してから翻訳してください。",
        "Cannot translate in idea/prompt mode.\n" <>
        "Expand to paragraph first, then translate."]];
      Return[$Failed]];

    (* 翻訳表示中 → 翻訳をインプレース更新 *)
    If[TrueQ[showTrans],
      currentText = NBAccess`NBCellGetText[nb, cellIdx];
      If[!StringQ[currentText] || StringTrim[currentText] === "",
        Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
        Return[$Failed]];
      paragraph = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
      If[!StringQ[paragraph] || StringTrim[paragraph] === "",
        paragraph = ""];
      ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
      If[!StringQ[ideaText], ideaText = ""];
      (* 翻訳先言語: ソーステキストの言語に基づいて決定
         ソースが $Language と異なる言語 → $Language に翻訳
         ソースが $Language と同じ → $DocTranslationLanguage に翻訳 *)
      targetLang = If[StringQ[paragraph] && StringTrim[paragraph] =!= "",
        iDocTranslationTargetForText[paragraph],
        iDocTranslationTarget[]];
      (* コンテキスト収集 *)
      directives = iDocCollectDirectives[nb];
      dictionary = iDocCollectDictionary[nb];
      metaContext = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
      prompt = iDocUpdateTranslationPromptFn[currentText, targetLang,
        paragraph, ideaText, metaContext];
      privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["翻訳更新中...", "Updating translation..."]];
      iDocSetJobAnchorCell[nb, cellIdx];
      With[{nb2 = nb, ci = cellIdx, srcPara = paragraph, ss = savedScroll},
        iDocLLMPlain[prompt,
          Function[response,
            If[StringQ[response] && !StringStartsQ[response, "Error"] &&
               !StringStartsQ[response, "[ERROR]"],
              NBAccess`NBInvalidateCellsCache[nb2];
              NBAccess`NBCellSetTaggingRule[nb2, ci,
                $iDocTagTranslation, StringTrim[response]];
              If[srcPara =!= "",
                NBAccess`NBCellSetTaggingRule[nb2, ci,
                  $iDocTagTranslationSrc, srcPara]];
              iDocWriteAndTrack[nb2, ci, StringTrim[response]];
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["翻訳更新完了", "Translation update complete"]],
              (* エラー *)
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["翻訳更新エラー", "Translation update error"]];
              NBAccess`NBSelectCell[nb2, ci]];
            Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
            iDocOneShotAfter[With[{pNb = nb2},
              Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]],
          nb, PrivacyLevel -> privLevel, Fallback -> useFallback]];
      (* 非同期呼び出し直後にセル選択を復元: カーソルジャンプ防止 *)
      NBAccess`NBSelectCell[nb, cellIdx];
      Return[]];

    currentText = NBAccess`NBCellGetText[nb, cellIdx];
    If[!StringQ[currentText] || StringTrim[currentText] === "",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Return[$Failed]];

    storedTranslation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
    storedSrc = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
    (* 翻訳先言語: テキストの言語に基づいて決定
       テキストが $Language と異なる言語 → $Language に翻訳
       テキストが $Language と同じ → $DocTranslationLanguage に翻訳 *)
    targetLang = iDocTranslationTargetForText[currentText];

    (* プロンプト（アイデア）テキストを参照用に取得 *)
    ideaText = If[mode === "paragraph",
      NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate],
      None];
    If[!StringQ[ideaText], ideaText = ""];

    (* 保存済み翻訳がありソースが一致 → 即表示（LLM不要） *)
    If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "" &&
       StringQ[storedSrc] && !iDocTextDiffersQ[currentText, storedSrc],
      (* 普通セルなら翻訳付きモードを設定 *)
      If[!StringQ[mode] || mode === "translated",
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "translated"]];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx,
        $iDocTagTranslationSrc, currentText];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, True];
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocTranslationCellOpts];
      NBAccess`NBInvalidateCellsCache[nb];
      NBAccess`NBCellWriteText[nb, cellIdx, storedTranslation];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagCleanText, storedTranslation];
      NBAccess`NBSelectCell[nb, cellIdx];
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Return[]];

    (* Dictionary/Directives/Context 収集 *)
    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    metaContext = directives <> dictionary <> iDocCollectContext[nb, cellIdx];

    (* プロンプト構築: 既存翻訳の有無で分岐 *)
    promptFn = Which[
      (* 再翻訳: ソースが変わった + 既存翻訳あり → ユーザー修正を踏襲 *)
      StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "",
        With[{prev = storedTranslation, idea = ideaText, tl = targetLang, ctx = metaContext},
          Function[t, iDocReTranslatePromptFn[t, tl, prev, idea, ctx]]],
      (* 初回翻訳: プロンプト参照付き（パラグラフモードの場合） *)
      ideaText =!= "",
        With[{idea = ideaText, tl = targetLang, ctx = metaContext},
          Function[t, iDocTranslateWithContextPromptFn[t, tl, idea, ctx]]],
      (* 初回翻訳: 普通のセル → 言語自動検出 *)
      True,
        With[{pl = iDocOutputLanguage[], al = iDocTranslationTarget[], ctx = metaContext},
          Function[t, iDocTranslateAutoPromptFn[t, pl, al, ctx]]]
    ];

    (* 非同期翻訳。Phase 32f (2026-05-13) 改修: completionFn を
       iDocOneShotAfter 経由遅延実行+ Pause で分散。 *)
    iDocSetJobAnchorCell[nb, cellIdx];
    With[{nb2 = nb, srcText = currentText,
          isPlain = (!StringQ[mode] || mode === "translated"),
          ss = savedScroll},
      iDocTransformPlain[nb, cellIdx,
        promptFn,
        (* completionFn: 遅延実行ラッパー *)
        Function[result,
          With[{r = result},
            iDocOneShotAfter[
              If[AssociationQ[r],
                Module[{ci = r["CellIdx"]},
                  If[isPlain,
                    NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagMode,
                      "translated"]; Pause[0.05]];
                  NBAccess`NBCellSetTaggingRule[nb2, ci,
                    $iDocTagTranslationSrc, srcText]; Pause[0.05];
                  NBAccess`NBCellSetTaggingRule[nb2, ci,
                    $iDocTagTranslation, r["Response"]]; Pause[0.05];
                  NBAccess`NBCellSetTaggingRule[nb2, ci,
                    $iDocTagShowTranslation, True]; Pause[0.05];
                  NBAccess`NBCellSetOptions[nb2, ci,
                    Sequence @@ $iDocTranslationCellOpts]; Pause[0.05];
                  (* 編集追跡: 翻訳結果をクリーンテキストとして記録 *)
                  NBAccess`NBCellSetTaggingRule[nb2, ci,
                    $iDocTagCleanText, r["Response"]]; Pause[0.05];
                  (* セル選択位置を復元 *)
                  NBAccess`NBSelectCell[nb2, ci];
                  Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]]]],
              {0.1}]]],
        Fallback -> useFallback]
    ];
    (* 非同期呼び出し直後にセル選択を復元: カーソルジャンプ防止 *)
    NBAccess`NBSelectCell[nb, cellIdx];
  ];
iDocFindSyncTag[nb_NotebookObject, tag_String] :=
  Module[{nCells, val},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      val = NBAccess`NBCellGetTaggingRule[nb, i, {$iDocTagRoot, "syncTag"}];
      If[val === tag, Return[i, Module]],
    {i, nCells}];
    0
  ];


DocSync[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  Module[{mode, showTrans, currentText, useFallback, ideaText, paragraph,
          translation, targetLang, prompt, context, syncTag,
          dictionary, directives},
    useFallback = TrueQ[OptionValue[Fallback]];
    (* Note/Dictionary/Directive セルは対象外 *)
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    NBAccess`NBInvalidateCellsCache[nb];
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];
    currentText = NBAccess`NBCellGetText[nb, cellIdx];
    If[!StringQ[currentText] || StringTrim[currentText] === "",
      Return[$Failed]];

    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];

    (* セルにタグを付与: Job の進捗セル挿入でインデックスがずれても再発見可能にする *)
    syncTag = "doc-sync-" <> ToString[UnixTime[]] <> "-" <> ToString[RandomInteger[99999]];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, {$iDocTagRoot, "syncTag"}, syncTag];

    Which[
      (* === Case 1: プロンプト表示中 → パラグラフ再生成 (+翻訳連鎖) === *)
      mode === "idea",
        ideaText = currentText;
        paragraph = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
        translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        (* 翻訳先: 既存パラグラフの言語から決定（再生成後も同じ言語のため） *)
        targetLang = If[StringQ[paragraph] && StringTrim[paragraph] =!= "",
          iDocTranslationTargetForText[paragraph],
          iDocTranslationTarget[]];
        Module[{citeCtx = iDocCiteContext[nb, ideaText]},
          prompt = If[StringQ[paragraph] && StringTrim[paragraph] =!= "",
            iDocReExpandPromptFn[ideaText, paragraph, context <> citeCtx],
            iDocExpandPromptFn[ideaText, context <> citeCtx]]];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: パラグラフ生成...", "Syncing: generating paragraph..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, tl = targetLang, fb = useFallback,
              hasTranslation = StringQ[translation] && StringTrim[translation] =!= "",
              oldTranslation = If[StringQ[translation], translation, ""],
              idea = ideaText, stag = syncTag, ctx = context},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx},
              NBAccess`NBInvalidateCellsCache[nb2];
              idx = iDocFindSyncTag[nb2, stag];
              If[idx === 0, idx = origIdx];
              If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                 !StringStartsQ[response, "[ERROR]"],
                Module[{newPara = StringTrim[response]},
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagAlternate, newPara];
                  If[hasTranslation,
                    Quiet[CurrentValue[nb2, WindowStatusArea] =
                      iL["同期中: 翻訳更新...", "Syncing: updating translation..."]];
                    Module[{tPrompt = iDocReTranslatePromptFn[
                        newPara, tl, oldTranslation, idea, ctx]},
                      iDocLLMPlain[tPrompt,
                        Function[tResponse,
                          Module[{idx2},
                          NBAccess`NBInvalidateCellsCache[nb2];
                          idx2 = iDocFindSyncTag[nb2, stag];
                          If[idx2 === 0, idx2 = origIdx];
                          If[StringQ[tResponse] && !StringStartsQ[tResponse, "Error"] &&
                             !StringStartsQ[tResponse, "[ERROR]"],
                            NBAccess`NBCellSetTaggingRule[nb2, idx2,
                              $iDocTagTranslation, StringTrim[tResponse]];
                            NBAccess`NBCellSetTaggingRule[nb2, idx2,
                              $iDocTagTranslationSrc, newPara]];
                          NBAccess`NBCellSetTaggingRule[nb2, idx2,
                            {$iDocTagRoot, "syncTag"}, Inherited];
                          Quiet[CurrentValue[nb2, WindowStatusArea] =
                            iL["同期完了", "Sync complete"]];
                          iDocOneShotAfter[With[{pNb = nb2},
                            Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
                        nb2, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb2, idx],
                        Fallback -> fb]],
                    NBAccess`NBCellSetTaggingRule[nb2, idx,
                      {$iDocTagRoot, "syncTag"}, Inherited];
                    Quiet[CurrentValue[nb2, WindowStatusArea] =
                      iL["同期完了", "Sync complete"]];
                    iDocOneShotAfter[With[{pNb = nb2},
                      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  {$iDocTagRoot, "syncTag"}, Inherited];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["同期エラー", "Sync error"]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]]],
            nb, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb, cellIdx],
            Fallback -> useFallback]],

      (* === Case 2: パラグラフ表示中 → 翻訳を再生成 === *)
      mode === "paragraph",
        paragraph = currentText;
        translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
        If[!StringQ[ideaText], ideaText = ""];
        (* 翻訳先: パラグラフの言語から決定 *)
        targetLang = iDocTranslationTargetForText[paragraph];
        If[!StringQ[translation] || StringTrim[translation] === "",
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            {$iDocTagRoot, "syncTag"}, Inherited];
          MessageDialog[iL[
            "翻訳がありません。先に翻訳ボタンで翻訳を生成してください。",
            "No translation exists. Use the Translate button first."]];
          Return[$Failed]];
        prompt = iDocReTranslatePromptFn[paragraph, targetLang, translation, ideaText, context];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: 翻訳更新...", "Syncing: updating translation..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, srcPara = paragraph, stag = syncTag},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx},
              NBAccess`NBInvalidateCellsCache[nb2];
              idx = iDocFindSyncTag[nb2, stag];
              If[idx === 0, idx = origIdx];
              If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                 !StringStartsQ[response, "[ERROR]"],
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  $iDocTagTranslation, StringTrim[response]];
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  $iDocTagTranslationSrc, srcPara]];
              NBAccess`NBCellSetTaggingRule[nb2, idx,
                {$iDocTagRoot, "syncTag"}, Inherited];
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["同期完了", "Sync complete"]];
              iDocOneShotAfter[With[{pNb = nb2},
                Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb, cellIdx],
            Fallback -> useFallback]],

      (* === Case 3: 翻訳表示中 → パラグラフを逆更新 === *)
      TrueQ[showTrans],
        translation = currentText;
        paragraph = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
        If[!StringQ[paragraph] || StringTrim[paragraph] === "",
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            {$iDocTagRoot, "syncTag"}, Inherited];
          Return[$Failed]];
        ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
        If[!StringQ[ideaText], ideaText = ""];
        prompt = iDocReverseSyncPromptFn[translation, paragraph,
          ideaText, iDocOutputLanguage[], context];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: パラグラフ更新...", "Syncing: updating paragraph..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, m = mode, stag = syncTag},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx},
              NBAccess`NBInvalidateCellsCache[nb2];
              idx = iDocFindSyncTag[nb2, stag];
              If[idx === 0, idx = origIdx];
              If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                 !StringStartsQ[response, "[ERROR]"],
                Module[{newPara = StringTrim[response]},
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslationSrc, newPara]]];
              NBAccess`NBCellSetTaggingRule[nb2, idx,
                {$iDocTagRoot, "syncTag"}, Inherited];
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["同期完了", "Sync complete"]];
              iDocOneShotAfter[With[{pNb = nb2},
                Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb, cellIdx],
            Fallback -> useFallback]],

      (* === それ以外: 同期対象なし === *)
      True,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx,
          {$iDocTagRoot, "syncTag"}, Inherited];
        MessageDialog[iL[
          "このセルには同期可能なコンテンツがありません。",
          "No syncable content in this cell."]]
    ];
  ];

(* ============================================================
   切替後同期: DocToggleView から呼ばれる非同期同期処理

   切替前のセルが編集されていた場合に、切替後のセル内容に応じて
   他のレイヤー（パラグラフ/翻訳/アイデア）を LLM で再生成する。

   呼び出し側は切替前の表示テキスト (editedText) を渡す。
   prevMode, prevShowTrans は切替前のセル状態。
   ============================================================ *)
iDocPostToggleSync[nb_NotebookObject, cellIdx_Integer,
    prevMode_String, prevShowTrans_, editedText_String, useFallback_] :=
  Module[{translation, paragraph, ideaText, targetLang, prompt,
          context, directives, dictionary, syncTag, privLevel,
          savedScroll, useFb},
    useFb = TrueQ[useFallback];
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];

    If[!StringQ[editedText] || StringTrim[editedText] === "",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Return[$Failed]];

    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];

    (* 進捗セル挿入でインデックスがずれても再発見できるようタグを付与 *)
    syncTag = "doc-postsync-" <> ToString[UnixTime[]] <> "-" <>
      ToString[RandomInteger[99999]];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx,
      {$iDocTagRoot, "syncTag"}, syncTag];

    Which[
      (* ==================== Case 1: パラグラフ編集 → 翻訳を更新 ==================== *)
      (* 切替前: mode="paragraph" & showTrans=False (パラグラフ表示中に編集) *)
      prevMode === "paragraph" && !TrueQ[prevShowTrans],
        paragraph = editedText;
        translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        (* ideaText の取得: DocToggleView は切替時に alternate タグを上書きするため、
           切替後のセル状態によって取得先が異なる:
           - 経路1a (paragraph→idea 通常トグル): alternate=編集済paragraph、ideaは表示テキスト
           - 経路1b (paragraph→translation): alternate=旧idea (変更なし) *)
        Module[{curMode, curShow},
          curMode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
          curShow = NBAccess`NBCellGetTaggingRule[nb, cellIdx,
            $iDocTagShowTranslation];
          If[curMode === "idea" && !TrueQ[curShow],
            (* 経路1a *)
            ideaText = NBAccess`NBCellGetText[nb, cellIdx],
            (* 経路1b およびその他 *)
            ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate]]];
        If[!StringQ[ideaText], ideaText = ""];
        If[!StringQ[translation] || StringTrim[translation] === "",
          (* 翻訳なし → 同期不要 *)
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            {$iDocTagRoot, "syncTag"}, Inherited];
          Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
          Return[]];
        targetLang = iDocTranslationTargetForText[paragraph];
        prompt = iDocReTranslatePromptFn[paragraph, targetLang,
          translation, ideaText, context];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: 翻訳更新...", "Syncing: updating translation..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, srcPara = paragraph,
              stag = syncTag, ss = savedScroll, fb = useFb},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx, curMode, curShow},
                NBAccess`NBInvalidateCellsCache[nb2];
                idx = iDocFindSyncTag[nb2, stag];
                If[idx === 0, idx = origIdx];
                If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                   !StringStartsQ[response, "[ERROR]"],
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslation, StringTrim[response]];
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslationSrc, srcPara];
                  (* 切替後が翻訳表示中なら表示も更新 *)
                  curMode = NBAccess`NBCellGetTaggingRule[nb2, idx, $iDocTagMode];
                  curShow = NBAccess`NBCellGetTaggingRule[nb2, idx,
                    $iDocTagShowTranslation];
                  If[TrueQ[curShow] && curMode === "paragraph",
                    iDocWriteAndTrack[nb2, idx, StringTrim[response]]]];
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  {$iDocTagRoot, "syncTag"}, Inherited];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["同期完了", "Sync complete"]];
                Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> privLevel, Fallback -> fb]],

      (* ==================== Case 2: アイデア編集 → パラグラフ再生成 (+連鎖翻訳) ==================== *)
      (* 切替前: mode="idea" & showTrans=False (プロンプト表示中に編集) *)
      prevMode === "idea" && !TrueQ[prevShowTrans],
        ideaText = editedText;
        (* DocToggleView の通常トグルで、alternate タグは編集済みidea(= ideaText) に
           上書きされ、表示テキストが旧paragraphに差し替わる。
           したがって paragraph は切替後の表示テキスト (NBCellGetText) から取得する。 *)
        paragraph = NBAccess`NBCellGetText[nb, cellIdx];
        translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        If[!StringQ[paragraph], paragraph = ""];
        Module[{citeCtx = iDocCiteContext[nb, ideaText]},
          prompt = If[StringTrim[paragraph] =!= "",
            iDocReExpandPromptFn[ideaText, paragraph, context <> citeCtx],
            iDocExpandPromptFn[ideaText, context <> citeCtx]]];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: パラグラフ生成...", "Syncing: generating paragraph..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, idea = ideaText, ctx = context,
              stag = syncTag, fb = useFb, ss = savedScroll,
              hasTranslation = StringQ[translation] && StringTrim[translation] =!= "",
              oldTranslation = If[StringQ[translation], translation, ""]},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx, newPara, curMode, curShow},
                NBAccess`NBInvalidateCellsCache[nb2];
                idx = iDocFindSyncTag[nb2, stag];
                If[idx === 0, idx = origIdx];
                If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                   !StringStartsQ[response, "[ERROR]"],
                  newPara = StringTrim[response];
                  (* 切替後の状態に応じて保存先を判定:
                     - mode="idea": alternate=paragraph なので newPara を保存
                     - mode="paragraph": alternate=idea なので alternate には触らず
                       表示テキストを newPara に更新 *)
                  curMode = NBAccess`NBCellGetTaggingRule[nb2, idx, $iDocTagMode];
                  curShow = NBAccess`NBCellGetTaggingRule[nb2, idx,
                    $iDocTagShowTranslation];
                  Which[
                    curMode === "idea" && !TrueQ[curShow],
                      NBAccess`NBCellSetTaggingRule[nb2, idx,
                        $iDocTagAlternate, newPara],
                    curMode === "paragraph" && !TrueQ[curShow],
                      iDocWriteAndTrack[nb2, idx, newPara],
                    curMode === "paragraph" && TrueQ[curShow],
                      (* 翻訳表示中: translationSrcを更新、表示は翻訳のまま *)
                      NBAccess`NBCellSetTaggingRule[nb2, idx,
                        $iDocTagTranslationSrc, newPara]
                  ];
                  If[hasTranslation,
                    (* 翻訳を連鎖更新 *)
                    Quiet[CurrentValue[nb2, WindowStatusArea] =
                      iL["同期中: 翻訳更新...", "Syncing: updating translation..."]];
                    Module[{tl = iDocTranslationTargetForText[newPara], tPrompt},
                      tPrompt = iDocReTranslatePromptFn[
                        newPara, tl, oldTranslation, idea, ctx];
                      iDocLLMPlain[tPrompt,
                        Function[tResponse,
                          Module[{idx2, cMode, cShow},
                            NBAccess`NBInvalidateCellsCache[nb2];
                            idx2 = iDocFindSyncTag[nb2, stag];
                            If[idx2 === 0, idx2 = origIdx];
                            If[StringQ[tResponse] && !StringStartsQ[tResponse, "Error"] &&
                               !StringStartsQ[tResponse, "[ERROR]"],
                              NBAccess`NBCellSetTaggingRule[nb2, idx2,
                                $iDocTagTranslation, StringTrim[tResponse]];
                              NBAccess`NBCellSetTaggingRule[nb2, idx2,
                                $iDocTagTranslationSrc, newPara];
                              cMode = NBAccess`NBCellGetTaggingRule[nb2, idx2, $iDocTagMode];
                              cShow = NBAccess`NBCellGetTaggingRule[nb2, idx2,
                                $iDocTagShowTranslation];
                              If[TrueQ[cShow] && cMode === "paragraph",
                                iDocWriteAndTrack[nb2, idx2, StringTrim[tResponse]]]];
                            NBAccess`NBCellSetTaggingRule[nb2, idx2,
                              {$iDocTagRoot, "syncTag"}, Inherited];
                            Quiet[CurrentValue[nb2, WindowStatusArea] =
                              iL["同期完了", "Sync complete"]];
                            Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                            iDocOneShotAfter[With[{pNb = nb2},
                              Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
                        nb2, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb2, idx],
                        Fallback -> fb]],
                    (* 翻訳なし → 完了 *)
                    NBAccess`NBCellSetTaggingRule[nb2, idx,
                      {$iDocTagRoot, "syncTag"}, Inherited];
                    Quiet[CurrentValue[nb2, WindowStatusArea] =
                      iL["同期完了", "Sync complete"]];
                    Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                    iDocOneShotAfter[With[{pNb = nb2},
                      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]],
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    {$iDocTagRoot, "syncTag"}, Inherited];
                  Quiet[CurrentValue[nb2, WindowStatusArea] =
                    iL["同期エラー", "Sync error"]];
                  Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                  iDocOneShotAfter[With[{pNb = nb2},
                    Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]]],
            nb, PrivacyLevel -> privLevel, Fallback -> fb]],

      (* ==================== Case 3: 翻訳表示中に編集 → 元パラグラフ逆更新 ==================== *)
      (* 切替前: showTrans=True (翻訳表示中に編集)
         mode は "paragraph"(paragraph⇄translation切替) または "translated"(translatedセル) *)
      TrueQ[prevShowTrans],
        translation = editedText;
        paragraph = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslationSrc];
        ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
        If[!StringQ[paragraph] || StringTrim[paragraph] === "",
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            {$iDocTagRoot, "syncTag"}, Inherited];
          Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
          Return[]];
        If[!StringQ[ideaText], ideaText = ""];
        (* 編集済み翻訳は DocToggleView 側で translation タグに保存済み。
           ここでは元パラグラフ(translationSrc)を逆更新する *)
        prompt = iDocReverseSyncPromptFn[translation, paragraph,
          ideaText, iDocOutputLanguage[], context];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: パラグラフ更新...", "Syncing: updating paragraph..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, stag = syncTag, ss = savedScroll,
              fb = useFb},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx, newPara, curMode, curShow},
                NBAccess`NBInvalidateCellsCache[nb2];
                idx = iDocFindSyncTag[nb2, stag];
                If[idx === 0, idx = origIdx];
                If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                   !StringStartsQ[response, "[ERROR]"],
                  newPara = StringTrim[response];
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslationSrc, newPara];
                  curMode = NBAccess`NBCellGetTaggingRule[nb2, idx, $iDocTagMode];
                  curShow = NBAccess`NBCellGetTaggingRule[nb2, idx,
                    $iDocTagShowTranslation];
                  (* 切替後の状態に応じた反映:
                     - paragraph/translated で元テキスト表示中 → 表示を新paragraphに
                     - idea 表示中 (翻訳→アイデア経路の切替で mode=idea になった場合):
                       DocToggleView L836-L843 が alternate = translationSrc を設定して
                       あるので、alternate も新paragraphで同期する *)
                  Which[
                    curMode === "paragraph" && !TrueQ[curShow],
                      iDocWriteAndTrack[nb2, idx, newPara],
                    curMode === "translated" && !TrueQ[curShow],
                      iDocWriteAndTrack[nb2, idx, newPara],
                    curMode === "idea" && !TrueQ[curShow],
                      NBAccess`NBCellSetTaggingRule[nb2, idx,
                        $iDocTagAlternate, newPara]
                  ]];
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  {$iDocTagRoot, "syncTag"}, Inherited];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["同期完了", "Sync complete"]];
                Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> privLevel, Fallback -> fb]],

      (* ==================== Case 4: translated セル元テキスト編集 → 翻訳更新 ==================== *)
      (* 切替前: mode="translated" & showTrans=False (元テキスト表示中に編集) *)
      prevMode === "translated" && !TrueQ[prevShowTrans],
        paragraph = editedText;
        translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
        If[!StringQ[translation] || StringTrim[translation] === "",
          NBAccess`NBCellSetTaggingRule[nb, cellIdx,
            {$iDocTagRoot, "syncTag"}, Inherited];
          Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
          Return[]];
        targetLang = iDocTranslationTargetForText[paragraph];
        prompt = iDocReTranslatePromptFn[paragraph, targetLang,
          translation, "", context];
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["同期中: 翻訳更新...", "Syncing: updating translation..."]];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, origIdx = cellIdx, srcPara = paragraph,
              stag = syncTag, ss = savedScroll, fb = useFb},
          iDocLLMPlain[prompt,
            Function[response,
              Module[{idx, curMode, curShow},
                NBAccess`NBInvalidateCellsCache[nb2];
                idx = iDocFindSyncTag[nb2, stag];
                If[idx === 0, idx = origIdx];
                If[StringQ[response] && !StringStartsQ[response, "Error"] &&
                   !StringStartsQ[response, "[ERROR]"],
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslation, StringTrim[response]];
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagTranslationSrc, srcPara];
                  curMode = NBAccess`NBCellGetTaggingRule[nb2, idx, $iDocTagMode];
                  curShow = NBAccess`NBCellGetTaggingRule[nb2, idx,
                    $iDocTagShowTranslation];
                  If[curMode === "translated" && TrueQ[curShow],
                    iDocWriteAndTrack[nb2, idx, StringTrim[response]]]];
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  {$iDocTagRoot, "syncTag"}, Inherited];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["同期完了", "Sync complete"]];
                Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> privLevel, Fallback -> fb]],

      (* その他: 同期対象なし *)
      True,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx,
          {$iDocTagRoot, "syncTag"}, Inherited];
        Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]]
    ];
  ];

(* ============================================================
   一括表示切替
   展開済みセル（idea/paragraph/translated モード）の表示を一括で切り替える。
   ============================================================ *)

iDocShowAllAs[targetView_String] :=
  Module[{nb = iDocUserNotebook[], nCells, mode, showTrans, alternate,
          storedTranslation, transSrc, currentText, count = 0,
          (* 2パス: まず変更計画を収集し、次に一括適用する。
             1パスでは NBCellWriteText と NBCellGetText の交互実行で
             キャッシュ不整合が発生しセルが破損する。 *)
          plan = {}},
    If[Head[nb] =!= NotebookObject, Return[]];
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];

    (* === Pass 1: 変更計画の収集 === *)
    Do[
      NBAccess`NBInvalidateCellsCache[nb];
      mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode];
      showTrans = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagShowTranslation];
      If[StringQ[mode],
        Which[
          (* === 全プロンプト === *)
          targetView === "idea" && mode === "paragraph" && !TrueQ[showTrans],
            alternate = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagAlternate];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[alternate] && StringTrim[alternate] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "para->idea",
                "writeText" -> alternate,
                "storeAlt" -> If[StringQ[currentText], currentText, ""]|>]],

          targetView === "idea" && TrueQ[showTrans] && mode === "paragraph",
            transSrc = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslationSrc];
            alternate = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagAlternate];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[transSrc] && StringQ[alternate] &&
               StringTrim[alternate] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "trans->idea",
                "writeText" -> alternate, "storeAlt" -> transSrc,
                "saveTrans" -> currentText|>]],

          (* === 全パラグラフ === *)
          targetView === "paragraph" && mode === "idea",
            alternate = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagAlternate];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[alternate] && StringTrim[alternate] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "idea->para",
                "writeText" -> alternate,
                "storeAlt" -> If[StringQ[currentText], currentText, ""]|>]],

          targetView === "paragraph" && TrueQ[showTrans] && mode === "paragraph",
            transSrc = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslationSrc];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[transSrc] && StringTrim[transSrc] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "trans->para",
                "writeText" -> transSrc, "saveTrans" -> currentText|>]],

          (* === 全翻訳 === *)
          targetView === "translation" && !TrueQ[showTrans] && mode === "idea",
            (* idea → translation: まず paragraph に戻してから翻訳表示 *)
            storedTranslation = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslation];
            alternate = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagAlternate];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "" &&
               StringQ[alternate] && StringTrim[alternate] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "idea->trans",
                "writeText" -> storedTranslation,
                "storeAlt" -> If[StringQ[currentText], currentText, ""],
                "paragraph" -> alternate|>]],

          targetView === "translation" && !TrueQ[showTrans] && mode =!= "idea",
            storedTranslation = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslation];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "show-trans",
                "writeText" -> storedTranslation,
                "saveTransSrc" -> If[StringQ[currentText], currentText, ""]|>]]
        ]];
      (* translated モードの図の翻訳セル: Compress 内容の切替 (テキスト経路は通さない) *)
      If[mode === "translated" && iDocFigureTranslationCellQ[nb, i],
        Which[
          targetView === "translation" && !TrueQ[showTrans],
            AppendTo[plan, <|"idx" -> i, "action" -> "fig-trans-show"|>],
          (targetView === "idea" || targetView === "paragraph") && TrueQ[showTrans],
            AppendTo[plan, <|"idx" -> i, "action" -> "fig-trans-revert"|>]]];
      (* translated モード *)
      If[mode === "translated" && !iDocFigureTranslationCellQ[nb, i],
        Which[
          targetView === "translation" && !TrueQ[showTrans],
            storedTranslation = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslation];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[storedTranslation] && StringTrim[storedTranslation] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "translated-show",
                "writeText" -> storedTranslation,
                "saveTransSrc" -> If[StringQ[currentText], currentText, ""]|>]],
          (targetView === "idea" || targetView === "paragraph") && TrueQ[showTrans],
            transSrc = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslationSrc];
            currentText = NBAccess`NBCellGetText[nb, i];
            If[StringQ[transSrc] && StringTrim[transSrc] =!= "",
              AppendTo[plan, <|"idx" -> i, "action" -> "translated-revert",
                "writeText" -> transSrc, "saveTrans" -> currentText|>]]
        ]],
    {i, nCells}];

    (* === Pass 2: 一括適用 === *)
    Do[
      Module[{idx = p["idx"], act = p["action"]},
        NBAccess`NBInvalidateCellsCache[nb];
        Which[
          act === "para->idea",
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, p["storeAlt"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, "idea"];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocIdeaCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "trans->idea",
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslation, p["saveTrans"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, False];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, p["storeAlt"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, "idea"];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocIdeaCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "idea->para",
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, p["storeAlt"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, "paragraph"];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocParagraphCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "trans->para",
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslation, p["saveTrans"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, False];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocParagraphCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "show-trans",
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslationSrc, p["saveTransSrc"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, True];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocTranslationCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "idea->trans",
            (* idea → paragraph → translation を一括で実行 *)
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, p["storeAlt"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, "paragraph"];
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslationSrc, p["paragraph"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, True];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocTranslationCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "fig-trans-show",
            iDocToggleFigureTranslation[nb, idx, False],

          act === "fig-trans-revert",
            iDocToggleFigureTranslation[nb, idx, True],

          act === "translated-show",
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslationSrc, p["saveTransSrc"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, True];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocTranslationCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]],

          act === "translated-revert",
            NBAccess`NBCellSetTaggingRule[nb, idx,
              $iDocTagTranslation, p["saveTrans"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, False];
            NBAccess`NBCellSetOptions[nb, idx, Sequence @@ $iDocTranslatedCellOpts];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellWriteText[nb, idx, p["writeText"]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, p["writeText"]]
        ];
        count++],
    {p, plan}];

    If[count > 0,
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL[ToString[count] <> " セルを切り替えました。",
           ToString[count] <> " cells switched."]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]];
  ];

(* ============================================================
   全翻訳: 未翻訳セルを翻訳してから全セルを翻訳表示に切り替える
   ============================================================ *)

iDocTranslateAllAndShow[] :=
  Module[{nb = iDocUserNotebook[], nCells, needTranslation = {},
          mode, showTrans, storedTranslation, text, fb},
    If[Head[nb] =!= NotebookObject, Return[]];
    fb = ClaudeCode`GetPaletteFallback[];
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];

    (* 翻訳が必要なセルを収集:
       - paragraph モードで翻訳なし
       - translated モードで翻訳なし
       - idea モードはスキップ（パラグラフに展開してから翻訳）
       - メタセルはスキップ *)
    Do[
      If[!iDocIsMetaCell[nb, i] &&
         !TrueQ[NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagExcludeExport]],
        mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode];
        showTrans = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagShowTranslation];
        storedTranslation = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagTranslation];
        text = NBAccess`NBCellGetText[nb, i];
        (* 画像セルはスキップ *)
        If[NBAccess`NBCellHasImage[NBAccess`NBCellRead[nb, i]], Continue[]];
        (* 翻訳が必要: documentation モードを持つセル + 翻訳なし + テキストあり *)
        If[StringQ[mode] && mode =!= "idea" &&
           (!StringQ[storedTranslation] || StringTrim[storedTranslation] === "") &&
           !TrueQ[showTrans] &&
           StringQ[text] && StringLength[text] > 10,
          AppendTo[needTranslation, i]]],
    {i, nCells}];

    If[Length[needTranslation] === 0,
      (* 全セル翻訳済み → 即座に翻訳表示に切り替え *)
      iDocShowAllAs["translation"];
      Return[]];

    (* 未翻訳セルを非同期チェーンで翻訳し、完了後に全翻訳表示 *)
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["全翻訳中: 0/" <> ToString[Length[needTranslation]],
         "Translating all: 0/" <> ToString[Length[needTranslation]]]];
    iDocTranslateAllChain[nb, needTranslation, 1, fb,
      Length[needTranslation]]
  ];

(* 非同期チェーン: 1セルずつ翻訳し、完了後に全翻訳表示 *)
iDocTranslateAllChain[nb_, idxs_, pos_, fb_, total_] :=
  If[pos > Length[idxs],
    (* 全翻訳完了 → 全セルを翻訳表示に切り替え *)
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[total] <> " セルの翻訳完了。表示を切替中...",
         ToString[total] <> " cells translated. Switching view..."]];
    iDocOneShotAfter[
      (NBAccess`NBInvalidateCellsCache[nb];
       iDocShowAllAs["translation"];
       Quiet[CurrentValue[nb, WindowStatusArea] =
         iL["全翻訳表示完了", "All translations displayed"]];
       iDocOneShotAfter[With[{pNb = nb},
         Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]),
      {1}],
    Module[{cellIdx = idxs[[pos]], mode},
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["全翻訳中: ", "Translating all: "] <>
          ToString[pos] <> "/" <> ToString[total]];
      mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
      If[mode === "idea" || iDocIsMetaCell[nb, cellIdx],
        (* スキップ *)
        iDocTranslateAllChain[nb, idxs, pos + 1, fb, total],
        (* 翻訳実行 *)
        DocTranslate[nb, cellIdx, Fallback -> fb];
        (* DocTranslate は非同期なので、遅延で次へ進む *)
        iDocOneShotAfter[
          With[{pNb = nb, is = idxs, p = pos, f = fb, t = total},
            iDocTranslateAllChain[pNb, is, p + 1, f, t]], {2}]]]
  ];

(* ============================================================
   一括同期: 指示/辞書の変更を全セルに反映
   ----------------------------------------------------------------
   ノートブック内の全ての paragraph/idea セルを、現在の指示 (Directive)
   ・辞書 (Dictionary)・コンテキストに従って再生成する。
   非同期チェーン処理で、フロントエンドをブロックしない。
   ユーザーは実行中に編集や切替を行ってもよい。
   ============================================================ *)

(* 対象セル収集: mode=paragraph|idea のセル（メタセルと除外セルはスキップ） *)
iDocCollectSyncTargets[nb_NotebookObject] :=
  Module[{nCells, targets = {}, mode},
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[!iDocIsMetaCell[nb, i] &&
         !TrueQ[NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagExcludeExport]],
        mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode];
        If[StringQ[mode] && (mode === "paragraph" || mode === "idea"),
          AppendTo[targets, i]]],
      {i, nCells}];
    targets
  ];

(* 1セルの再同期をコールバックチェーン方式で実行する。
   LLM 応答が返ったコールバック内で onDone[] を呼んで次セルの処理に進む。
   これにより「前セルの LLM 完了を待たずに次セル開始」という競合を回避し、
   RunScheduledTask 系の遅延評価に依存しない確実な逐次実行を実現する。 *)
iDocSyncOneCellAsync[nb_NotebookObject, cellIdx_Integer, fb_, onDone_] :=
  Module[{mode, showTrans, currentParagraph, ideaText, translation,
          context, directives, dictionary, prompt, syncTag, privLevel, hasText},
    NBAccess`NBInvalidateCellsCache[nb];
    (* 対象外セルは即座に次へ *)
    If[cellIdx < 1 || cellIdx > NBAccess`NBCellCount[nb] ||
       iDocIsMetaCell[nb, cellIdx],
      onDone[]; Return[]];
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];
    If[!StringQ[mode] || (mode =!= "paragraph" && mode =!= "idea"),
      onDone[]; Return[]];
    (* 翻訳表示中はここで対象外（DocSyncAll 側で事前に paragraph 表示に切替済みのはず） *)
    If[TrueQ[showTrans], onDone[]; Return[]];

    (* paragraph / idea 両ケースで両方のテキストを取得 *)
    If[mode === "paragraph",
      currentParagraph = NBAccess`NBCellGetText[nb, cellIdx];
      ideaText = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate],
      (* mode === "idea" *)
      ideaText = NBAccess`NBCellGetText[nb, cellIdx];
      currentParagraph = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate]];
    If[!StringQ[currentParagraph], currentParagraph = ""];
    If[!StringQ[ideaText], ideaText = ""];
    translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
    If[!StringQ[translation], translation = ""];

    hasText = StringTrim[currentParagraph] =!= "" || StringTrim[ideaText] =!= "";
    If[!hasText, onDone[]; Return[]];

    (* コンテキスト収集 *)
    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];

    (* セルが動いてもインデックスを追跡できるよう syncTag 付与 *)
    syncTag = "doc-syncall-" <> ToString[UnixTime[]] <> "-" <>
      ToString[RandomInteger[99999]];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx,
      {$iDocTagRoot, "syncTag"}, syncTag];

    (* paragraph 更新プロンプト: 既存段落があればインプレース更新、無ければ新規展開 *)
    Module[{citeCtx = iDocCiteContext[nb, ideaText]},
      prompt = Which[
        StringTrim[currentParagraph] =!= "" && StringTrim[ideaText] =!= "",
          iDocUpdateParagraphPromptFn[ideaText, currentParagraph,
            context <> citeCtx],
        StringTrim[ideaText] =!= "",
          iDocExpandPromptFn[ideaText, context <> citeCtx],
        True, (* paragraph のみ、プロンプトなし: 既存段落を Directives に沿って更新 *)
          iDocUpdateParagraphPromptFn["", currentParagraph, context]]];

    iDocSetJobAnchorCell[nb, cellIdx];
    With[{nb2 = nb, origIdx = cellIdx, idea = ideaText, ctx = context,
          stag = syncTag, fbb = fb, doneFn = onDone,
          hasTranslation = StringTrim[translation] =!= "",
          oldTranslation = translation,
          pvl = privLevel},
      iDocLLMPlain[prompt,
        Function[response,
          Module[{idx, newPara, curMode, curShow},
            NBAccess`NBInvalidateCellsCache[nb2];
            idx = iDocFindSyncTag[nb2, stag];
            If[idx === 0, idx = origIdx];
            If[StringQ[response] && !StringStartsQ[response, "Error"] &&
               !StringStartsQ[response, "[ERROR]"],
              newPara = StringTrim[response];
              curMode = NBAccess`NBCellGetTaggingRule[nb2, idx, $iDocTagMode];
              curShow = NBAccess`NBCellGetTaggingRule[nb2, idx,
                $iDocTagShowTranslation];
              (* 現在のモードに応じた保存先 *)
              Which[
                curMode === "paragraph" && !TrueQ[curShow],
                  iDocWriteAndTrack[nb2, idx, newPara],
                curMode === "idea" && !TrueQ[curShow],
                  NBAccess`NBCellSetTaggingRule[nb2, idx,
                    $iDocTagAlternate, newPara]];
              (* 翻訳元として paragraph を保存 *)
              NBAccess`NBCellSetTaggingRule[nb2, idx,
                $iDocTagTranslationSrc, newPara];
              If[hasTranslation,
                (* 翻訳連鎖更新 *)
                Module[{tl = iDocTranslationTargetForText[newPara], tPrompt},
                  tPrompt = iDocReTranslatePromptFn[newPara, tl,
                    oldTranslation, idea, ctx];
                  iDocLLMPlain[tPrompt,
                    Function[tResponse,
                      Module[{idx2, cMode, cShow},
                        NBAccess`NBInvalidateCellsCache[nb2];
                        idx2 = iDocFindSyncTag[nb2, stag];
                        If[idx2 === 0, idx2 = origIdx];
                        If[StringQ[tResponse] && !StringStartsQ[tResponse, "Error"] &&
                           !StringStartsQ[tResponse, "[ERROR]"],
                          NBAccess`NBCellSetTaggingRule[nb2, idx2,
                            $iDocTagTranslation, StringTrim[tResponse]];
                          cMode = NBAccess`NBCellGetTaggingRule[nb2, idx2, $iDocTagMode];
                          cShow = NBAccess`NBCellGetTaggingRule[nb2, idx2,
                            $iDocTagShowTranslation];
                          If[TrueQ[cShow] && cMode === "paragraph",
                            iDocWriteAndTrack[nb2, idx2, StringTrim[tResponse]]]];
                        NBAccess`NBCellSetTaggingRule[nb2, idx2,
                          {$iDocTagRoot, "syncTag"}, Inherited];
                        (* 翻訳完了 → 次セルへ *)
                        doneFn[]]],
                    nb2, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb2, idx],
                    Fallback -> fbb]],
                (* 翻訳なし: 直接完了 → 次セルへ *)
                NBAccess`NBCellSetTaggingRule[nb2, idx,
                  {$iDocTagRoot, "syncTag"}, Inherited];
                doneFn[]],
              (* paragraph 更新エラー → タグ解除して次セルへ *)
              NBAccess`NBCellSetTaggingRule[nb2, idx,
                {$iDocTagRoot, "syncTag"}, Inherited];
              doneFn[]]]],
        nb, PrivacyLevel -> pvl, Fallback -> fbb]];
  ];

(* コールバックチェーン方式: LLM 応答完了時に次セルを呼ぶ。
   前セルの LLM 完了を確実に待ち、RunScheduledTask 系の遅延評価に依存しない。
   非同期 LLM 呼び出し自体はノンブロッキングなので、フロントエンドも止まらない。 *)
iDocSyncAllChain[nb_, idxs_, pos_, fb_, total_] :=
  If[pos > Length[idxs],
    (* 全完了 *)
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[total] <> " セルの一括同期完了。",
         ToString[total] <> " cell(s) synced."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {5}],
    Module[{cellIdx = idxs[[pos]]},
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["一括同期中: ", "Syncing all: "] <>
          ToString[pos] <> "/" <> ToString[total]];
      iDocSyncOneCellAsync[nb, cellIdx, fb,
        Function[iDocSyncAllChain[nb, idxs, pos + 1, fb, total]]]]
  ];

(* 公開API: 一括同期を開始 *)
DocSyncAll[nb_NotebookObject, opts:OptionsPattern[]] :=
  Module[{useFb, idxs, answer, switchAnswer, hasShowTrans, nShowTrans,
          instrTime, nSkipped, allIdxs, skipReason},
    useFb = TrueQ[OptionValue[Fallback]];
    NBAccess`NBInvalidateCellsCache[nb];

    allIdxs = iDocCollectSyncTargets[nb];
    If[Length[allIdxs] === 0,
      MessageDialog[iL[
        "一括同期できるセルがありません。\n" <>
          "先にセルを展開（プロンプト→パラグラフ）してください。",
        "No cells available for sync-all.\n" <>
          "Expand cells first (idea → paragraph)."]];
      Return[]];

    (* 指示系セル (Directive / Dictionary) の最終変更時刻を取得。
       対象セルのうちこの時刻以降に編集されたものは「既に最新」としてスキップする。 *)
    instrTime = iDocInstructionsLastModified[nb];
    (* instrTime が 0 → 指示セルがない or タイムスタンプ取得不可 → 全件対象 *)
    idxs = If[instrTime > 0,
      Select[allIdxs,
        iDocCellLastModified[nb, #] <= instrTime &],
      allIdxs];
    nSkipped = Length[allIdxs] - Length[idxs];

    If[Length[idxs] === 0,
      MessageDialog[iL[
        ToString[Length[allIdxs]] <> " 個のセルは全て、指示/辞書の最終更新より" <>
          "後に編集されています。\n一括同期する必要のあるセルはありません。",
        "All " <> ToString[Length[allIdxs]] <> " cells have been edited after " <>
          "the latest directive/dictionary update.\nNothing to sync."]];
      Return[]];

    (* 翻訳表示中セルの確認 *)
    hasShowTrans = AnyTrue[idxs,
      TrueQ[NBAccess`NBCellGetTaggingRule[nb, #, $iDocTagShowTranslation]] &];
    nShowTrans = Length[Select[idxs,
      TrueQ[NBAccess`NBCellGetTaggingRule[nb, #, $iDocTagShowTranslation]] &]];

    (* スキップ情報の説明文 *)
    skipReason = If[nSkipped > 0,
      iL[
        "\n高速化: " <> ToString[nSkipped] <> " 個のセルは、指示/辞書の最終更新より" <>
          "後に編集されているためスキップします。\n",
        "\nSpeedup: " <> ToString[nSkipped] <> " cells are skipped because they were " <>
          "edited after the latest directive/dictionary update.\n"],
      ""];

    (* 確認ダイアログ: 件数・コスト・時間・翻訳表示中の注意を表示 *)
    answer = ChoiceDialog[
      Column[{
        Style[iL["一括同期", "Sync All"], Bold, 14],
        Spacer[5],
        iL[
          ToString[Length[idxs]] <> " 個のセル (paragraph/idea モード) を、\n" <>
          "現在の指示・辞書・コンテキストに従って再生成します。" <>
          If[nSkipped > 0,
            " (全 " <> ToString[Length[allIdxs]] <> " セル中)",
            ""] <> "\n\n" <>
          "・各セルで LLM を呼び出すため、時間と API コストがかかります。\n" <>
          "・翻訳があるセルでは、翻訳も連鎖的に更新されます。\n" <>
          "・処理は非同期で進みます。実行中にノートブックを編集・操作可能です。\n" <>
          "・既存のパラグラフ/翻訳は上書きされます(元に戻せません)。\n" <>
          skipReason <>
          If[hasShowTrans,
            "\n注意: " <> ToString[nShowTrans] <>
              " 個のセルが翻訳表示中です。\n" <>
              "これらは実行前にパラグラフ表示に統一されます。\n",
            ""] <>
          "\n実行しますか?",
          ToString[Length[idxs]] <>
          " cells (paragraph/idea) will be re-generated using the current\n" <>
          "directives, dictionary, and context." <>
          If[nSkipped > 0,
            " (out of " <> ToString[Length[allIdxs]] <> " total)",
            ""] <> "\n\n" <>
          "- This calls the LLM for each cell (time and API cost).\n" <>
          "- Translations (if any) will be chain-updated.\n" <>
          "- Runs asynchronously; you can keep editing during the run.\n" <>
          "- Existing paragraphs/translations will be overwritten (irreversible).\n" <>
          skipReason <>
          If[hasShowTrans,
            "\nNote: " <> ToString[nShowTrans] <>
              " cells are currently showing translations.\n" <>
              "They will be switched to paragraph view before sync.\n",
            ""] <>
          "\nProceed?"
        ]
      }],
      {iL["実行", "Run"] -> True, iL["キャンセル", "Cancel"] -> False}];
    If[answer =!= True, Return[]];

    (* 翻訳表示中セルは paragraph 表示に切り替える（DocExpandIdea の誤動作防止） *)
    If[hasShowTrans,
      iDocShowAllAs["paragraph"];
      NBAccess`NBInvalidateCellsCache[nb];
      (* 表示切替後に対象セルを再収集してから、再度タイムスタンプフィルタを適用 *)
      allIdxs = iDocCollectSyncTargets[nb];
      idxs = If[instrTime > 0,
        Select[allIdxs, iDocCellLastModified[nb, #] <= instrTime &],
        allIdxs]];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["一括同期を開始: 0/" <> ToString[Length[idxs]],
         "Starting sync all: 0/" <> ToString[Length[idxs]]]];
    (* チェーン開始: iDocSyncAllChain 内で 1 セル目の LLM 呼び出しを開始するが、
       LLM 呼び出し自体が非同期なので、この関数は即座にユーザーへ制御を返す。
       以降は各セルの LLM 応答コールバックから次セル処理が連鎖する。 *)
    iDocSyncAllChain[nb, idxs, 1, useFb, Length[idxs]];
  ];

(* パレットボタンアクション *)
iDocSyncAllAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject, Return[]];
    DocSyncAll[nb, Fallback -> ClaudeCode`GetPaletteFallback[]]
  ];

(* ============================================================
   パレットボタンアクション
   ============================================================ *)

SetAttributes[iDocButton, HoldRest];
iDocButton[label_String, color_, action_] :=
  Button[
    Style[label, Bold, 9, White],
    CompoundExpression[action,
      With[{inb = InputNotebook[]},
        If[Head[inb] === NotebookObject,
          SetSelectedNotebook[inb]]]],
    Appearance -> "Frameless",
    Background -> color,
    ImageSize -> {100, 18},
    FrameMargins -> {{4, 4}, {1, 1}},
    (* Phase 32h (2026-05-13): Method -> "Queued" に戻す。
       Preemptive はメインカーネル評価を中断するが、その内部で
       フロントエンドへの同期呼び出し (Notebooks[], CurrentValue 等) が
       並行する共有 polling tick とぶつかってフリーズする傾向があった。
       Queued なら test_phase32 評価の自然な隙間 (LLM 応答待ち等) で
       アクションが走る。 *)
    Method -> "Queued"
  ];

(* 2列配置用: 幅48のボタンを横に2つ並べる *)
SetAttributes[iDocButton2, HoldRest];
iDocButton2[label_String, color_, action_] :=
  Button[
    Style[label, Bold, 7, White],
    CompoundExpression[action,
      With[{inb = InputNotebook[]},
        If[Head[inb] === NotebookObject,
          SetSelectedNotebook[inb]]]],
    Appearance -> "Frameless",
    Background -> color,
    ImageSize -> {49, 18},
    FrameMargins -> {{1, 1}, {1, 1}},
    Method -> "Queued"
  ];

iDocButtonRow[b1_, b2_] :=
  Grid[{{b1, b2}}, Spacings -> 0.1, ItemSize -> {Automatic, Automatic}];

(* ============================================================
   Phase 32g (2026-05-13): Preemptive エントリ + 遅延実行
   ============================================================
   設計:
   1. Button[..., Method -> "Preemptive"] でアクションがメインカーネル
      評価を割り込んで即座に走る。
   2. しかし Preemptive 中のフロントエンド呼び出し (Notebooks[], 
      InputNotebook[], CurrentValue[..., WindowClickSelect] 等) は、
      フロントエンドが test_phase32 等の書き込みで忙しいとき詰まる。
   3. そこで Preemptive エントリでは「UI 優先モード ON」だけ即座に
      行い、実処理は iDocOneShotAfter で 0.1秒後の共有 tick に
      遅延する。共有 tick は ScheduledTask 内で動き、メインカーネル
      評価の隙間に挿入されるので、フロントエンドへの問い合わせが
      ブロックを起こしにくい。
   4. UI 優先モードにより ClaudeRuntime async polling は抑制されるため、
      共有 tick の負荷が下がり documentation 処理が優先される。
   ============================================================ *)

SetAttributes[iDocEntryDeferred, HoldFirst];
iDocEntryDeferred[body_] :=
  Module[{},
    iDocBeginUIActivity[30];
    iDocOneShotAfter[iDocWithoutRuntime[body], {0.1}]
  ];

iDocExpandSelected[] :=
  iDocEntryDeferred[iDocExpandSelectedImpl[]];

iDocExpandSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[Length[cellIdxs] === 1,
      DocExpandIdea[nb, First[cellIdxs], Fallback -> ClaudeCode`GetPaletteFallback[]];
      NBAccess`NBSelectCell[nb, First[cellIdxs]],
      iDocExpandSelectedChain[nb, cellIdxs, 1, ClaudeCode`GetPaletteFallback[]]]
  ];

iDocExpandSelectedChain[nb_, idxs_, pos_, fb_] :=
  If[pos > Length[idxs],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[Length[idxs]] <> " セルを展開しました。",
         ToString[Length[idxs]] <> " cells expanded."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["展開中: ", "Expanding: "] <> ToString[pos] <> "/" <> ToString[Length[idxs]]];
    Module[{cellIdx = idxs[[pos]]},
      If[iDocIsMetaCell[nb, cellIdx],
        (* Note/Dictionary/Directive セルはスキップ *)
        iDocExpandSelectedChain[nb, idxs, pos + 1, fb],
        (* 展開: completionFn 内で次へ進む。
           DocExpandIdea は内部で NBCellTransformWithLLM を使い、
           completionFn でメタデータを設定する。ここでは追加の完了処理として
           チェーンの次ステップを呼ぶ。 *)
        DocExpandIdea[nb, cellIdx, Fallback -> fb];
        (* DocExpandIdea は非同期なので即座に次へ進めない。
           代わりに iDocOneShotAfter で遅延実行して次のセルへ。 *)
        iDocOneShotAfter[
          With[{pNb = nb, is = idxs, p = pos, f = fb},
            iDocExpandSelectedChain[pNb, is, p + 1, f]], {2}]]]
  ];

iDocToggleSelected[] :=
  iDocEntryDeferred[iDocToggleSelectedImpl[]];

iDocToggleSelectedImpl[] :=
  Module[{nb, cellIdx},
    {nb, cellIdx} = iDocResolveTargetCell[];
    If[cellIdx === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    DocToggleView[nb, cellIdx]
  ];

iDocTranslateSelected[] :=
  iDocEntryDeferred[iDocTranslateSelectedImpl[]];

iDocTranslateSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[Length[cellIdxs] === 1,
      DocTranslate[nb, First[cellIdxs], Fallback -> ClaudeCode`GetPaletteFallback[]];
      NBAccess`NBSelectCell[nb, First[cellIdxs]],
      (* 複数セル: 非同期チェーンで逐次翻訳 *)
      iDocTranslateSelectedChain[nb, cellIdxs, 1, ClaudeCode`GetPaletteFallback[]]]
  ];

iDocTranslateSelectedChain[nb_, idxs_, pos_, fb_] :=
  If[pos > Length[idxs],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[Length[idxs]] <> " セルを翻訳しました。",
         ToString[Length[idxs]] <> " cells translated."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["翻訳中: ", "Translating: "] <> ToString[pos] <> "/" <> ToString[Length[idxs]]];
    Module[{cellIdx = idxs[[pos]], mode},
      mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
      If[mode === "idea" || iDocIsMetaCell[nb, cellIdx],
        (* プロンプトモード / Note セルはスキップ *)
        iDocTranslateSelectedChain[nb, idxs, pos + 1, fb],
        DocTranslate[nb, cellIdx, Fallback -> fb];
        iDocOneShotAfter[
          With[{pNb = nb, is = idxs, p = pos, f = fb},
            iDocTranslateSelectedChain[pNb, is, p + 1, f]], {2}]]]
  ];

iDocSyncSelected[] :=
  Module[{nb, cellIdx},
    {nb, cellIdx} = iDocResolveTargetCell[];
    If[cellIdx === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    DocSync[nb, cellIdx, Fallback -> ClaudeCode`GetPaletteFallback[]]
  ];

(* 選択セルから展開データを削除する *)
iDocDeleteExpandSelected[] :=
  iDocEntryDeferred[iDocDeleteExpandSelectedImpl[]];

iDocDeleteExpandSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[ChoiceDialog[
        iL["選択セルの展開データを削除しますか？\nこの操作は元に戻せません。",
           "Delete expand data from selected cell(s)?\nThis cannot be undone."],
        {iL["削除", "Delete"] -> True, iL["キャンセル", "Cancel"] -> False},
        WindowTitle -> iL["確認", "Confirm"]],
      Do[
        Module[{mode},
          mode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
          If[mode === "paragraph" || mode === "idea",
            (* パラグラフ表示中ならアイデアに戻す *)
            If[mode === "paragraph",
              Module[{ideaText},
                ideaText = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagAlternate];
                If[StringQ[ideaText] && StringTrim[ideaText] =!= "",
                  NBAccess`NBInvalidateCellsCache[nb];
                  NBAccess`NBCellWriteText[nb, idx, ideaText]]]];
            (* タグをクリア *)
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, None];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, None];
            (* 枠線をリセット *)
            NBAccess`NBCellSetOptions[nb, idx,
              CellFrame -> 0, CellFrameColor -> None]]],
      {idx, cellIdxs}]]
  ];

(* 選択セルから翻訳データを削除する *)
iDocDeleteTranslateSelected[] :=
  iDocEntryDeferred[iDocDeleteTranslateSelectedImpl[]];

iDocDeleteTranslateSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[ChoiceDialog[
        iL["選択セルの翻訳データを削除しますか？\nこの操作は元に戻せません。",
           "Delete translation data from selected cell(s)?\nThis cannot be undone."],
        {iL["削除", "Delete"] -> True, iL["キャンセル", "Cancel"] -> False},
        WindowTitle -> iL["確認", "Confirm"]],
      Do[
        Module[{showTrans, mode, srcText},
          showTrans = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagShowTranslation];
          mode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
          (* 翻訳表示中なら元テキストに戻す *)
          If[TrueQ[showTrans],
            srcText = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagTranslationSrc];
            If[StringQ[srcText] && StringTrim[srcText] =!= "",
              NBAccess`NBInvalidateCellsCache[nb];
              NBAccess`NBCellWriteText[nb, idx, srcText]]];
          (* 図の翻訳セル: 翻訳図表示中なら原語図に戻し、図の翻訳タグもクリア *)
          If[iDocFigureTranslationCellQ[nb, idx],
            If[TrueQ[showTrans],
              Module[{src = iDocGetCompressedTag[nb, idx, $iDocTagFigTranslationSrcBoxes]},
                If[src =!= $Failed, iDocWriteCellContent[nb, idx, src]]]];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigTranslationBoxes, None];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigTranslationSrcBoxes, None];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigCaptionTranslation, None]];
          (* 翻訳タグをクリア *)
          NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagTranslation, None];
          NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagTranslationSrc, None];
          NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagShowTranslation, None];
          (* mode が "translated" なら mode もクリア *)
          If[mode === "translated",
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, None]];
          (* 枠線を展開状態に応じて再設定 *)
          Module[{curMode},
            curMode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
            Which[
              curMode === "paragraph",
                NBAccess`NBCellSetOptions[nb, idx,
                  Sequence @@ $iDocParagraphCellOpts],
              curMode === "idea",
                NBAccess`NBCellSetOptions[nb, idx,
                  Sequence @@ $iDocIdeaCellOpts],
              True,
                NBAccess`NBCellSetOptions[nb, idx,
                  CellFrame -> 0, CellFrameColor -> None]]]],
      {idx, cellIdxs}]]
  ];

(* ============================================================
   Export 除外トグル
   セルの export 除外フラグをトグルする。
   除外セルは右側に赤い点線枠を付けて視覚的に示す。
   ============================================================ *)

iDocToggleExportExclude[] :=
  Module[{nb, cellIdxs, idx, isExcluded, count = 0},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    Do[
      NBAccess`NBInvalidateCellsCache[nb];
      isExcluded = TrueQ[
        NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagExcludeExport]];
      If[isExcluded,
        (* 除外解除: タグをクリアし、マーカーを消す *)
        NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagExcludeExport, None];
        NBAccess`NBCellSetOptions[nb, idx,
          CellFrameLabels -> Inherited],
        (* 除外設定: タグを付けて右側に赤マーカーを表示 *)
        NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagExcludeExport, True];
        NBAccess`NBCellSetOptions[nb, idx,
          CellFrameLabels -> {{None,
            Cell["\[Times]", FontColor -> RGBColor[0.7, 0.3, 0.3], FontSize -> 9]},
            {None, None}}]];
      count++,
    {idx, cellIdxs}];
    If[count > 0,
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL[ToString[count] <> " セルの除外設定を切替。",
           ToString[count] <> " cell(s) export toggle."]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]];
  ];

(* ============================================================
   セル分割・合併
   ============================================================ *)

(* 選択内容/Box表現をプレーンテキストに変換 *)
iDocExprToText[s_String] := s;
iDocExprToText[TextData[elems_List]] := StringJoin[iDocExprToText /@ elems];
iDocExprToText[TextData[s_]] := iDocExprToText[s];
iDocExprToText[Cell[content_, ___]] := iDocExprToText[content];
iDocExprToText[StyleBox[s_, ___]] := iDocExprToText[s];
iDocExprToText[ButtonBox[s_, ___]] := iDocExprToText[s];
iDocExprToText[BoxData[s_]] := iDocExprToText[s];
iDocExprToText[RowBox[elems_List]] := StringJoin[iDocExprToText /@ elems];
iDocExprToText[{}] := "";
iDocExprToText[list_List] := StringJoin[iDocExprToText /@ list];
iDocExprToText[_] := "";

(* テキストを比率で分割（文の区切りを優先的に探す）
   短いテキスト（プロンプト等）では比率分割が意味不明なフラグメントを
   生む傾向があるため、閾値以下では両方に全体を保持する。 *)
iDocProportionalSplit[text_String, ratio_?NumberQ] :=
  Module[{len, pos, candidates, range, filtered, bestPos},
    len = StringLength[text];
    If[len === 0, Return[{"", ""}]];
    (* 短いテキストは分割せず両方に同じ値を保持。LLM分割が失敗したときの
       フォールバックとして、意味のない断片よりも全体を保持する方が扱いやすい *)
    If[len < 30, Return[{text, text}]];
    pos = Max[1, Min[len, Round[len * ratio]]];
    candidates = StringPosition[text,
      RegularExpression["[\:3002\:ff0e.!?\:ff01\:ff1f\\n]"]];
    If[Length[candidates] > 0,
      range = Max[10, Round[len * 0.1]];
      filtered = Select[candidates, Abs[#[[1]] - pos] <= range &];
      If[Length[filtered] > 0,
        bestPos = First[SortBy[filtered, Abs[#[[1]] - pos] &]][[1]];
        Return[{StringTake[text, bestPos], StringTrim[StringDrop[text, bestPos]]}]]];
    {StringTake[text, pos], StringTrim[StringDrop[text, pos]]}
  ];

(* カーソルがあるセルのインデックスを解決する *)
iDocResolveCursorCell[] :=
  Module[{nb, selCells, allCells, pos},
    nb = iDocUserNotebook[];
    If[Head[nb] =!= NotebookObject, Return[{$Failed, 0}]];
    NBAccess`NBInvalidateCellsCache[nb];
    selCells = Quiet[SelectedCells[nb]];
    If[!ListQ[selCells] || Length[selCells] === 0,
      Return[iDocResolveTargetCell[]]];
    allCells = Cells[nb];
    pos = Flatten[Position[allCells, First[selCells]]];
    If[Length[pos] > 0, {nb, First[pos]}, iDocResolveTargetCell[]]
  ];

(* LLMからの分割応答 ([FRONT]...[BACK]...) を頑強に解析する。
   - preamble や後続コメントを無視して、タグ直後の本文のみ抽出
   - 片方が空なら片方だけフォールバック（両方フォールバックよりキメ細かい）
   - StringSplit では区切り文字前後の扱いが脆いので StringCases を使う *)
iDocParseSplitResponse[response_String,
    fallbackFront_String, fallbackBack_String] :=
  Module[{frontMatches, backMatches, frontText, backText},
    (* [FRONT] 直後 ～ 次の [BACK] or [FRONT] or 末尾 *)
    frontMatches = StringCases[response,
      Shortest["[FRONT]" ~~ inner___ ~~
        (EndOfString | "[BACK]" | "[FRONT]")] :> inner, 1];
    (* [BACK] 直後 ～ 次の [FRONT] or [BACK] or 末尾 *)
    backMatches = StringCases[response,
      Shortest["[BACK]" ~~ inner___ ~~
        (EndOfString | "[FRONT]" | "[BACK]")] :> inner, 1];
    frontText = If[Length[frontMatches] > 0,
      StringTrim[First[frontMatches]], ""];
    backText = If[Length[backMatches] > 0,
      StringTrim[First[backMatches]], ""];
    If[StringLength[frontText] === 0, frontText = fallbackFront];
    If[StringLength[backText] === 0, backText = fallbackBack];
    {frontText, backText}
  ];

(* プロンプト分割用LLMプロンプト *)
iDocSplitPromptFn[originalPrompt_String, frontPara_String, backPara_String] :=
  "A paragraph was generated from the 'Original prompt' below, " <>
  "then split into two halves.\n" <>
  "Generate two brief idea/prompt phrases — one for each half.\n" <>
  "Rules:\n" <>
  "- Each prompt should be a BRIEF phrase, similar in length and style to " <>
    "the original prompt\n" <>
  "- Write each prompt in the SAME language as the original prompt\n" <>
  "- CRITICAL: BOTH [FRONT] and [BACK] sections MUST contain non-empty text. " <>
    "Never leave the [BACK] section empty — always generate a meaningful " <>
    "prompt for the back half even if the content is short\n" <>
  "- Each prompt should capture what its half discusses\n" <>
  "- Respect the style and intent of the original prompt\n" <>
  "- Output ONLY in this exact format, no preamble, no postamble:\n" <>
  "[FRONT]\n<prompt for front half>\n[BACK]\n<prompt for back half>\n\n" <>
  "Original prompt:\n" <> originalPrompt <>
  "\n\nFront half:\n" <> frontPara <>
  "\n\nBack half:\n" <> backPara;

(* 翻訳分割用LLMプロンプト:
   reference (paragraph や idea など) が前後に分割されているのに合わせて、
   翻訳も同じ境界で前後に分割する。 *)
iDocSplitTranslationPromptFn[translation_String,
    refFront_String, refBack_String] :=
  "A translated text corresponds to source content that has been split into " <>
  "two halves. Split the translation at the same boundary so that each half " <>
  "of the translation aligns in meaning with the corresponding half of the " <>
  "source reference.\n" <>
  "Rules:\n" <>
  "- Preserve the full meaning and style of the translation\n" <>
  "- Do not paraphrase or alter wording beyond what's needed for a clean split\n" <>
  "- Each translation half must correspond to its same-position reference half\n" <>
  "- CRITICAL: BOTH [FRONT] and [BACK] sections MUST contain non-empty text. " <>
    "Never leave the [BACK] section empty\n" <>
  "- Output ONLY in this exact format, no preamble, no postamble:\n" <>
  "[FRONT]\n<front half of translation>\n[BACK]\n<back half of translation>\n\n" <>
  "Reference front half:\n" <> refFront <>
  "\n\nReference back half:\n" <> refBack <>
  "\n\nTranslation to split:\n" <> translation;

(* セルの視覚スタイルをモードに応じて設定する *)
iDocApplyModeStyle[nb_, cellIdx_, mode_, showTrans_] :=
  Which[
    TrueQ[showTrans],
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocTranslationCellOpts],
    mode === "paragraph",
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocParagraphCellOpts],
    mode === "idea",
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocIdeaCellOpts],
    mode === "translated",
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocTranslatedCellOpts],
    mode === "compute",
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocComputeCellOpts];
      NBAccess`NBCellSetStyle[nb, cellIdx, "Input"],
    mode === "computePrompt",
      NBAccess`NBCellSetOptions[nb, cellIdx,
        Sequence @@ $iDocIdeaCellOpts];
      NBAccess`NBCellSetStyle[nb, cellIdx, "Text"],
    True, Null];
iDocSplitCell[] :=
  iDocEntryDeferred[iDocSplitCellImpl[]];

iDocSplitCellImpl[] :=
  Module[{nb, cellIdx},
    {nb, cellIdx} = iDocResolveCursorCell[];
    If[cellIdx === 0,
      MessageDialog[iL["セル内にカーソルを置いてください。",
        "Place cursor inside a cell."]];
      Return[$Failed]];
    DocSplitCell[nb, cellIdx]
  ];

DocSplitCell[nb_NotebookObject, cellIdx_Integer] :=
  Module[{mode, showTrans, style, fullText, backText, frontText,
          splitRatio, allCells, alternate, translation, translationSrc,
          frontAlt, backAlt, frontTrans, backTrans, frontTransSrc, backTransSrc,
          newCellIdx, privLevel, useFallback,
          marker, markedText, markerPos,
          refFrontForAlt, refBackForAlt,
          refFrontForTrans, refBackForTrans,
          needSplitAlt, needSplitTrans,
          backCleanMode},

    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    NBAccess`NBInvalidateCellsCache[nb];

    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];
    style = NBAccess`NBCellStyle[nb, cellIdx];
    fullText = NBAccess`NBCellGetText[nb, cellIdx];

    If[!StringQ[fullText] || StringLength[fullText] < 2,
      MessageDialog[iL["テキストが短すぎます。", "Text too short to split."]];
      Return[$Failed]];

    (* カーソル位置の検出: マーカー挿入 → テキスト読取 → 位置特定 → Undo *)
    marker = "<<DOCSPLIT-" <> ToString[RandomInteger[{100000, 999999}]] <> ">>";
    NotebookWrite[nb, marker];
    NBAccess`NBInvalidateCellsCache[nb];
    markedText = NBAccess`NBCellGetText[nb, cellIdx];
    FrontEndTokenExecute[nb, "Undo"];
    NBAccess`NBInvalidateCellsCache[nb];

    markerPos = StringPosition[markedText, marker];
    If[Length[markerPos] === 0,
      MessageDialog[iL["カーソルをセル内の分割位置に置いてください。",
        "Place cursor at the split position."]];
      Return[$Failed]];

    frontText = StringTake[markedText, markerPos[[1, 1]] - 1];
    backText = StringDrop[markedText, markerPos[[1, 2]]];

    If[StringLength[frontText] === 0 || StringLength[backText] === 0,
      MessageDialog[iL["セルの先頭・末尾ではなく途中にカーソルを置いてください。",
        "Place cursor in the middle of the cell, not at the start or end."]];
      Return[$Failed]];

    splitRatio = N[StringLength[frontText] / StringLength[fullText]];

    (* 保存データ取得 *)
    alternate = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate];
    translation = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagTranslation];
    translationSrc = NBAccess`NBCellGetTaggingRule[nb, cellIdx,
      $iDocTagTranslationSrc];
    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];
    useFallback = ClaudeCode`GetPaletteFallback[];

    (* 保存データを比率で分割（LLM完了前のフォールバックとして使う） *)
    {frontAlt, backAlt} = If[StringQ[alternate] && StringLength[alternate] > 0,
      iDocProportionalSplit[alternate, splitRatio], {"", ""}];
    {frontTrans, backTrans} = If[StringQ[translation] &&
        StringLength[translation] > 0,
      iDocProportionalSplit[translation, splitRatio], {"", ""}];
    {frontTransSrc, backTransSrc} = If[StringQ[translationSrc] &&
        StringLength[translationSrc] > 0,
      iDocProportionalSplit[translationSrc, splitRatio], {"", ""}];

    (* 現在表示中テキストと一致するレイヤーは、正確分割 (frontText/backText) で上書き。
       比率分割よりも正確なので常に優先する。 *)
    If[TrueQ[showTrans],
      (* 翻訳表示中: 表示テキスト = 翻訳 *)
      frontTrans = frontText; backTrans = backText;
      ,
      Which[
        (mode === "paragraph" || mode === "translated") &&
          StringQ[translationSrc] && StringLength[translationSrc] > 0,
          (* パラグラフ/元テキスト表示中 & 翻訳元がある: 表示テキスト = 翻訳元パラグラフ *)
          frontTransSrc = frontText; backTransSrc = backText
      ]];

    (* --- 前半セル (現在のセル) を更新: iDocWriteAndTrack で編集追跡も更新 --- *)
    NBAccess`NBInvalidateCellsCache[nb];
    iDocWriteAndTrack[nb, cellIdx, frontText];
    If[frontTrans =!= "",
      NBAccess`NBCellSetTaggingRule[nb, cellIdx,
        $iDocTagTranslation, frontTrans]];
    If[frontTransSrc =!= "",
      NBAccess`NBCellSetTaggingRule[nb, cellIdx,
        $iDocTagTranslationSrc, frontTransSrc]];

    (* --- 後半セルを挿入 --- *)
    NBAccess`NBInvalidateCellsCache[nb];
    allCells = Cells[nb];
    SelectionMove[allCells[[cellIdx]], After, Cell];
    NotebookWrite[nb, Cell[backText,
      If[MemberQ[{"Text", "Section", "Subsection", "Subsubsection",
                   "Title", "Subtitle", "Chapter"}, style], style, "Text"]]];
    NBAccess`NBInvalidateCellsCache[nb];
    newCellIdx = cellIdx + 1;

    (* 後半セルにモードとスタイルを設定 *)
    If[StringQ[mode],
      NBAccess`NBCellSetTaggingRule[nb, newCellIdx, $iDocTagMode, mode];
      iDocApplyModeStyle[nb, newCellIdx, mode, showTrans];
      If[backTrans =!= "",
        NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
          $iDocTagTranslation, backTrans]];
      If[backTransSrc =!= "",
        NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
          $iDocTagTranslationSrc, backTransSrc]];
      If[TrueQ[showTrans],
        NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
          $iDocTagShowTranslation, True]];
      (* 後半セルの編集追跡タグを設定: 
         NotebookWrite で直接挿入したため iDocWriteAndTrack を経由していない *)
      NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
        $iDocTagCleanText, backText];
      backCleanMode = ToString[mode] <> ":" <> ToString[TrueQ[showTrans]];
      NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
        $iDocTagCleanMode, backCleanMode]];

    (* --- プロンプト(alternate)処理: 比率分割をまず即座に設定 --- *)
    (* alternate はLLM完了前のトグル安全性のため、事前に比率分割で保存しておく *)
    If[frontAlt =!= "",
      NBAccess`NBCellSetTaggingRule[nb, cellIdx,
        $iDocTagAlternate, frontAlt]];
    If[backAlt =!= "",
      NBAccess`NBCellSetTaggingRule[nb, newCellIdx,
        $iDocTagAlternate, backAlt]];

    (* --- LLM分割のための参考テキストを選択 --- *)
    (* alternate の LLM分割参考:
       showTrans=True の場合は翻訳元パラグラフの分割 (frontTransSrc/backTransSrc)、
       それ以外は現在表示中の分割 (frontText/backText) を使う。 *)
    If[TrueQ[showTrans] && StringQ[translationSrc] &&
        StringLength[translationSrc] > 0,
      refFrontForAlt = frontTransSrc; refBackForAlt = backTransSrc,
      refFrontForAlt = frontText; refBackForAlt = backText];

    (* translation の LLM分割参考:
       showTrans=True の場合は、frontText/backText が既に翻訳の正確分割なので
       LLM分割は不要。それ以外は現在表示中分割 (frontText/backText) を使う。 *)
    refFrontForTrans = frontText;
    refBackForTrans = backText;

    needSplitAlt = StringQ[alternate] && StringLength[alternate] > 0;
    needSplitTrans = StringQ[translation] && StringLength[translation] > 0 &&
        !TrueQ[showTrans];

    (* --- 非同期 LLM 分割: alternate (プロンプト or パラグラフ) --- *)
    If[needSplitAlt,
      Module[{promptAlt},
        promptAlt = iDocSplitPromptFn[alternate, refFrontForAlt, refBackForAlt];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, ci1 = cellIdx, ci2 = newCellIdx,
              fAlt = frontAlt, bAlt = backAlt},
          iDocLLMPlain[promptAlt,
            Function[response,
              Module[{fp, bp, curMode1, curMode2, curShow1, curShow2, parsed},
                NBAccess`NBInvalidateCellsCache[nb2];
                If[StringQ[response],
                  parsed = iDocParseSplitResponse[response, fAlt, bAlt];
                  fp = parsed[[1]]; bp = parsed[[2]],
                  fp = fAlt; bp = bAlt];
                (* 各セルの現在モードを確認して適切な場所に保存 *)
                curMode1 = NBAccess`NBCellGetTaggingRule[nb2, ci1, $iDocTagMode];
                curShow1 = NBAccess`NBCellGetTaggingRule[nb2, ci1,
                  $iDocTagShowTranslation];
                curMode2 = NBAccess`NBCellGetTaggingRule[nb2, ci2, $iDocTagMode];
                curShow2 = NBAccess`NBCellGetTaggingRule[nb2, ci2,
                  $iDocTagShowTranslation];
                (* alternate タグは常に更新（セルがどのモードにあっても保持される値） *)
                NBAccess`NBCellSetTaggingRule[nb2, ci1, $iDocTagAlternate, fp];
                NBAccess`NBCellSetTaggingRule[nb2, ci2, $iDocTagAlternate, bp];
                (* プロンプト(idea)モードでは表示テキストが alternate の内容そのもの。
                   その場合は表示も更新する必要がある。 *)
                If[curMode1 === "idea" && !TrueQ[curShow1],
                  iDocWriteAndTrack[nb2, ci1, fp]];
                If[curMode2 === "idea" && !TrueQ[curShow2],
                  iDocWriteAndTrack[nb2, ci2, bp]];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["プロンプト分割完了", "Prompt split done"]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> privLevel, Fallback -> useFallback]]]];

    (* --- 非同期 LLM 分割: translation --- *)
    If[needSplitTrans,
      Module[{promptTrans},
        promptTrans = iDocSplitTranslationPromptFn[translation,
          refFrontForTrans, refBackForTrans];
        iDocSetJobAnchorCell[nb, cellIdx];
        With[{nb2 = nb, ci1 = cellIdx, ci2 = newCellIdx,
              fTrans = frontTrans, bTrans = backTrans},
          iDocLLMPlain[promptTrans,
            Function[response,
              Module[{fp, bp, cMode1, cShow1, cMode2, cShow2, parsed},
                NBAccess`NBInvalidateCellsCache[nb2];
                If[StringQ[response],
                  parsed = iDocParseSplitResponse[response, fTrans, bTrans];
                  fp = parsed[[1]]; bp = parsed[[2]],
                  fp = fTrans; bp = bTrans];
                NBAccess`NBCellSetTaggingRule[nb2, ci1, $iDocTagTranslation, fp];
                NBAccess`NBCellSetTaggingRule[nb2, ci2, $iDocTagTranslation, bp];
                (* 翻訳表示中のセル（showTrans=True）があれば、そのセルの
                   表示テキストも翻訳で更新する。
                   ただし本分割時点では showTrans=False だったので、通常は不要。
                   モードが変わっている可能性に備えて念のためチェックする。 *)
                cMode1 = NBAccess`NBCellGetTaggingRule[nb2, ci1, $iDocTagMode];
                cShow1 = NBAccess`NBCellGetTaggingRule[nb2, ci1,
                  $iDocTagShowTranslation];
                cMode2 = NBAccess`NBCellGetTaggingRule[nb2, ci2, $iDocTagMode];
                cShow2 = NBAccess`NBCellGetTaggingRule[nb2, ci2,
                  $iDocTagShowTranslation];
                If[TrueQ[cShow1] && (cMode1 === "paragraph" || cMode1 === "translated"),
                  iDocWriteAndTrack[nb2, ci1, fp]];
                If[TrueQ[cShow2] && (cMode2 === "paragraph" || cMode2 === "translated"),
                  iDocWriteAndTrack[nb2, ci2, bp]];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["翻訳分割完了", "Translation split done"]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
            nb, PrivacyLevel -> privLevel, Fallback -> useFallback]]]];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["セルを分割しました。", "Cell split."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}];
  ];

(* --- セル合併 --- *)
iDocMergeCells[] :=
  iDocEntryDeferred[iDocMergeCellsImpl[]];

iDocMergeCellsImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] < 2,
      MessageDialog[iL["2つ以上のセルを選択してください。",
        "Select 2 or more cells."]];
      Return[$Failed]];
    DocMergeCells[nb, cellIdxs]
  ];

DocMergeCells[nb_NotebookObject, cellIdxs_List] :=
  Module[{first, mode1, showTrans1, style1,
          ideas = {}, paragraphs = {}, transs = {}, transSrcs = {},
          mergedIdea, mergedPara, mergedTrans, mergedTransSrc,
          deletedCount = 0, hasIdea, hasPara, hasTrans,
          curMode, curText, curAlt, curTrans, curTransSrc, curShowTrans,
          finalMode},
    If[Length[cellIdxs] < 2, Return[$Failed]];
    first = First[cellIdxs];
    NBAccess`NBInvalidateCellsCache[nb];

    mode1 = NBAccess`NBCellGetTaggingRule[nb, first, $iDocTagMode];
    showTrans1 = NBAccess`NBCellGetTaggingRule[nb, first, $iDocTagShowTranslation];
    style1 = NBAccess`NBCellStyle[nb, first];

    (* 全セルから各レイヤーのデータを復元して収集 *)
    Do[
      curMode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
      curShowTrans = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagShowTranslation];
      curText = NBAccess`NBCellGetText[nb, idx];
      curAlt = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagAlternate];
      curTrans = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagTranslation];
      curTransSrc = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagTranslationSrc];

      (* 表示モードに応じてプロンプト/パラグラフを正しく振り分ける *)
      Which[
        (* 翻訳表示中: 表示=翻訳, translationSrc=パラグラフ, alternate=プロンプト *)
        TrueQ[curShowTrans] && curMode === "paragraph",
          AppendTo[ideas, curAlt];
          AppendTo[paragraphs, curTransSrc];
          AppendTo[transs, curText];
          AppendTo[transSrcs, curTransSrc],
        (* 翻訳表示中 (translated モード): 表示=翻訳, translationSrc=元テキスト *)
        TrueQ[curShowTrans],
          AppendTo[ideas, None];
          AppendTo[paragraphs, curTransSrc];
          AppendTo[transs, curText];
          AppendTo[transSrcs, curTransSrc],
        (* アイデア表示中: 表示=プロンプト, alternate=パラグラフ *)
        curMode === "idea",
          AppendTo[ideas, curText];
          AppendTo[paragraphs, curAlt];
          AppendTo[transs, curTrans];
          AppendTo[transSrcs, curTransSrc],
        (* パラグラフ表示中: 表示=パラグラフ, alternate=プロンプト *)
        curMode === "paragraph",
          AppendTo[ideas, curAlt];
          AppendTo[paragraphs, curText];
          AppendTo[transs, curTrans];
          AppendTo[transSrcs, curTransSrc],
        (* translated モード(元テキスト表示中): 表示=元テキスト *)
        curMode === "translated",
          AppendTo[ideas, None];
          AppendTo[paragraphs, curText];
          AppendTo[transs, curTrans];
          AppendTo[transSrcs, curTransSrc],
        (* 普通のセル: プロンプトもパラグラフもない *)
        True,
          AppendTo[ideas, None];
          AppendTo[paragraphs, curText];
          AppendTo[transs, curTrans];
          AppendTo[transSrcs, curTransSrc]
      ],
    {idx, cellIdxs}];

    (* 各レイヤーを結合（有効な文字列のみ） *)
    mergedIdea = StringRiffle[
      Select[ideas, StringQ[#] && StringTrim[#] =!= "" &], " "];
    mergedPara = StringRiffle[
      Select[paragraphs, StringQ[#] && StringTrim[#] =!= "" &], " "];
    mergedTrans = StringRiffle[
      Select[transs, StringQ[#] && StringTrim[#] =!= "" &], " "];
    mergedTransSrc = StringRiffle[
      Select[transSrcs, StringQ[#] && StringTrim[#] =!= "" &], " "];

    hasIdea = StringLength[mergedIdea] > 0;
    hasPara = StringLength[mergedPara] > 0;
    hasTrans = StringLength[mergedTrans] > 0;

    (* 後ろのセルから削除（インデックスがずれないように） *)
    Do[
      NBAccess`NBInvalidateCellsCache[nb];
      Module[{cells = Cells[nb]},
        If[idx <= Length[cells],
          NotebookDelete[cells[[idx]]];
          deletedCount++]],
    {idx, Reverse[Rest[cellIdxs]]}];

    (* 最初のセルの表示モードを決定 *)
    finalMode = Which[
      (* 元々のモードを尊重 *)
      mode1 === "idea" && hasIdea, "idea",
      mode1 === "paragraph" && hasPara, "paragraph",
      mode1 === "translated", "translated",
      (* パラグラフがあればパラグラフモード *)
      hasPara && hasIdea, "paragraph",
      hasPara, "paragraph",
      hasIdea, "idea",
      True, None];

    (* 最初のセルに結合結果を書き込み *)
    NBAccess`NBInvalidateCellsCache[nb];

    Which[
      (* 翻訳表示中だった場合: 翻訳を表示、パラグラフを translationSrc に *)
      TrueQ[showTrans1] && hasTrans,
        NBAccess`NBCellWriteText[nb, first, mergedTrans];
        If[hasIdea,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagAlternate, mergedIdea]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslation, mergedTrans];
        If[StringLength[mergedTransSrc] > 0,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslationSrc, mergedTransSrc],
          If[hasPara, NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslationSrc, mergedPara]]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagShowTranslation, True];
        If[StringQ[finalMode],
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagMode, finalMode]],

      (* アイデアモード: プロンプトを表示、パラグラフを alternate に *)
      finalMode === "idea",
        NBAccess`NBCellWriteText[nb, first, mergedIdea];
        If[hasPara,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagAlternate, mergedPara]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagMode, "idea"];
        If[hasTrans,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslation, mergedTrans]];
        If[StringLength[mergedTransSrc] > 0,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslationSrc, mergedTransSrc]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagShowTranslation, False],

      (* パラグラフモード: パラグラフを表示、プロンプトを alternate に *)
      finalMode === "paragraph",
        NBAccess`NBCellWriteText[nb, first, mergedPara];
        If[hasIdea,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagAlternate, mergedIdea]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagMode, "paragraph"];
        If[hasTrans,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslation, mergedTrans]];
        If[StringLength[mergedTransSrc] > 0,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslationSrc, mergedTransSrc]];
        NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagShowTranslation, False],

      (* 普通のセル *)
      True,
        NBAccess`NBCellWriteText[nb, first, mergedPara];
        If[hasTrans,
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagMode, "translated"];
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslation, mergedTrans];
          NBAccess`NBCellSetTaggingRule[nb, first, $iDocTagTranslationSrc, mergedPara]]
    ];

    (* 視覚スタイル更新 *)
    iDocApplyModeStyle[nb, first,
      NBAccess`NBCellGetTaggingRule[nb, first, $iDocTagMode],
      NBAccess`NBCellGetTaggingRule[nb, first, $iDocTagShowTranslation]];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[deletedCount + 1] <> " セルを合併しました。",
         ToString[deletedCount + 1] <> " cells merged."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}];
  ];

(* ============================================================
   Note セル挿入
   ============================================================ *)

(* Note スタイルのセル定義: 薄い黄色背景、小さめフォント、インデント付き *)
$iDocNoteCellOpts = {
  CellFrame -> {{2, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.85, 0.78, 0.5],
  Background -> RGBColor[1, 0.98, 0.9],
  FontSize -> 11,
  FontColor -> GrayLevel[0.35],
  CellMargins -> {{66, 20}, {4, 4}},
  CellDingbat -> StyleBox["\[FilledSmallSquare]", FontColor -> RGBColor[0.85, 0.78, 0.5]]
};

(* Dictionary スタイルのセル定義: 薄い青緑背景、用語辞書用 *)
$iDocDictionaryCellOpts = {
  CellFrame -> {{2, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.35, 0.65, 0.65],
  Background -> RGBColor[0.92, 0.97, 0.97],
  FontSize -> 11,
  FontColor -> GrayLevel[0.3],
  CellMargins -> {{66, 20}, {4, 4}},
  CellDingbat -> StyleBox["\[FilledSmallSquare]", FontColor -> RGBColor[0.35, 0.65, 0.65]]
};

(* Directive スタイルのセル定義: 薄い赤紫背景、LLM指示用 *)
$iDocDirectiveCellOpts = {
  CellFrame -> {{2, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.65, 0.35, 0.5],
  Background -> RGBColor[0.97, 0.92, 0.95],
  FontSize -> 11,
  FontColor -> GrayLevel[0.3],
  CellMargins -> {{66, 20}, {4, 4}},
  CellDingbat -> StyleBox["\[FilledSmallSquare]", FontColor -> RGBColor[0.65, 0.35, 0.5]]
};

(* Bibliography スタイルのセル定義: 薄い灰青背景、参考文献管理用 *)
$iDocBibliographyCellOpts = {
  CellFrame -> {{2, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.4, 0.45, 0.6],
  Background -> RGBColor[0.93, 0.94, 0.97],
  FontSize -> 11,
  FontColor -> GrayLevel[0.3],
  CellMargins -> {{66, 20}, {4, 4}},
  CellDingbat -> StyleBox["\[FilledSmallSquare]", FontColor -> RGBColor[0.4, 0.45, 0.6]]
};

DocInsertNote[nb_NotebookObject] :=
  Module[{noteCell, hasNoteStyle},
    (* ノートブックにスタイル "Note" が定義されているか確認 *)
    hasNoteStyle = Quiet[
      MemberQ[
        Cases[
          Quiet[Options[nb, StyleDefinitions]],
          Cell[StyleData["Note"], ___], Infinity],
        _Cell]];
    If[TrueQ[hasNoteStyle],
      (* 既存の Note スタイルを使用 *)
      NotebookWrite[nb,
        Cell[iL["ここへはメモなどを書く...", "Write notes here..."], "Note"]],
      (* Note スタイル未定義: セルスタイルを "Note" にしつつ
         セルレベルオプションで見た目を設定 *)
      noteCell = Cell[
        iL["ここへはメモなどを書く...", "Write notes here..."],
        "Note",
        Sequence @@ $iDocNoteCellOpts
      ];
      NotebookWrite[nb, noteCell]
    ];
  ];

(* ============================================================
   Dictionary セル挿入
   ============================================================ *)

DocInsertDictionary[nb_NotebookObject] :=
  Module[{dictCell, hasDictStyle, defaultContent},
    defaultContent = "{{<<Japanese>>, <<English>>, <<Context>>}, " <>
      "{\"状相\", \"configuration\", \"セルオートマトン\"}, " <>
      "{\"万能性\", \"universality\", \"計算モデル\"}}";
    hasDictStyle = Quiet[
      MemberQ[
        Cases[
          Quiet[Options[nb, StyleDefinitions]],
          Cell[StyleData["Dictionary"], ___], Infinity],
        _Cell]];
    If[TrueQ[hasDictStyle],
      NotebookWrite[nb, Cell[defaultContent, "Dictionary"]],
      dictCell = Cell[
        defaultContent,
        "Dictionary",
        Sequence @@ $iDocDictionaryCellOpts
      ];
      NotebookWrite[nb, dictCell]
    ];
  ];

(* ============================================================
   Directive セル挿入
   ============================================================ *)

DocInsertDirective[nb_NotebookObject] :=
  Module[{dirCell, hasDirStyle},
    hasDirStyle = Quiet[
      MemberQ[
        Cases[
          Quiet[Options[nb, StyleDefinitions]],
          Cell[StyleData["Directive"], ___], Infinity],
        _Cell]];
    If[TrueQ[hasDirStyle],
      NotebookWrite[nb,
        Cell[iL["ここに LLM への指示を記載...", "Write LLM directives here..."],
          "Directive"]],
      dirCell = Cell[
        iL["ここに LLM への指示を記載...", "Write LLM directives here..."],
        "Directive",
        Sequence @@ $iDocDirectiveCellOpts
      ];
      NotebookWrite[nb, dirCell]
    ];
  ];

(* ============================================================
   Bibliography セル挿入
   ============================================================ *)

DocInsertBibliography[nb_NotebookObject] :=
  Module[{bibCell, hasBibStyle, defaultContent},
    defaultContent = "{{<<Key>>, <<Author>>, <<Year>>, <<Title>>}, " <>
      "{\"morita1996\", \"K. Morita\", \"1996\", \"Universality of a reversible two-counter machine\"}}";
    hasBibStyle = Quiet[
      MemberQ[
        Cases[
          Quiet[Options[nb, StyleDefinitions]],
          Cell[StyleData["Bibliography"], ___], Infinity],
        _Cell]];
    If[TrueQ[hasBibStyle],
      NotebookWrite[nb, Cell[defaultContent, "Bibliography"]],
      bibCell = Cell[
        defaultContent,
        "Bibliography",
        Sequence @@ $iDocBibliographyCellOpts
      ];
      NotebookWrite[nb, bibCell]
    ];
  ];

(* ============================================================
   図メタデータ編集
   ============================================================ *)

DocEditFigureMeta[nb_NotebookObject, cellIdx_Integer] :=
  Module[{cellExpr, label, caption},
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[!NBAccess`NBCellHasImage[cellExpr],
      MessageDialog[iL["このセルには画像がありません。",
        "This cell does not contain an image."]];
      Return[$Failed]];
    label = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigLabel];
    caption = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigCaption];
    If[!StringQ[label], label = ""];
    If[!StringQ[caption], caption = ""];
    Module[{dlgLabel = label, dlgCaption = caption},
      DialogInput[
        Column[{
          Style[iL["図メタデータ", "Figure Metadata"], Bold, 12],
          Spacer[5],
          Row[{Style[iL["ラベル: ", "Label: "], Bold, 10],
            InputField[Dynamic[dlgLabel], String, FieldSize -> 25]}],
          Style[iL["例: ca-rule110", "e.g. ca-rule110"], 8, GrayLevel[0.5]],
          Spacer[3],
          Row[{Style[iL["キャプション: ", "Caption: "], Bold, 10],
            InputField[Dynamic[dlgCaption], String, FieldSize -> 25]}],
          Spacer[5],
          Row[{
            DefaultButton[
              (NBAccess`NBCellSetTaggingRule[nb, cellIdx,
                $iDocTagFigLabel, dlgLabel];
               NBAccess`NBCellSetTaggingRule[nb, cellIdx,
                $iDocTagFigCaption, dlgCaption];
               DialogReturn[])],
            Button[iL["参照コピー", "Copy Ref"],
              (CopyToClipboard["<<fig:" <> dlgLabel <> ">>"];
               NBAccess`NBCellSetTaggingRule[nb, cellIdx,
                $iDocTagFigLabel, dlgLabel];
               NBAccess`NBCellSetTaggingRule[nb, cellIdx,
                $iDocTagFigCaption, dlgCaption];
               DialogReturn[])],
            CancelButton[DialogReturn[]]
          }, Spacer[10]]
        }, Alignment -> Left],
        WindowTitle -> iL["図メタデータ", "Figure Metadata"]]]
  ];

iDocEditFigureMetaAction[] :=
  Module[{nb, cellIdx},
    {nb, cellIdx} = iDocResolveTargetCell[];
    If[cellIdx === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    DocEditFigureMeta[nb, cellIdx]
  ];

iDocInsertBibliographyAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocInsertBibliography[nb]
  ];

(* ============================================================
   参照挿入ダイアログ
   ノートブック内の図・文献を一覧表示し、クリックでカーソル位置に挿入。
   ============================================================ *)

iDocInsertReferenceAction[] :=
  Module[{nb, figTable, bibTable, figItems, bibItems, allItems},
    nb = iDocUserNotebook[];
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    NBAccess`NBInvalidateCellsCache[nb];
    figTable = iDocBuildFigureTable[nb];
    bibTable = iDocCollectBibliography[nb];
    (* アタッチメント (PDF / URL / sv URI) 由来の cite キーも挿入候補に含める。
       Bibliography セルのエントリはレジストリ構築時点で優先マージ済み。 *)
    Module[{reg = Quiet @ Check[iDocBuildCiteRegistry[nb], <||>]},
      If[AssociationQ[reg] && Length[reg] > 0,
        bibTable = Join[reg, bibTable]]];

    If[Length[figTable] === 0 && Length[bibTable] === 0,
      MessageDialog[iL[
        "図メタデータや参考文献がありません。\n" <>
        "「図メタ」で図にラベルを設定するか、「文献」で参考文献セルを追加してください。",
        "No figure metadata or bibliography found.\n" <>
        "Use 'Fig Meta' to label figures or 'Bib' to add a bibliography cell."]];
      Return[$Failed]];

    (* 図の一覧: ボタン化 *)
    figItems = KeyValueMap[
      Function[{label, entry},
        Button[
          Tooltip[
            Row[{
              Style["Fig " <> ToString[entry["Number"]], Bold, 10],
              Style[" " <> If[entry["Caption"] =!= "", entry["Caption"],
                label], 9, GrayLevel[0.4]]
            }],
            "<<fig:" <> label <> ">>"],
          (NotebookWrite[nb, "<<fig:" <> label <> ">>"];
           DialogReturn[]),
          Appearance -> "Frameless",
          ImageSize -> {260, Automatic}]],
      figTable];

    (* 文献の一覧: ボタン化 *)
    bibItems = KeyValueMap[
      Function[{key, entry},
        Button[
          Tooltip[
            Row[{
              Style[key, Bold, 10],
              Style[" " <> entry["Author"] <> " " <> entry["Year"],
                9, GrayLevel[0.4]]
            }],
            "<<cite:" <> key <> ">>"],
          (NotebookWrite[nb, "<<cite:" <> key <> ">>"];
           DialogReturn[]),
          Appearance -> "Frameless",
          ImageSize -> {260, Automatic}]],
      bibTable];

    DialogInput[
      Column[Flatten[{
        Style[iL["参照を挿入", "Insert Reference"], Bold, 12],
        Spacer[3],
        If[Length[figItems] > 0,
          {Style[iL[" 図", " Figures"], Bold, 9, GrayLevel[0.3]],
           Sequence @@ figItems, Spacer[3]},
          {}],
        If[Length[bibItems] > 0,
          {Style[iL[" 文献", " Citations"], Bold, 9, GrayLevel[0.3]],
           Sequence @@ bibItems},
          {}],
        Spacer[5],
        CancelButton[DialogReturn[]]
      }], Alignment -> Left],
      WindowTitle -> iL["参照挿入", "Insert Reference"],
      WindowSize -> {280, Automatic}]
  ];

(* セルが Note スタイルかどうかを判定する *)
iDocIsNoteCell[nb_NotebookObject, cellIdx_Integer] :=
  NBAccess`NBCellStyle[nb, cellIdx] === "Note";

(* セルが Dictionary スタイルかどうかを判定する *)
iDocIsDictionaryCell[nb_NotebookObject, cellIdx_Integer] :=
  NBAccess`NBCellStyle[nb, cellIdx] === "Dictionary";

(* セルが Directive スタイルかどうかを判定する *)
iDocIsDirectiveCell[nb_NotebookObject, cellIdx_Integer] :=
  NBAccess`NBCellStyle[nb, cellIdx] === "Directive";

(* セルが Note/Dictionary/Directive/Bibliography のいずれか（メタセル）かどうかを判定する *)
iDocIsMetaCell[nb_NotebookObject, cellIdx_Integer] :=
  MemberQ[{"Note", "Dictionary", "Directive", "Bibliography"},
    NBAccess`NBCellStyle[nb, cellIdx]];

(* ============================================================
   エクスポート: 図テーブル・参考文献・参照解決
   ============================================================ *)

(* ノートブック内の画像セルを走査して図テーブルを構築する。
   戻り値: <|"label" -> <|"Number" -> n, "Caption" -> "...", "CellIdx" -> i|>, ...|> *)
iDocBuildFigureTable[nb_NotebookObject] :=
  Module[{nCells, table = <||>, figNum = 0, cellExpr, label, caption},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[!iDocIsMetaCell[nb, i] &&
         !TrueQ[NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagExcludeExport]],
        cellExpr = NBAccess`NBCellRead[nb, i];
        If[NBAccess`NBCellHasImage[cellExpr],
          figNum++;
          label = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagFigLabel];
          caption = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagFigCaption];
          If[!StringQ[label] || StringTrim[label] === "",
            label = "fig" <> ToString[figNum]];
          If[!StringQ[caption], caption = ""];
          table[label] = <|"Number" -> figNum, "Caption" -> caption,
            "CellIdx" -> i|>]],
    {i, nCells}];
    table
  ];

(* ノートブック内の Bibliography セルから参考文献を収集する。
   戻り値: <|"key" -> <|"Author" -> "...", "Year" -> "...", "Title" -> "..."|>, ...|> *)
iDocCollectBibliography[nb_NotebookObject] :=
  Module[{nCells, text, bib = <||>, parsed, cleanText},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[NBAccess`NBCellStyle[nb, i] === "Bibliography",
        text = Quiet[NBAccess`NBCellGetText[nb, i]];
        If[StringQ[text] && StringLength[text] > 0,
          (* <<Key>> 等のプレースホルダーを含むヘッダー行を除去してからパース。
             <<...>> は Mathematica の Get 演算子として解釈されるため
             ToExpression が失敗する。 *)
          cleanText = StringReplace[text,
            RegularExpression["\\{<<[^>]*>>(,\\s*<<[^>]*>>)*\\},?\\s*"] -> ""];
          (* 外側の {} が消えている可能性があるので補完 *)
          If[!StringStartsQ[StringTrim[cleanText], "{"],
            cleanText = "{" <> cleanText <> "}"];
          parsed = Quiet[ToExpression[cleanText]];
          If[ListQ[parsed],
            Do[
              If[ListQ[entry] && Length[entry] >= 4,
                bib[entry[[1]]] = <|"Author" -> entry[[2]],
                  "Year" -> entry[[3]], "Title" -> entry[[4]]|>],
            {entry, parsed}]]]],
    {i, nCells}];
    bib
  ];

(* テキスト内の <<fig:label>> と <<cite:key>> を解決する *)
iDocResolveReferences[text_String, figTable_Association, bibTable_Association,
    format_String] :=
  Module[{result = text},
    (* <<fig:label>> → 図参照 *)
    result = StringReplace[result,
      RegularExpression["<<fig:([^>]+)>>"] :>
        iDocResolveFigRef["$1", figTable, format]];
    (* <<cite:key>> → 引用 *)
    result = StringReplace[result,
      RegularExpression["<<cite:([^>]+)>>"] :>
        iDocResolveCiteRef["$1", bibTable, format]];
    result
  ];

iDocResolveFigRef[lbl_String, figTable_Association, format_String] :=
  Module[{entry = Lookup[figTable, lbl, None]},
    If[AssociationQ[entry],
      If[format === "markdown",
        "[Figure " <> ToString[entry["Number"]] <> "](#fig-" <> lbl <> ")",
        "\\figurename~\\ref{fig:" <> lbl <> "}"],
      If[format === "markdown",
        "[Figure ??]",
        "\\figurename~\\ref{fig:" <> lbl <> "}"]]
  ];

iDocResolveCiteRef[key_String, bibTable_Association, format_String] :=
  Module[{entry = Lookup[bibTable, key, None]},
    If[AssociationQ[entry],
      If[format === "markdown",
        "[" <> entry["Author"] <> ", " <> entry["Year"] <> "]" <>
          "(#ref-" <> key <> ")",
        "\\cite{" <> key <> "}"],
      If[format === "markdown",
        "[??]",
        "\\cite{" <> key <> "}"]]
  ];

(* ============================================================
   エクスポート: 言語検出・翻訳ヘルパー
   ============================================================ *)

(* テキストに日本語（CJK）文字が含まれるかを判定 *)
iDocContainsJapanese[text_String] :=
  StringContainsQ[text, RegularExpression["[\\x{3000}-\\x{9FFF}\\x{F900}-\\x{FAFF}]"]];

(* ============================================================
   $ClaudeModel \:30d9\:30fc\:30b9\:306e\:5171\:901a LLM \:547c\:3073\:51fa\:3057\:30d8\:30eb\:30d1
   ============================================================ *)

(* \:30d1\:30ec\:30c3\:30c8\:8868\:793a\:7528\:306e\:30e2\:30c7\:30eb\:30e9\:30d9\:30eb\:3002
   $ClaudeModel \:304c\:30ea\:30b9\:30c8\:5f62\:5f0f\:306a\:3089 2 \:8981\:7d20\:76ee\:306e / \:4ee5\:964d\:3092\:8868\:793a\:3001
   \:6587\:5b57\:5217\:306a\:3089 Opus/Sonnet/Default \:5224\:5b9a\:3001\:305d\:308c\:4ee5\:5916\:306f $iPaletteModel \:30d5\:30a9\:30fc\:30eb\:30d0\:30c3\:30af\:3002 *)
iDocPaletteModelLabel[] :=
  Which[
    ListQ[ClaudeCode`$ClaudeModel] && Length[ClaudeCode`$ClaudeModel] >= 2 &&
        StringQ[ClaudeCode`$ClaudeModel[[2]]],
      Module[{m = ClaudeCode`$ClaudeModel[[2]], parts},
        parts = StringSplit[m, "/"];
        If[Length[parts] >= 2, Last[parts], m]],
    StringQ[ClaudeCode`$ClaudeModel] && StringTrim[ClaudeCode`$ClaudeModel] === "",
      "Default",
    StringQ[ClaudeCode`$ClaudeModel] && StringContainsQ[ClaudeCode`$ClaudeModel, "opus"],
      "Opus",
    StringQ[ClaudeCode`$ClaudeModel] && StringContainsQ[ClaudeCode`$ClaudeModel, "sonnet"],
      "Sonnet",
    True,
      Switch[ClaudeCode`GetPaletteModel[],
        "opus", "Opus", "sonnet", "Sonnet", _, "Default"]
  ];

(* LMStudio \:7528 API \:30c8\:30fc\:30af\:30f3\:53d6\:5f97 (NBAccess \:7d4c\:7531) *)
iDocLMStudioAPIKey[url_String:"http://localhost:1234"] :=
  Module[{baseURL, k},
    baseURL = StringReplace[url,
      {RegularExpression["/v1/chat/completions$"] -> "",
       RegularExpression["/v1$"] -> "",
       RegularExpression["/$"] -> ""}];
    If[baseURL === "", baseURL = "http://localhost:1234"];
    k = Quiet @ Check[
      NBAccess`NBGetLocalLLMAPIKey["lmstudio", baseURL,
        PrivacySpec -> <|"AccessLevel" -> 1.0|>],
      Null];
    If[StringQ[k] && k =!= "", k, "lm-studio"]
  ];

(* LMStudio /v1/chat/completions \:3092\:540c\:671f\:547c\:3073\:51fa\:3057 (\:30c6\:30ad\:30b9\:30c8\:306e\:307f\:3001Vision \:975e\:5bfe\:5fdc) *)
iDocCallLMStudioText[prompt_String, spec_List] :=
  Module[{lmURL, lmModel, baseURL, apiKey, reqData, reqTmpFile, bodyBytes,
          resp, bytes, tmpFile, json, choices, msg, contentStr, strm, bodyStr},
    lmModel = spec[[2]];
    baseURL = If[Length[spec] >= 3 && StringQ[spec[[3]]] && StringTrim[spec[[3]]] =!= "",
      spec[[3]], "http://127.0.0.1:1234"];
    lmURL = If[StringEndsQ[baseURL, "/v1/chat/completions"],
      baseURL,
      If[StringEndsQ[baseURL, "/"],
        baseURL <> "v1/chat/completions",
        baseURL <> "/v1/chat/completions"]];
    apiKey = iDocLMStudioAPIKey[baseURL];
    reqData = <|
      "model" -> lmModel,
      "messages" -> {
        <|"role" -> "user", "content" -> prompt|>}|>;
    reqTmpFile = FileNameJoin[{$TemporaryDirectory,
      "doc_llm_req_" <> IntegerString[Round[AbsoluteTime[] * 1000]] <> "_" <>
      IntegerString[RandomInteger[{0, 999999}]] <> ".json"}];
    Quiet @ Export[reqTmpFile, reqData, "RawJSON"];
    bodyBytes = Quiet @ Check[ByteArray[BinaryReadList[reqTmpFile]], $Failed];
    Quiet @ DeleteFile[reqTmpFile];
    If[Head[bodyBytes] =!= ByteArray, Return[$Failed]];
    resp = Quiet[URLRead[
      HTTPRequest[lmURL, <|
        "Method" -> "POST",
        "Headers" -> {
          "Content-Type"  -> "application/json; charset=utf-8",
          "Authorization" -> "Bearer " <> apiKey},
        "Body" -> bodyBytes|>],
      TimeConstraint -> 300]];
    If[!MatchQ[resp, _HTTPResponse], Return[$Failed]];
    If[resp["StatusCode"] =!= 200, Return[$Failed]];
    bytes = Quiet @ Check[resp["BodyByteArray"], $Failed];
    If[Head[bytes] =!= ByteArray, Return[$Failed]];
    tmpFile = FileNameJoin[{$TemporaryDirectory,
      "doc_llm_resp_" <> IntegerString[Round[AbsoluteTime[] * 1000]] <> "_" <>
      IntegerString[RandomInteger[{0, 999999}]] <> ".json"}];
    Quiet[
      strm = OpenWrite[tmpFile, BinaryFormat -> True];
      BinaryWrite[strm, Normal[bytes]];
      Close[strm]];
    json = Quiet @ Check[Import[tmpFile, "RawJSON"], $Failed];
    Quiet @ DeleteFile[tmpFile];
    If[!AssociationQ[json], Return[$Failed]];
    choices = json["choices"];
    If[!ListQ[choices] || Length[choices] === 0, Return[$Failed]];
    msg = First[choices]["message"];
    If[!AssociationQ[msg], Return[$Failed]];
    contentStr = msg["content"];
    If[!StringQ[contentStr], Return[$Failed]];
    contentStr
  ];

(* 書き出し (Markdown / LaTeX / Word) の共通 LLM 呼び出し。
   2026-12-20 修正: 以前は $ClaudeModel が文字列のときしか反映されず、パレットが
   {provider, model} を設定する現在は Anthropic API の Sonnet 固定になっていた。セルの
   PrivacyLevel も見ていなかった。
   - PL <= 0.5: パレットで選んだモデル ($ClaudeModel)
   - PL > 0.5 : $ClaudePrivateModel (無ければ送らない)
   別のモデルへ黙って切り替えることはしない。失敗したら $Failed を返し、呼び出し側は元の文を残す。
   理由は $iDocLastLLMError、件数は $iDocLLMFailCount に残り、完了の表示に出る。 *)
$iDocLastLLMError = "";
$iDocLLMFailCount = 0;
(* 画像を渡せる provider。それ以外 (zai / kimi / Codex) にはセルの式を文字で渡す *)
$iDocImageProviders = {"claudecode", "anthropic", "openai", "lmstudio", "freetoken", "llamacpp"};
$iDocLocalProviders = {"lmstudio", "freetoken", "llamacpp"};
$iDocCodexProviders = {"chatgptcodex", "chatgpt-codex", "codex", "gptcodex"};

iDocSpecProvider[{p_String, ___}] := ToLowerCase[StringTrim[p]];
iDocSpecProvider[_] := "claudecode";

(* 送信先の決定。戻り値は {provider, model, ...} / Automatic ($ClaudeModel が文字列のとき)、
   送ってはいけないときは "Error: ..." *)
iDocRouteModel[pl_] :=
  Module[{highQ = ! TrueQ[pl <= 0.5], priv = ClaudeCode`$ClaudePrivateModel, spec, acc},
    If[highQ && ! (ListQ[priv] && Length[priv] >= 2),
      Return[iL["Error: 秘密セルの処理には $ClaudePrivateModel が必要です。",
        "Error: $ClaudePrivateModel is required for confidential cells."]]];
    spec = ClaudeCode`ClaudeResolvedModelSpec[If[highQ, priv, Automatic]];
    (* LAN 上のローカル LLM は接続先の距離で決まる上限と比べる (rule 107) *)
    acc = ClaudeCode`ClaudeLocalLLMAccessCheck[spec, pl];
    If[FailureQ[acc], Return["Error: " <> ToString[acc["Text"]]]];
    If[! TrueQ[NBAccess`NBModelCanHandleAccessLevel[spec, pl]],
      Return["Error: " <> iL["PrivacyLevel " <> ToString[pl] <> " のデータを " <>
          iDocSpecProvider[spec] <> " へ送信できません。",
        "cannot send PrivacyLevel " <> ToString[pl] <> " data to " <> iDocSpecProvider[spec] <> "."]]];
    spec
  ];

iDocLLMErrorQ[r_] := ! StringQ[r] || StringTrim[r] === "" ||
  StringStartsQ[StringTrim[r], "Error:" | "Error (" | "[ERROR]"];

iDocLLMFail[r_] := (
  $iDocLLMFailCount++;
  $iDocLastLLMError = Which[
    StringQ[r] && StringTrim[r] =!= "", StringTrim[r],
    MatchQ[r, _Failure], ToString[Quiet @ Check[r["Message"], r]],
    True, "Error: no response"];
  $Failed);

(* 同期の問い合わせを、書き出しているノートブックからの呼び出しとして行う
   (パレットのボタンの中では、課金 API の許可などがパレット自身の設定で判定されるため) *)
SetAttributes[iDocAsNotebook, HoldRest];
iDocAsNotebook[nb_, expr_] := ClaudeCode`Private`iClaudeWithCallNotebook[nb, expr];

iDocQueryText[text_String, spec_, nb_, pl_] :=
  Module[{prov = iDocSpecProvider[spec]},
    Which[
      prov === "lmstudio",
        Replace[iDocCallLMStudioText[text, spec], Except[_String] ->
          iL["Error: LM Studio から応答を取得できませんでした。", "Error: no response from LM Studio."]],
      (* 同期の ClaudeQuerySync には Codex の経路が無いので、ClaudeEval と同じ runner を使う *)
      MemberQ[$iDocCodexProviders, prov],
        Module[{dec = ClaudeCode`Private`iDecodeProviderResult[
            iDocAsNotebook[nb, ClaudeCode`Private`iRunChatgptCodexCLI[text,
              Sequence @@ If[Head[nb] === NotebookObject, {"Notebook" -> nb}, {}]]]]},
          If[AssociationQ[dec] && StringQ[Lookup[dec, "Response", None]],
            dec["Response"],
            "Error: " <> If[AssociationQ[dec], ToString[Lookup[dec, "Error", "Codex CLI"]], "Codex CLI"]]],
      True,
        iDocAsNotebook[nb, ClaudeCode`ClaudeQuerySync[text,
          "Model" -> spec, "PrivacyLevel" -> pl,
          "Fallback" -> TrueQ[ClaudeCode`GetPaletteFallback[]]]]]
  ];

(* prompt: 文字列、または {画像, 文字列}。cellText: 画像を渡せないモデルに代わりに渡すセルの式 *)
iDocCallLLM[prompt : (_String | _List), nb_:None, pl_:0.0, cellText_String:""] :=
  Module[{text, img, spec, prov, result},
    {text, img} = If[StringQ[prompt], {prompt, None},
      {SelectFirst[prompt, StringQ, ""], SelectFirst[prompt, ImageQ, None]}];
    spec = iDocRouteModel[pl];
    If[StringQ[spec], Return[iDocLLMFail[spec]]];
    prov = iDocSpecProvider[spec];
    result = If[! ImageQ[img],
      iDocQueryText[text, spec, nb, pl],
      If[MemberQ[$iDocImageProviders, prov],
        iDocAsNotebook[nb, ClaudeCode`ClaudeQueryBg[{text, img}, "Model" -> spec,
          "Fallback" -> TrueQ[ClaudeCode`GetPaletteFallback[]]]],
        "Error: " <> prov <> iL[" には画像を渡せません。", " cannot take images."]]];
    (* 画像を渡せない provider と、画像非対応のローカルモデル: 同じモデルに式を文字で渡す *)
    If[ImageQ[img] && iDocLLMErrorQ[result] && 0 < StringLength[cellText] <= 20000 &&
       (! MemberQ[$iDocImageProviders, prov] || MemberQ[$iDocLocalProviders, prov]),
      result = iDocQueryText[text <>
        "\nNOTE: The image cannot be attached for this model. Instead of the image, use this Mathematica box expression of the same cell:\n" <>
        cellText, spec, nb, pl]];
    If[iDocLLMErrorQ[result], iDocLLMFail[result], result]
  ];

(* セルの式 (画像の代わりに渡す文字列) *)
iDocCellExprText[nb_NotebookObject, cellIdx_Integer] :=
  Module[{expr = Quiet @ Check[NBAccess`NBCellRead[nb, cellIdx], $Failed]},
    If[MatchQ[expr, Cell[_, ___]], ToString[First[expr], InputForm], ""]];

(* 文献欄に使う文の PrivacyLevel: 文献の出どころのセル (Bibliography セルと資料を付けたセル) の最大 *)
iDocBibPrivacyLevel[nb_NotebookObject] :=
  Max[0.0, Table[
    If[NBAccess`NBCellStyle[nb, i] === "Bibliography" || iDocGetRefSources[nb, i] =!= {},
      NBAccess`NBCellPrivacyLevel[nb, i], 0.0],
    {i, NBAccess`NBCellCount[nb]}]];

(* 書き出し完了の表示に足す注記。LLM の失敗が無ければ "" *)
iDocLLMFailNote[] :=
  If[$iDocLLMFailCount > 0,
    iL[" (LLM の変換 " <> ToString[$iDocLLMFailCount] <> " 件は失敗し、元のままです: ",
       " (" <> ToString[$iDocLLMFailCount] <> " LLM conversions failed and were left as is: "] <>
      StringTake[First[StringSplit[$iDocLastLLMError, "\n"], ""], UpTo[100]] <> ")", ""];

(* ============================================================
   \:30a8\:30af\:30b9\:30dd\:30fc\:30c8: \:8a00\:8a9e\:691c\:51fa\:30fb\:7ffb\:8a33\:30d8\:30eb\:30d1\:30fc
   ============================================================ *)

(* ノートブックのエクスポート時の表示言語を検出する。
   翻訳表示中のセルが多数なら翻訳モード、そうでなければ原文モード。 *)
iDocDetectExportLanguage[nb_NotebookObject] :=
  Module[{nCells, transCount = 0, totalCount = 0, mode, showTrans},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      If[!iDocIsMetaCell[nb, i],
        mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode];
        showTrans = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagShowTranslation];
        If[StringQ[mode],
          totalCount++;
          If[TrueQ[showTrans], transCount++]]],
    {i, nCells}];
    If[totalCount > 0 && transCount > totalCount / 2,
      iDocTranslationTarget[],  (* 翻訳ターゲット言語 *)
      "source"]  (* 原文のまま *)
  ];

(* 文献タイトルを翻訳する（日本語→英語）。PDF コンテキストを参照して正確な英語タイトルを取得。 *)
iDocTranslateBibTitle[entry_Association, targetLang_String, nb_:None, pl_:0.0] :=
  Module[{title, pdfText, prompt, result},
    title = Lookup[entry, "Title", ""];
    If[!iDocContainsJapanese[title], Return[entry]];
    If[targetLang === "source", Return[entry]];

    (* PDF から英語タイトルを探す *)
    pdfText = If[StringQ[Lookup[entry, "FilePath", ""]] &&
      FileExistsQ[entry["FilePath"]],
      Quiet[Check[
        StringTake[Import[entry["FilePath"], "Plaintext"],
          Min[2000, StringLength[Import[entry["FilePath"], "Plaintext"]]]],
        ""]], ""];

    prompt = "Translate the following bibliographic reference title to English.\n" <>
      "If the reference is a thesis or dissertation, translate the title and add the type " <>
      "(e.g., 'Master's thesis' or 'PhD dissertation').\n" <>
      "If PDF text is provided, look for the English title in the text and use it exactly.\n\n" <>
      If[StringLength[pdfText] > 0,
        "PDF text (first pages, may contain the English title):\n" <>
        pdfText <> "\n\n", ""] <>
      "Author: " <> Lookup[entry, "Author", ""] <> "\n" <>
      "Japanese title: " <> title <> "\n\n" <>
      "CRITICAL: Output ONLY the English title, nothing else.";

    result = Quiet[iDocCallLLM[prompt, nb, pl]];
    If[StringQ[result] && StringLength[result] > 5 &&
       !iDocContainsJapanese[result],
      Join[entry, <|"Title" -> StringTrim[result]|>],
      entry]
  ];

(* 図キャプションをターゲット言語に翻訳する *)
iDocTranslateFigCaption[caption_String, targetLang_String, nb_:None, pl_:0.0] :=
  Module[{prompt, result},
    If[StringLength[caption] < 2, Return[caption]];
    (* 翻訳不要: ターゲットと同じ言語 *)
    If[targetLang === "source", Return[caption]];
    If[targetLang === "English" && !iDocContainsJapanese[caption], Return[caption]];
    If[targetLang =!= "English" && iDocContainsJapanese[caption], Return[caption]];

    prompt = "Translate the following figure caption to " <> targetLang <> ".\n" <>
      "Output ONLY the translated caption, nothing else.\n\n" <>
      "Caption: " <> caption;
    result = Quiet[iDocCallLLM[prompt, nb, pl]];
    If[StringQ[result] && StringLength[result] > 0,
      StringTrim[result], caption]
  ];

(* ============================================================
   エクスポート: 共通ヘルパー
   ============================================================ *)

(* ノートブック名（拡張子なし）を取得 *)
iDocNotebookBaseName[nb_NotebookObject] :=
  Module[{name},
    name = Quiet[NotebookFileName[nb]];
    If[StringQ[name],
      FileBaseName[name],
      "Untitled"]
  ];

(* 出力ディレクトリを作成して返す *)
iDocEnsureExportDir[nb_NotebookObject, suffix_String] :=
  Module[{dir, nbDir, baseName},
    nbDir = Quiet[NotebookDirectory[nb]];
    If[!StringQ[nbDir], Return[$Failed]];
    baseName = iDocNotebookBaseName[nb];
    dir = FileNameJoin[{nbDir, baseName <> "_" <> suffix}];
    If[!DirectoryQ[dir], CreateDirectory[dir]];
    dir
  ];

(* BoxData/TextData 内のインライン数式ボックスを TeX に変換する *)
(* FormBox は中身を取り出して変換する *)
iDocBoxToTeX[FormBox[content_, _]] := iDocBoxToTeX[content];

iDocBoxToTeX[box_] :=
  Quiet[Check[
    Module[{expr},
      expr = ToExpression[box, TraditionalForm, HoldForm];
      If[Head[expr] === HoldForm,
        ToString[TeXForm[ReleaseHold[expr]]],
        ToString[TeXForm[expr]]]],
    (* フォールバック: MakeBoxes → TeXForm が失敗する場合 *)
    With[{s = Quiet[ToString[box, InputForm]]},
      If[StringQ[s], s, "?"]]
  ]];

(* FormBox を TeX 文字列に変換 *)
iDocFormBoxToTeX[FormBox[content_, TraditionalForm]] :=
  iDocBoxToTeX[content];
iDocFormBoxToTeX[FormBox[content_, _]] :=
  iDocBoxToTeX[content];
iDocFormBoxToTeX[other_] := iDocBoxToTeX[other];

(* 単一の Box 要素 → TeX *)
iDocSingleBoxToTeX[s_String] := s;
iDocSingleBoxToTeX[FormBox[content_, _]] := iDocFormBoxToTeX[FormBox[content, TraditionalForm]];
iDocSingleBoxToTeX[Cell[BoxData[content_], "InlineFormula", ___]] := iDocBoxToTeX[content];
iDocSingleBoxToTeX[Cell[BoxData[content_], ___]] := iDocBoxToTeX[content];
iDocSingleBoxToTeX[StyleBox[content_, ___]] := iDocSingleBoxToTeX[content];
iDocSingleBoxToTeX[ButtonBox[content_, ___]] := iDocSingleBoxToTeX[content];
iDocSingleBoxToTeX[box_] := iDocBoxToTeX[box];

(* TextData 内の要素を走査して文字列 + TeX に変換 *)
iDocTextDataToString[text_String, format_String] := text;

iDocTextDataToString[TextData[elems_List], format_String] :=
  StringJoin[iDocElementToString[#, format] & /@ elems];

iDocTextDataToString[TextData[elem_], format_String] :=
  iDocElementToString[elem, format];

iDocTextDataToString[other_, _] :=
  If[StringQ[other], other, ToString[other, InputForm]];

(* 個別要素の変換 *)
iDocElementToString[s_String, _] := s;

(* インライン数式: FormBox *)
iDocElementToString[Cell[BoxData[FormBox[content_, TraditionalForm]], "InlineMath"|"InlineFormula", ___], format_String] :=
  Module[{tex = iDocFormBoxToTeX[FormBox[content, TraditionalForm]]},
    If[format === "markdown", "$" <> tex <> "$", "\\(" <> tex <> "\\)"]
  ];

iDocElementToString[Cell[BoxData[content_], "InlineMath"|"InlineFormula", ___], format_String] :=
  Module[{tex = iDocBoxToTeX[content]},
    If[format === "markdown", "$" <> tex <> "$", "\\(" <> tex <> "\\)"]
  ];

(* 一般的な InlineCell *)
iDocElementToString[Cell[BoxData[content_], opts___], format_String] :=
  Module[{tex = iDocBoxToTeX[content]},
    If[format === "markdown", "$" <> tex <> "$", "\\(" <> tex <> "\\)"]
  ];

(* StyleBox: ボールド、イタリック等 *)
iDocElementToString[StyleBox[content_, opts___], format_String] :=
  Module[{text = iDocSingleBoxToTeX[content], isBold, isItalic},
    isBold = MemberQ[{opts}, FontWeight -> "Bold" | Bold];
    isItalic = MemberQ[{opts}, FontSlant -> "Italic" | Italic];
    If[format === "markdown",
      If[isBold && isItalic, "***" <> text <> "***",
        If[isBold, "**" <> text <> "**",
          If[isItalic, "*" <> text <> "*", text]]],
      If[isBold, "\\textbf{" <> text <> "}",
        If[isItalic, "\\textit{" <> text <> "}", text]]]
  ];

(* FormBox（直接出現） *)
iDocElementToString[FormBox[content_, form_], format_String] :=
  Module[{tex = iDocFormBoxToTeX[FormBox[content, form]]},
    If[format === "markdown", "$" <> tex <> "$", "\\(" <> tex <> "\\)"]
  ];

(* ButtonBox (ハイパーリンク等) *)
iDocElementToString[ButtonBox[label_, ___, ButtonData -> {URL[url_], ___}, ___], format_String] :=
  If[format === "markdown",
    "[" <> iDocSingleBoxToTeX[label] <> "](" <> url <> ")",
    "\\href{" <> url <> "}{" <> iDocSingleBoxToTeX[label] <> "}"];

iDocElementToString[other_, format_String] :=
  Module[{tex = iDocSingleBoxToTeX[other]},
    If[StringQ[tex], tex, ""]
  ];

(* ============================================================
   エクスポート: 画像処理
   ============================================================ *)

(* セル内の画像種別を判定: "raster", "vector", "none" *)
iDocImageType[cellExpr_] :=
  Which[
    Length[Cases[cellExpr, _RasterBox, Infinity]] > 0, "raster",
    Length[Cases[cellExpr, _GraphicsBox | _Graphics3DBox, Infinity]] > 0, "vector",
    True, "none"
  ];

(* セル式に埋め込まれた RasterBox から、ピクセル数を保ったまま Image を復元する。
   ToBoxes[Image] 由来の RasterBox は範囲が {{0,h},{w,0}} (先頭行が上端)、
   Raster 由来は {{0,0},{w,h}} (先頭行が下端) なので、y の向きで行順を判定する。
   復元できなければ $Failed。 *)
iDocEmbeddedRasterImage[cellExpr_] :=
  Module[{rbs, rb, data, range, vals, img, flip},
    rbs = Cases[cellExpr, _RasterBox, Infinity];
    If[rbs === {}, Return[$Failed]];
    (* 最も大きいものを採用 *)
    rb = First[SortBy[rbs, -Times @@ Take[Dimensions[
      If[Head[#[[1]]] === CompressedData, Uncompress[#[[1]]], #[[1]]]], 2] &]];
    data = rb[[1]];
    If[Head[data] === CompressedData, data = Uncompress[data]];
    (* NotebookRead の結果では NumericArray になっていることが多い *)
    If[!(ListQ[data] || NumericArrayQ[data]) || Length[Dimensions[data]] < 2, Return[$Failed]];
    range = If[Length[rb] >= 2, rb[[2]], {{0, 0}, {1, 1}}];
    vals = If[Length[rb] >= 3, rb[[3]], Automatic];
    flip = !(MatchQ[range, {{_, y0_}, {_, y1_}} /; y0 > y1]);
    If[flip, data = Reverse[Normal[data]]];
    img = Quiet[Check[
      If[MatchQ[vals, {0, 255}], Image[data, "Byte"], Image[data]],
      $Failed]];
    If[ImageQ[img] && Min[ImageDimensions[img]] > 1, img, $Failed]];

(* セルの画像をファイルにエクスポートする。
   戻り値: エクスポートされたファイルパス、または $Failed *)
iDocExportCellImage[nb_NotebookObject, cellIdx_Integer, outDir_String,
    baseName_String] :=
  Module[{cellExpr, imgType, filePath, cell},
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    imgType = iDocImageType[cellExpr];
    Which[
      imgType === "raster",
        (* ラスター画像: セルに埋め込まれた画素データをそのままのピクセル数で PNG 出力する。
           (表示サイズを基準に Rasterize すると FE の表示倍率次第で 375px 程度に
            落ちてしまい印刷で読めなくなる 2026-08-17)。
           取り出せない場合のみ従来どおり Rasterize (300 DPI) にフォールバック。 *)
        filePath = FileNameJoin[{outDir, baseName <> ".png"}];
        If[FileExistsQ[filePath], Quiet[DeleteFile[filePath]]];
        Module[{img = iDocEmbeddedRasterImage[cellExpr]},
          If[ImageQ[img],
            Quiet[Check[Export[filePath, img, "PNG"], $Failed]]]];
        If[!FileExistsQ[filePath],
          NBAccess`NBCellRasterize[nb, cellIdx, filePath,
            ImageResolution -> 300]];
        If[FileExistsQ[filePath], filePath, $Failed],
      imgType === "vector",
        (* ベクター画像: PDF で出力 (ベクター品質維持) *)
        filePath = FileNameJoin[{outDir, baseName <> ".pdf"}];
        cell = Module[{c = iResolveExportCell[nb, cellIdx]},
          If[c === $Failed, Return[$Failed]]; c];
        (* まず NotebookRead の結果から Graphics 式を抽出して PDF Export を試みる *)
        Module[{graphics},
          graphics = Cases[cellExpr, g_Graphics | g_Graphics3D, Infinity];
          If[Length[graphics] > 0,
            Quiet[Export[filePath, First[graphics], "PDF"]],
            (* Graphics 式が直接取れない場合は FrontEnd 経由で PDF 化 *)
            Quiet[FrontEndExecute[
              FrontEnd`ExportPacket[cell, "PDF",
                GraphicsOutput -> "PDF",
                ImageResolution -> 300]]] /;
              False; (* FrontEnd`ExportPacket は戻り値処理が複雑なため、
                        代替として Rasterize → PDF を使う *)
            Quiet[Export[filePath, Rasterize[cell, ImageResolution -> 300], "PDF"]]]];
        (* フォールバック: PDF 出力に失敗した場合は PNG *)
        If[!FileExistsQ[filePath],
          filePath = FileNameJoin[{outDir, baseName <> ".png"}];
          Quiet[Export[filePath, Rasterize[cell, ImageResolution -> 300], "PNG"]]];
        If[FileExistsQ[filePath], filePath, $Failed],
      True,
        $Failed
    ]
  ];

(* セルオブジェクトを解決 (NBAccess`NBResolveCell へ委譲) *)
iResolveExportCell[nb_NotebookObject, cellIdx_Integer] :=
  NBAccess`NBResolveCell[nb, cellIdx];

(* ============================================================
   エクスポート: Input セル → コードブロック
   ============================================================ *)

iDocInputCellToCode[nb_NotebookObject, cellIdx_Integer, format_String] :=
  Module[{text},
    text = NBAccess`NBCellGetText[nb, cellIdx];
    If[!StringQ[text], text = NBAccess`NBCellReadInputText[nb, cellIdx]];
    If[!StringQ[text], Return[""]];
    If[format === "markdown",
      "```mathematica\n" <> text <> "\n```",
      "\\begin{lstlisting}[language=Mathematica]\n" <> text <> "\n\\end{lstlisting}"]
  ];

(* ============================================================
   エクスポート: Output セル処理
   ============================================================ *)

iDocOutputCellToExport[nb_NotebookObject, cellIdx_Integer, outDir_String,
    imgCounter_Integer, format_String, figTable_Association:<||>] :=
  Module[{cellExpr, hasImage, text, imgFile, imgName, figLabel, figCaption, figEntry},
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    hasImage = NBAccess`NBCellHasImage[cellExpr];
    If[hasImage,
      (* 図メタデータ取得 *)
      figLabel = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigLabel];
      figCaption = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigCaption];
      If[!StringQ[figLabel] || StringTrim[figLabel] === "",
        figLabel = "fig" <> ToString[imgCounter]];
      If[!StringQ[figCaption], figCaption = ""];
      figEntry = Lookup[figTable, figLabel, None];

      (* 画像をエクスポート (ラベルをファイル名に使用) *)
      imgFile = iDocExportCellImage[nb, cellIdx, outDir, figLabel];
      If[StringQ[imgFile],
        Module[{relPath = FileNameTake[imgFile], figNumStr},
          figNumStr = ToString[If[AssociationQ[figEntry],
            figEntry["Number"], imgCounter]];
          If[format === "markdown",
            "![" <>
              If[figCaption =!= "",
                "Figure " <> figNumStr <> ": " <> figCaption,
                "Figure " <> figNumStr] <>
              "](" <> relPath <> ")" <>
              "{#fig-" <> figLabel <> " width=100%}",
            (* LaTeX: figure 環境 *)
            iDocLaTeXFigureEnv[relPath, figCaption, figLabel,
              TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigFullPage]]]]],
        (* 画像エクスポート失敗: テキストにフォールバック *)
        text = NBAccess`NBCellGetText[nb, cellIdx];
        If[StringQ[text], text, ""]],
      (* テキストのみの Output *)
      text = NBAccess`NBCellGetText[nb, cellIdx];
      If[StringQ[text] && StringTrim[text] =!= "",
        If[format === "markdown",
          "```\n" <> text <> "\n```",
          "\\begin{verbatim}\n" <> text <> "\n\\end{verbatim}"],
        ""]
    ]
  ];

(* ============================================================
   エクスポート: インライン数式検出 & LLM 変換
   ============================================================ *)

(* セル式がインライン数式（FormBox/BoxData in TextData）を含むか判定する *)
iDocCellHasInlineMath[cellExpr_] :=
  Length[Cases[cellExpr,
    Cell[BoxData[___], ___] | FormBox[_, _],
    Infinity, 1]] > 0;

(* セルを画像キャプチャ + LLM でテキスト＋LaTeX 数式に変換する。
   セルの描画結果を画像として LLM に送り、テキスト部分はそのまま保持しつつ
   数式部分だけを LaTeX 表記に変換してもらう。 *)
iDocConvertMathCellViaLLM[nb_NotebookObject, cellIdx_Integer,
    plainText_String, format_String] :=
  Module[{cell, img, prompt, result, mathDelim},
    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell === $Failed, Return[plainText]];
    img = Quiet[Check[Rasterize[cell, ImageResolution -> 144], $Failed]];
    If[!ImageQ[img], Return[plainText]];

    mathDelim = If[format === "latex",
      {"\\(", "\\)"}, {"$", "$"}];

    prompt = "You are a LaTeX expert. The image shows a rendered Mathematica cell containing text with mathematical formulas.\n" <>
      "The plain text of this cell is: \"" <> plainText <> "\"\n\n" <>
      "Your task: Reproduce the text EXACTLY, but wrap all mathematical expressions in " <>
      mathDelim[[1]] <> "..." <> mathDelim[[2]] <> " delimiters with proper LaTeX notation.\n\n" <>
      "Rules:\n" <>
      "- Look at the IMAGE to identify mathematical expressions (the image shows the correct rendering)\n" <>
      "- Non-math text must be preserved EXACTLY as-is (including CJK characters)\n" <>
      "- Math expressions: use standard LaTeX (e.g., f(x) = 2x + b → " <> mathDelim[[1]] <> "f(x) = 2x + b" <> mathDelim[[2]] <> ")\n" <>
      "- Fractions: use \\frac{}{}, superscripts: ^{}, subscripts: _{}\n" <>
      "- Do NOT add any preamble, explanation, or LaTeX document structure\n" <>
      "- Do NOT use markdown code fences\n" <>
      "- Output ONLY the converted text, starting from the first character\n";

    result = Quiet[iDocCallLLM[{img, prompt}, nb,
      NBAccess`NBCellPrivacyLevel[nb, cellIdx], iDocCellExprText[nb, cellIdx]]];
    If[StringQ[result] && StringLength[result] > 0 &&
       !StringStartsQ[result, "Error"] &&
       !StringStartsQ[result, "[ERROR]"],
      (* マークダウンコードフェンス除去 *)
      result = StringReplace[result,
        RegularExpression["^\\s*```[a-z]*\\s*\\n?"] -> ""];
      result = StringReplace[result,
        RegularExpression["\\n?\\s*```\\s*$"] -> ""];
      StringTrim[result],
      plainText]
  ];

(* ============================================================
   エクスポート: ディスプレイ数式セル (DisplayFormula 等)
   ============================================================ *)

iDocDisplayMathToExport[nb_NotebookObject, cellIdx_Integer, format_String] :=
  Module[{cellExpr, content, tex, cell, img, prompt, result},
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[cellExpr === $Failed, Return[""]];
    (* まずプログラム的変換を試みる *)
    content = cellExpr /. Cell[c_, ___] :> c;
    If[Head[content] === BoxData, content = First[content]];
    tex = iDocBoxToTeX[content];
    (* RowBox/FormBox 等の Box 式が残っていたら LLM にフォールバック *)
    If[!StringContainsQ[tex, "Box["],
      Return[If[format === "markdown",
        "\n$$\n" <> tex <> "\n$$\n",
        "\n\\[\n" <> tex <> "\n\\]\n"]]];
    (* LLM フォールバック: セルを画像キャプチャして変換 *)
    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell === $Failed, Return[""]];
    img = Quiet[Check[Rasterize[cell, ImageResolution -> 144], $Failed]];
    If[!ImageQ[img], Return[""]];
    prompt = "The image shows a mathematical formula rendered in Mathematica.\n" <>
      "Convert it to LaTeX notation.\n" <>
      "Rules:\n" <>
      "- Output ONLY the LaTeX math content (no delimiters, no \\[ \\], no $)\n" <>
      "- Use standard LaTeX: \\frac, ^{}, _{}, \\sum, \\int, etc.\n" <>
      "- Do NOT add any explanation or preamble\n";
    result = Quiet[iDocCallLLM[{img, prompt}, nb,
      NBAccess`NBCellPrivacyLevel[nb, cellIdx], iDocCellExprText[nb, cellIdx]]];
    If[StringQ[result] && StringLength[result] > 0 &&
       !StringStartsQ[result, "Error"],
      result = StringReplace[result,
        RegularExpression["^\\s*```[a-z]*\\s*\\n?"] -> ""];
      result = StringReplace[result,
        RegularExpression["\\n?\\s*```\\s*$"] -> ""];
      tex = StringTrim[result]];
    If[format === "markdown",
      "\n$$\n" <> tex <> "\n$$\n",
      "\n\\[\n" <> tex <> "\n\\]\n"]
  ];

(* ============================================================
   エクスポート: テキストセル処理
   ============================================================ *)

iDocTextCellToExport[nb_NotebookObject, cellIdx_Integer, format_String,
    styleRemap_Association:<||>] :=
  Module[{style, cellExpr, content, text, level},
    style = NBAccess`NBCellStyle[nb, cellIdx];
    (* Directive で指定されたスタイル読み替えを適用 *)
    style = Lookup[styleRemap, style, style];
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[cellExpr === $Failed, Return[""]];

    (* セル内容を取得 *)
    content = cellExpr /. Cell[c_, ___] :> c;

    (* テキスト変換 *)
    text = Which[
      StringQ[content],
        content,
      Head[content] === TextData,
        Module[{converted},
          converted = iDocTextDataToString[content, format];
          (* Box 式が残っていたらセル画像 + LLM で変換 *)
          If[StringQ[converted] && StringContainsQ[converted, "Box["],
            Module[{plain = NBAccess`NBCellGetText[nb, cellIdx]},
              If[StringQ[plain],
                converted = iDocConvertMathCellViaLLM[nb, cellIdx, plain, format]]];
          ];
          converted],
      Head[content] === BoxData,
        (* 数式セル *)
        Module[{tex = iDocBoxToTeX[First[content]]},
          (* Box 式が残っていたら LLM にフォールバック *)
          If[StringContainsQ[tex, "Box["],
            Module[{plain = NBAccess`NBCellGetText[nb, cellIdx]},
              If[StringQ[plain],
                Return[iDocConvertMathCellViaLLM[nb, cellIdx, plain, format]]]]];
          If[format === "markdown",
            "$" <> tex <> "$",
            "\\(" <> tex <> "\\)"]],
      True,
        NBAccess`NBCellGetText[nb, cellIdx]
    ];
    If[!StringQ[text], text = ""];

    (* スタイルに応じたフォーマット *)
    Switch[style,
      "Title",
        If[format === "markdown", "# " <> text, "\\title{" <> text <> "}"],
      "Subtitle",
        If[format === "markdown", "## " <> text, "\\subtitle{" <> text <> "}"],
      "Chapter",
        If[format === "markdown", "# " <> text, "\\chapter{" <> text <> "}"],
      "Section",
        If[format === "markdown", "## " <> text, "\\section{" <> text <> "}"],
      "Subsection",
        If[format === "markdown", "### " <> text, "\\subsection{" <> text <> "}"],
      "Subsubsection",
        If[format === "markdown", "#### " <> text, "\\subsubsection{" <> text <> "}"],
      "Item",
        If[format === "markdown", "- " <> text, "%%ITEMIZE%%\\item " <> text],
      "Subitem",
        If[format === "markdown", "  - " <> text, "%%SUBITEMIZE%%  \\item " <> text],
      "ItemNumbered",
        If[format === "markdown", "1. " <> text, "%%ENUMERATE%%\\item " <> text],
      "SubitemNumbered",
        If[format === "markdown", "   1. " <> text, "%%SUBENUMERATE%%  \\item " <> text],
      "DisplayFormula" | "DisplayFormulaNumbered",
        iDocDisplayMathToExport[nb, cellIdx, format],
      _,
        text
    ]
  ];

(* ============================================================
   エクスポート: メイン関数
   ============================================================ *)

(* 単一セルをエクスポート文字列に変換 *)
iDocCellToExport[nb_NotebookObject, cellIdx_Integer, outDir_String,
    imgCounter_Integer, format_String,
    figTable_Association:<||>, bibTable_Association:<||>,
    styleRemap_Association:<||>, exportLang_String:"source"] :=
  Module[{style, cellExpr, hasImage, result, mode, showTrans,
          figLabel, figCaption, figEntry},
    style = NBAccess`NBCellStyle[nb, cellIdx];

    (* Note/Dictionary/Directive/Bibliography セルはスキップ *)
    If[iDocIsMetaCell[nb, cellIdx], Return[{Null, imgCounter}]];

    (* Export 除外フラグが設定されたセルはスキップ *)
    If[TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagExcludeExport]],
      Return[{Null, imgCounter}]];

    (* ドキュメントモード確認: idea モードならパラグラフ版を使う *)
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    If[mode === "idea",
      Module[{para = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagAlternate]},
        If[StringQ[para] && StringTrim[para] =!= "",
          para = iDocResolveReferences[para, figTable, bibTable, format];
          Return[{para, imgCounter}]]]];

    (* === 全セルタイプ共通: 画像を含むセルは先に図として出力 === *)
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    hasImage = NBAccess`NBCellHasImage[cellExpr];
    If[hasImage,
      figLabel = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigLabel];
      figCaption = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigCaption];
      If[!StringQ[figLabel] || StringTrim[figLabel] === "",
        figLabel = "fig" <> ToString[imgCounter]];
      If[!StringQ[figCaption], figCaption = ""];
      (* 翻訳モード: 保存済みの翻訳キャプション (figCaptionTranslation) があればそれを使い、
         なければ LLM でターゲット言語に翻訳 *)
      If[figCaption =!= "" && exportLang =!= "source",
        Module[{ct = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigCaptionTranslation]},
          figCaption = If[StringQ[ct] && StringTrim[ct] =!= "", ct,
            iDocTranslateFigCaption[figCaption, exportLang, nb,
              NBAccess`NBCellPrivacyLevel[nb, cellIdx]]]]];
      figEntry = Lookup[figTable, figLabel, None];
      Module[{imgFile, figOut, textPart = ""},
        (* 翻訳モードで原語図を表示中なら、保存済みの翻訳版の図を書き出す *)
        showTrans = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation];
        imgFile = If[exportLang =!= "source" && !TrueQ[showTrans] &&
            iDocFigureTranslationCellQ[nb, cellIdx],
          iDocExportTranslatedFigureImage[nb, cellIdx, outDir, figLabel],
          iDocExportCellImage[nb, cellIdx, outDir, figLabel]];
        If[StringQ[imgFile],
          Module[{relPath = FileNameTake[imgFile], figNumStr},
            figNumStr = ToString[If[AssociationQ[figEntry],
              figEntry["Number"], imgCounter]];
            figOut = If[format === "markdown",
              (* Pandoc 互換形式: ![caption](file){#fig-label} *)
              "![" <>
                If[figCaption =!= "",
                  "Figure " <> figNumStr <> ": " <> figCaption,
                  "Figure " <> figNumStr] <>
                "](" <> relPath <> ")" <>
                "{#fig-" <> figLabel <> " width=100%}",
              (* LaTeX *)
              iDocLaTeXFigureEnv[relPath, figCaption, figLabel,
                TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigFullPage]]]];
            (* テキスト系セルなら本文テキストも出力 *)
            If[MemberQ[{"Text", "Section", "Subsection", "Subsubsection",
                        "Title", "Subtitle", "Chapter", "Item", "Subitem",
                        "ItemNumbered", "SubitemNumbered"}, style],
              textPart = iDocTextCellToExport[nb, cellIdx, format, styleRemap];
              textPart = iDocResolveReferences[textPart, figTable, bibTable, format]];
            Return[{If[textPart =!= "", textPart <> "\n\n" <> figOut, figOut],
              imgCounter + 1}]],
          (* 画像エクスポート失敗 → 通常処理にフォールスルー *)
          Null]]];

    (* スタイルに応じた処理 (画像なしセル) *)
    Which[
      (* Input セル → コードブロック *)
      style === "Input",
        {iDocInputCellToCode[nb, cellIdx, format], imgCounter},

      (* Output/Print セル → テキスト出力 (画像は上で処理済み) *)
      MemberQ[{"Output", "Print", "Message", "Echo"}, style],
        Module[{text = NBAccess`NBCellGetText[nb, cellIdx]},
          If[StringQ[text] && StringTrim[text] =!= "",
            {If[format === "markdown",
              "```\n" <> text <> "\n```",
              "\\begin{verbatim}\n" <> text <> "\n\\end{verbatim}"], imgCounter},
            {Null, imgCounter}]],

      (* DisplayFormula 等 *)
      MemberQ[{"DisplayFormula", "DisplayFormulaNumbered"}, style],
        {iDocDisplayMathToExport[nb, cellIdx, format], imgCounter},

      (* テキスト系セル (画像は上で処理済み) *)
      MemberQ[{"Title", "Subtitle", "Chapter", "Section", "Subsection",
               "Subsubsection", "Text", "Item", "Subitem",
               "ItemNumbered", "SubitemNumbered", "ItemParagraph",
               "SubitemParagraph"}, style],
        Module[{text = iDocTextCellToExport[nb, cellIdx, format, styleRemap]},
          text = iDocResolveReferences[text, figTable, bibTable, format];
          {text, imgCounter}],

      (* それ以外: スキップ *)
      True,
        {Null, imgCounter}
    ]
  ];

(* Markdown エクスポート *)

DocExportMarkdown[nb_NotebookObject, opts:OptionsPattern[]] :=
  Module[{outDir, nCells, lines = {}, imgCounter = 1,
          result, line, outFile, baseName, figTable, bibTable, bibLines,
          styleRemap, exportLang, mathFmt, mathCount = 0},
    $iDocLLMFailCount = 0; $iDocLastLLMError = "";
    mathFmt = TrueQ[OptionValue["MathFormat"]];
    outDir = iDocEnsureExportDir[nb, "md"];
    If[outDir === $Failed,
      MessageDialog[iL[
        "ノートブックのディレクトリを取得できません。\n先にノートブックを保存してください。",
        "Cannot get notebook directory.\nPlease save the notebook first."]];
      Return[$Failed]];
    baseName = iDocNotebookBaseName[nb];
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];

    (* エクスポート言語を検出 *)
    exportLang = iDocDetectExportLanguage[nb];

    (* 図テーブル・参考文献・スタイル読み替えを構築 *)
    figTable = iDocBuildFigureTable[nb];
    bibTable = iDocCollectBibliography[nb];
    styleRemap = iDocParseStyleRemap[nb];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["Markdown エクスポート中...", "Exporting Markdown..."]];

    Do[
      Quiet[CurrentValue[nb, WindowStatusArea] =
        If[mathFmt,
          iL["エクスポート中 (数式最適化): ", "Exporting (math): "] <>
            ToString[i] <> "/" <> ToString[nCells],
          iL["エクスポート中: ", "Exporting: "] <>
            ToString[i] <> "/" <> ToString[nCells]]];
      {line, imgCounter} = iDocCellToExport[nb, i, outDir, imgCounter, "markdown",
        figTable, bibTable, styleRemap, exportLang];
      If[line =!= Null && StringQ[line] && StringTrim[line] =!= "",
        (* 数式最適化: テキスト行のみ対象 *)
        If[mathFmt &&
           !StringStartsQ[line, "```"] &&
           !StringStartsQ[line, "!["] &&
           !StringStartsQ[line, "$$"] &&
           StringLength[line] > 20,
          line = iDocLaTeXifyMath[line,
            iDocExtractCellPDFContext[nb, i], nb,
            NBAccess`NBCellPrivacyLevel[nb, i]];
          mathCount++];
        AppendTo[lines, line]],
    {i, nCells}];

    If[mathFmt && mathCount > 0,
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL[ToString[mathCount] <> " セルの数式を最適化しました。",
           ToString[mathCount] <> " cells math-formatted."]]];

    (* 参考文献セクションの出力: Bibliography セル + refSources を統合 *)
    Module[{bibFromRefs, mergedBib = bibTable},
      bibFromRefs = iDocBuildBibFromRefSources[nb];
      Do[If[!KeyExistsQ[mergedBib, key], mergedBib[key] = bibFromRefs[key]],
        {key, Keys[bibFromRefs]}];
      (* 翻訳モードなら日本語タイトルを翻訳 *)
      If[exportLang =!= "source",
        With[{bibPL = iDocBibPrivacyLevel[nb]},
          Do[mergedBib[key] = iDocTranslateBibTitle[mergedBib[key], exportLang, nb, bibPL],
            {key, Keys[mergedBib]}]]];
      If[Length[mergedBib] > 0,
        bibLines = {"## References\n"};
        Do[
          AppendTo[bibLines,
            "- <a id=\"ref-" <> key <> "\"></a>" <>
            mergedBib[key]["Author"] <> " (" <> mergedBib[key]["Year"] <> "). " <>
            mergedBib[key]["Title"] <> "."],
        {key, Keys[mergedBib]}];
        AppendTo[lines, StringRiffle[bibLines, "\n"]]]];

    (* ファイル出力 *)
    outFile = FileNameJoin[{outDir, baseName <> ".md"}];
    Export[outFile, StringRiffle[lines, "\n\n"], "Text", CharacterEncoding -> "UTF-8"];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["Markdown エクスポート完了: " <> outFile,
         "Markdown export complete: " <> outFile] <> iDocLLMFailNote[]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {If[$iDocLLMFailCount > 0, 15, 5]}];

    outFile
  ];

(* LaTeX リスト環境の統合ポストプロセッサ。
   連続する %%ITEMIZE%%\item 行を \begin{itemize}...\end{itemize} にまとめる。 *)
iDocPostProcessLaTeXLists[text_String] :=
  Module[{lines, result = {}, i = 1, n, envTag, envName, block},
    lines = StringSplit[text, "\n"];
    n = Length[lines];
    While[i <= n,
      Which[
        StringStartsQ[lines[[i]], "%%ITEMIZE%%"],
          (* 連続する ITEMIZE 行を収集 *)
          block = {"\\begin{itemize}"};
          While[i <= n && StringStartsQ[lines[[i]], "%%ITEMIZE%%"],
            AppendTo[block,
              StringReplace[lines[[i]], "%%ITEMIZE%%" -> ""]];
            i++];
          AppendTo[block, "\\end{itemize}"];
          AppendTo[result, StringRiffle[block, "\n"]],
        StringStartsQ[lines[[i]], "%%SUBITEMIZE%%"],
          block = {"\\begin{itemize}"};
          While[i <= n && StringStartsQ[lines[[i]], "%%SUBITEMIZE%%"],
            AppendTo[block,
              StringReplace[lines[[i]], "%%SUBITEMIZE%%" -> ""]];
            i++];
          AppendTo[block, "\\end{itemize}"];
          AppendTo[result, StringRiffle[block, "\n"]],
        StringStartsQ[lines[[i]], "%%ENUMERATE%%"],
          block = {"\\begin{enumerate}"};
          While[i <= n && StringStartsQ[lines[[i]], "%%ENUMERATE%%"],
            AppendTo[block,
              StringReplace[lines[[i]], "%%ENUMERATE%%" -> ""]];
            i++];
          AppendTo[block, "\\end{enumerate}"];
          AppendTo[result, StringRiffle[block, "\n"]],
        StringStartsQ[lines[[i]], "%%SUBENUMERATE%%"],
          block = {"\\begin{enumerate}"};
          While[i <= n && StringStartsQ[lines[[i]], "%%SUBENUMERATE%%"],
            AppendTo[block,
              StringReplace[lines[[i]], "%%SUBENUMERATE%%" -> ""]];
            i++];
          AppendTo[block, "\\end{enumerate}"];
          AppendTo[result, StringRiffle[block, "\n"]],
        True,
          AppendTo[result, lines[[i]]];
          i++
      ]];
    StringRiffle[result, "\n"]
  ];

(* LaTeX エクスポート *)

(* ============================================================
   LaTeX サニタイズ (決定的変換, LLM 不使用)  2026-08-17

   ノートブック本文をそのまま .tex に書き出すと、
     - Unicode の数学記号 (₁ ⁵ ℤ γ ∈ → × ⌈ ∎ …) が pLaTeX / pdfLaTeX で
       「Missing character」や「Not two-byte family」になる
     - _ ^ # % & { } などが特殊文字として解釈され「Missing $ inserted」等になる
   ため、エクスポート時に以下を決定的に行う。
     1. \cite{} \ref{} \figurename~\ref{} \label{} と既存の $...$ / \(...\) は保護し、URL は \url{} にする
     2. 本文をトークンに分け、変数・式の部分 (英字 1 字の変数, ギリシャ文字, 上付き・下付き,
        数学記号, 中身が式の括弧 (c, e) / (SSR)* / {0, 1}, 関数適用 Per(P) 等) だけを $...$ で囲み、
        Unicode 記号を LaTeX 数式コマンドへ変換する (判定規則は iDocTeXFreeText)。
        2026-10-07 改訂: 旧版は和文で区切った英数字の塊ごとに「1 字か = _ ^ を含むか」で判定して
        いたため、R, L, S / (c, e) / c' / B - A / (SSR)* / Per(P) を取りこぼし、
        σ(t) = {(鋭角; …)} のように和文をまたぐ式の括弧を壊していた
     3. 数式でない部分は特殊文字をエスケープし、× ° ± “ ” – … 等を置換
   ============================================================ *)

(* --- 文字テーブル (\:XXXX 表記で記す。ファイル文字コードに依存しない) --- *)
$iDocTeXSubscriptMap = <|
  "\:2080" -> "0", "\:2081" -> "1", "\:2082" -> "2", "\:2083" -> "3", "\:2084" -> "4",
  "\:2085" -> "5", "\:2086" -> "6", "\:2087" -> "7", "\:2088" -> "8", "\:2089" -> "9",
  "\:208a" -> "+", "\:208b" -> "-", "\:208c" -> "=", "\:208d" -> "(", "\:208e" -> ")",
  "\:2090" -> "a", "\:2091" -> "e", "\:2092" -> "o", "\:2093" -> "x", "\:2095" -> "h",
  "\:2096" -> "k", "\:2097" -> "l", "\:2098" -> "m", "\:2099" -> "n", "\:209a" -> "p",
  "\:209b" -> "s", "\:209c" -> "t", "\:1d62" -> "i", "\:2c7c" -> "j", "\:1d63" -> "r",
  "\:1d64" -> "u", "\:1d65" -> "v", "\:1d66" -> "\\beta", "\:1d67" -> "\\gamma",
  "\:1d68" -> "\\rho", "\:1d69" -> "\\varphi", "\:1d6a" -> "\\chi"|>;

$iDocTeXSuperscriptMap = <|
  "\:2070" -> "0", "\:00b9" -> "1", "\:00b2" -> "2", "\:00b3" -> "3", "\:2074" -> "4",
  "\:2075" -> "5", "\:2076" -> "6", "\:2077" -> "7", "\:2078" -> "8", "\:2079" -> "9",
  "\:207a" -> "+", "\:207b" -> "-", "\:207c" -> "=", "\:207d" -> "(", "\:207e" -> ")",
  "\:207f" -> "n", "\:2071" -> "i", "\:02b3" -> "r", "\:1d40" -> "T", "\:1d48" -> "d",
  "\:1d4f" -> "k", "\:1d50" -> "m", "\:1d56" -> "p", "\:1d57" -> "t", "\:1d58" -> "u",
  "\:1d5b" -> "v", "\:02e3" -> "x", "\:02b8" -> "y", "\:1da2" -> "z", "\:1d43" -> "a",
  "\:1d47" -> "b", "\:1d9c" -> "c", "\:1d49" -> "e", "\:1da0" -> "f", "\:1d4d" -> "g",
  "\:02b0" -> "h", "\:02b2" -> "j", "\:02e1" -> "l", "\:1d52" -> "o", "\:02e2" -> "s",
  "\:02b7" -> "w", "\:00b0" -> "\\circ"|>;

(* 数式モードでの Unicode 記号 → LaTeX。末尾の空白は後続文字との連結防止 *)
$iDocTeXMathSymbolMap = <|
  "\:2208" -> "\\in ", "\:2209" -> "\\notin ", "\:220b" -> "\\ni ",
  "\:2261" -> "\\equiv ", "\:2260" -> "\\neq ", "\:2264" -> "\\le ", "\:2265" -> "\\ge ",
  "\:2266" -> "\\le ", "\:2267" -> "\\ge ", "\:2248" -> "\\approx ", "\:2243" -> "\\simeq ",
  "\:2245" -> "\\cong ", "\:221d" -> "\\propto ", "\:226a" -> "\\ll ", "\:226b" -> "\\gg ",
  "\:2192" -> "\\to ", "\:2190" -> "\\leftarrow ", "\:2194" -> "\\leftrightarrow ",
  "\:21a6" -> "\\mapsto ", "\:21d2" -> "\\Rightarrow ", "\:21d0" -> "\\Leftarrow ",
  "\:21d4" -> "\\Leftrightarrow ", "\:27fa" -> "\\iff ", "\:27f9" -> "\\Longrightarrow ",
  "\:2218" -> "\\circ ", "\:00d7" -> "\\times ", "\:00b7" -> "\\cdot ", "\:22c5" -> "\\cdot ",
  "\:2217" -> "\\ast ", "\:2026" -> "\\ldots ", "\:22ef" -> "\\cdots ", "\:22ee" -> "\\vdots ",
  "\:2308" -> "\\lceil ", "\:2309" -> "\\rceil ", "\:230a" -> "\\lfloor ", "\:230b" -> "\\rfloor ",
  "\:2124" -> "\\mathbb{Z}", "\:211d" -> "\\mathbb{R}", "\:2115" -> "\\mathbb{N}",
  "\:211a" -> "\\mathbb{Q}", "\:2102" -> "\\mathbb{C}",
  "\:220e" -> "\\blacksquare ", "\:25a0" -> "\\blacksquare ", "\:25a1" -> "\\square ",
  "\:2220" -> "\\angle ", "\:00b1" -> "\\pm ", "\:2213" -> "\\mp ", "\:00b0" -> "^{\\circ}",
  "\:2032" -> "'", "\:2033" -> "''", "\:2034" -> "'''", "\:221a" -> "\\sqrt ", "\:2113" -> "\\ell ",
  "\:221e" -> "\\infty ", "\:2200" -> "\\forall ", "\:2203" -> "\\exists ", "\:2205" -> "\\emptyset ",
  "\:2282" -> "\\subset ", "\:2286" -> "\\subseteq ", "\:2283" -> "\\supset ", "\:2287" -> "\\supseteq ",
  "\:222a" -> "\\cup ", "\:2229" -> "\\cap ", "\:2227" -> "\\wedge ", "\:2228" -> "\\vee ",
  "\:00ac" -> "\\neg ", "\:2211" -> "\\sum ", "\:220f" -> "\\prod ", "\:222b" -> "\\int ",
  "\:2202" -> "\\partial ", "\:2207" -> "\\nabla ", "\:2225" -> "\\parallel ", "\:22a5" -> "\\perp ",
  "\:2013" -> "\\text{--}", "\:2014" -> "\\text{---}", "\:2212" -> "-", "\:00a0" -> " ",
  "\:2018" -> "`", "\:2019" -> "'", "\:201c" -> "``", "\:201d" -> "''",
  "\:03b1" -> "\\alpha ", "\:03b2" -> "\\beta ", "\:03b3" -> "\\gamma ", "\:03b4" -> "\\delta ",
  "\:03b5" -> "\\varepsilon ", "\:03f5" -> "\\epsilon ", "\:03b6" -> "\\zeta ", "\:03b7" -> "\\eta ",
  "\:03b8" -> "\\theta ", "\:03d1" -> "\\vartheta ", "\:03b9" -> "\\iota ", "\:03ba" -> "\\kappa ",
  "\:03bb" -> "\\lambda ", "\:03bc" -> "\\mu ", "\:03bd" -> "\\nu ", "\:03be" -> "\\xi ",
  "\:03c0" -> "\\pi ", "\:03c1" -> "\\rho ", "\:03c3" -> "\\sigma ", "\:03c2" -> "\\varsigma ",
  "\:03c4" -> "\\tau ", "\:03c5" -> "\\upsilon ", "\:03c6" -> "\\varphi ", "\:03d5" -> "\\phi ",
  "\:03c7" -> "\\chi ", "\:03c8" -> "\\psi ", "\:03c9" -> "\\omega ",
  "\:0393" -> "\\Gamma ", "\:0394" -> "\\Delta ", "\:0398" -> "\\Theta ", "\:039b" -> "\\Lambda ",
  "\:039e" -> "\\Xi ", "\:03a0" -> "\\Pi ", "\:03a3" -> "\\sum ", "\:03a6" -> "\\Phi ",
  "\:03a8" -> "\\Psi ", "\:03a9" -> "\\Omega ", "\:03a5" -> "\\Upsilon "|>;

(* テキストモードでの置換 (数式でない Latin 部分) *)
$iDocTeXTextSymbolMap = <|
  "\:00d7" -> "$\\times$", "\:00b0" -> "$^{\\circ}$", "\:00b1" -> "$\\pm$",
  "\:2026" -> "\\ldots{}", "\:2013" -> "--", "\:2014" -> "---", "\:2212" -> "-",
  "\:2018" -> "`", "\:2019" -> "'", "\:201c" -> "``", "\:201d" -> "''", "\:00a0" -> "~",
  "\:00e4" -> "\\\"a", "\:00f6" -> "\\\"o", "\:00fc" -> "\\\"u", "\:00c4" -> "\\\"A",
  "\:00d6" -> "\\\"O", "\:00dc" -> "\\\"U", "\:00e9" -> "\\'e", "\:00e8" -> "\\`e",
  "\:00ea" -> "\\^e", "\:00eb" -> "\\\"e", "\:00e1" -> "\\'a", "\:00e0" -> "\\`a",
  "\:00e2" -> "\\^a", "\:00ed" -> "\\'i", "\:00f3" -> "\\'o", "\:00fa" -> "\\'u",
  "\:00f1" -> "\\~n", "\:00e7" -> "\\c{c}", "\:00f8" -> "\\o{}", "\:00e5" -> "\\aa{}",
  "\:00c9" -> "\\'E", "\:00df" -> "\\ss{}", "\:0142" -> "\\l{}", "\:0141" -> "\\L{}",
  "\:00b7" -> "$\\cdot$", "\:2032" -> "$'$"|>;

(* 数式検出で演算子として扱う ASCII 文字 (\:2212 も演算子扱い) *)
$iDocTeXASCIIOps = {"=", "+", "-", "*", "/", "<", ">", "|", "^", "_", "~", "!", "'"};

(* 数式中で \mathrm 等として通す英字語 (英単語とみなさない) *)
$iDocTeXMathWords = {"cos", "sin", "tan", "cot", "sec", "csc", "exp", "log", "ln",
  "max", "min", "sup", "inf", "lim", "det", "dim", "gcd", "arg", "sinh", "cosh", "tanh",
  "mod", "id", "deg", "ker", "tr", "sgn", "lcm", "cor", "supp", "diam", "dist", "card"};

(* 大文字だけの語でも数式にしない略語 *)
$iDocTeXAcronymStoplist = {"CA", "PCA", "AI", "CPU", "GPU", "PDF", "URL", "API", "LLM",
  "DNA", "RNA", "USB", "OK"};

(* 英文の機能語 (これを含む括弧は数式にしない) *)
$iDocTeXEnglishStopwords = {"an", "the", "and", "or", "of", "to", "in", "on", "at", "by",
  "for", "with", "from", "as", "is", "are", "be", "if", "then", "where", "when", "which",
  "that", "this", "see", "also", "not", "all", "any", "each", "every", "some", "we", "it",
  "its", "has", "have", "can", "may", "iff", "such", "than", "into", "over", "under", "only",
  "cf", "eg", "ie", "etc", "resp"};

(* 段落単位の文脈 (iDocLaTeXSanitizeText が Block で設定する)
   $iDocTeXEnglishMode  : 段落に和文が無い (英文)。冠詞 a / I / 文頭の A を変数にしない
   $iDocTeXVarLetters   : 段落内で単独の変数として現れる大文字 (BC, SSR 等の判定用)
   $iDocTeXRIsVar       : R が単独の変数として使われている (R² を \mathbb{R}^2 にしない)
   $iDocTeXConservative : 文献欄など。単独の英字 1 文字は演算子に隣接するときだけ数式 *)
$iDocTeXEnglishMode = False;
$iDocTeXVarLetters = {};
$iDocTeXRIsVar = False;
$iDocTeXConservative = False;

(* CJK 文字判定 (和文・全角記号は LaTeX 上そのまま通す) *)
iDocTeXCJKCodeQ[c_Integer] :=
  (12288 <= c <= 12351) || (12352 <= c <= 12543) || (12784 <= c <= 12799) ||
  (12800 <= c <= 13311) || (13312 <= c <= 19903) || (19968 <= c <= 40959) ||
  (63744 <= c <= 64255) || (65280 <= c <= 65519) || (11904 <= c <= 12245) ||
  (131072 <= c <= 195103);

(* \cite / \label / \ref のキーを ASCII のみに正規化 (CJKutf8 のアクティブ文字や空白対策) *)
iDocLaTeXSafeKey[key_String] :=
  Module[{s = StringTrim[key]},
    s = StringReplace[s, RegularExpression["\\s+"] -> "-"];
    s = StringJoin[Map[
      Function[ch,
        Module[{c = First[ToCharacterCode[ch]]},
          If[(48 <= c <= 57) || (65 <= c <= 90) || (97 <= c <= 122) || MemberQ[{45, 46, 58}, c],
            ch,
            If[c < 128, "-", "u" <> IntegerString[c, 16]]]]],
      Characters[s]]];
    s = StringReplace[s, RegularExpression["-{2,}"] -> "-"];
    s = StringTrim[s, "-"];
    If[s === "", "key", s]];

(* 1 文字が数式的かどうか (Unicode 側) *)
iDocTeXMathCharQ[ch_String] :=
  KeyExistsQ[$iDocTeXSubscriptMap, ch] || KeyExistsQ[$iDocTeXSuperscriptMap, ch] ||
  (KeyExistsQ[$iDocTeXMathSymbolMap, ch] &&
    !MemberQ[{"\:2026", "\:2013", "\:2014", "\:2018", "\:2019", "\:201c", "\:201d", "\:00a0", "\:2212"}, ch]);

(* 数式検出用の文字クラス *)
iDocTeXCharClass[ch_String] :=
  Module[{c = First[ToCharacterCode[ch]]},
    Which[
      iDocTeXCJKCodeQ[c], "cjk",
      (65 <= c <= 90) || (97 <= c <= 122), "letter",
      48 <= c <= 57, "digit",
      c == 32 || c == 9 || c == 10 || c == 13, "space",
      (192 <= c <= 591) && c != 215 && c != 247, "xletter",
      KeyExistsQ[$iDocTeXSubscriptMap, ch], "sub",
      KeyExistsQ[$iDocTeXSuperscriptMap, ch], "sup",
      (913 <= c <= 937) || (945 <= c <= 969) || c == 977 || c == 981 || c == 1013, "greek",
      ch === "(" || ch === "[" || ch === "{", "open",
      ch === ")" || ch === "]" || ch === "}", "close",
      MemberQ[$iDocTeXASCIIOps, ch] || c == 8722, "op",
      ch === "," || ch === ";" || ch === ":" || ch === ".", "punct",
      ch === "#" || ch === "%" || ch === "&", "nchar",
      c == 8230 || c == 8943 || c == 8942, "ellipsis",
      iDocTeXMathCharQ[ch], "sym",
      True, "other"]];

(* 自由テキストを {種別, 文字列} のトークン列にする。
   種別: cjk space word num numword sub sup greek open close op punct nchar ellipsis sym other
   word は英字で始まる英数字列 (所有格・短縮形 Bruijn's は 1 語)、numword は 2D / 1st / 2PCA のような
   数字始まりの語 (ただし 2x のような「数字 + 小文字 1 字」は num と word に分ける)。 *)
iDocTeXTokenize[s_String] :=
  Module[{chars = Characters[s], cls, n, i = 1, j, k, wordCharQ},
    n = Length[chars];
    cls = iDocTeXCharClass /@ chars;
    wordCharQ[x_] := x === "letter" || x === "xletter" || x === "digit";
    First[Reap[
      While[i <= n,
        Switch[cls[[i]],
          "cjk" | "space" | "sub" | "sup",
            j = i; While[j < n && cls[[j + 1]] === cls[[i]], j++];
            Sow[{cls[[i]], StringJoin[chars[[i ;; j]]]}]; i = j + 1,
          "letter" | "xletter",
            j = i; While[j < n && wordCharQ[cls[[j + 1]]], j++];
            (* 所有格・短縮形 (Bruijn's, don't) は 1 語。PC'A' のような点名のプライムは分ける *)
            While[j > i && j + 2 <= n && chars[[j + 1]] === "'" && LowerCaseQ[chars[[j + 2]]] &&
                !UpperCaseQ[StringJoin[Select[chars[[i ;; j]], LetterQ]]],
              j += 2; While[j < n && wordCharQ[cls[[j + 1]]], j++]];
            Sow[{"word", StringJoin[chars[[i ;; j]]]}]; i = j + 1,
          "digit",
            j = i; While[j < n && cls[[j + 1]] === "digit", j++];
            If[j + 2 <= n && chars[[j + 1]] === "." && cls[[j + 2]] === "digit",
              j++; While[j < n && cls[[j + 1]] === "digit", j++]];
            k = j;
            If[j < n && cls[[j + 1]] === "letter",
              k = j + 1;
              While[k < n && MemberQ[{"letter", "digit"}, cls[[k + 1]]], k++];
              (* 数字 + 英字 1 字が式の一部 (4N_m, ℤ/10ℤ の 10Z) や 2cos なら分ける *)
              If[MemberQ[$iDocTeXMathFunctionNames, StringJoin[chars[[j + 1 ;; k]]]] ||
                 k == j + 1 &&
                  (LowerCaseQ[chars[[k]]] ||
                   (i > 1 && MemberQ[{"/", "^", "_", "=", "+", "-", "*", "\:00d7", "\:00b7"}, chars[[i - 1]]]) ||
                   (k < n && (MemberQ[{"_", "^", "(", "'"}, chars[[k + 1]]] ||
                     MemberQ[{"sub", "sup"}, cls[[k + 1]]]))),
                k = j]];
            If[k > j,
              Sow[{"numword", StringJoin[chars[[i ;; k]]]}]; i = k + 1,
              Sow[{"num", StringJoin[chars[[i ;; j]]]}]; i = j + 1],
          _,
            Sow[{cls[[i]], chars[[i]]}]; i++]]][[2]], {}]];

(* 数式モード文字列内の Unicode 記号のみを LaTeX に変換 (既存 $...$ の中身などに使う) *)
iDocTeXConvertMathUnicode[s_String] :=
  Module[{chars = Characters[s], out = {}, i = 1, n, buf, ch},
    n = Length[chars];
    While[i <= n,
      ch = chars[[i]];
      Which[
        KeyExistsQ[$iDocTeXSubscriptMap, ch],
          buf = {};
          While[i <= n && KeyExistsQ[$iDocTeXSubscriptMap, chars[[i]]],
            AppendTo[buf, $iDocTeXSubscriptMap[chars[[i]]]]; i++];
          AppendTo[out, "_{" <> StringJoin[buf] <> "}"],
        KeyExistsQ[$iDocTeXSuperscriptMap, ch],
          buf = {};
          While[i <= n && KeyExistsQ[$iDocTeXSuperscriptMap, chars[[i]]],
            AppendTo[buf, $iDocTeXSuperscriptMap[chars[[i]]]]; i++];
          AppendTo[out, "^{" <> StringJoin[buf] <> "}"],
        KeyExistsQ[$iDocTeXMathSymbolMap, ch],
          AppendTo[out, $iDocTeXMathSymbolMap[ch]]; i++,
        True,
          AppendTo[out, ch]; i++]];
    StringJoin[out]];

(* 数式と判定した部分を LaTeX 数式へ変換して $...$ で囲む *)
$iDocTeXMathFunctionNames = {"cos", "sin", "tan", "cot", "sec", "csc", "exp", "log", "ln",
  "max", "min", "sup", "inf", "lim", "det", "dim", "gcd", "arg", "sinh", "cosh", "tanh"};

(* chars[[open]] の "(" に対応する ")" の位置 (無ければ 0) *)
iDocTeXMatchingParen[chars_List, open_Integer] :=
  Module[{depth = 0, k = open, n = Length[chars]},
    While[k <= n,
      Switch[chars[[k]], "(", depth++, ")", depth--, _, Null];
      If[depth == 0, Return[k, Module]];
      k++];
    0];

iDocTeXMathRun[run_String] :=
  Module[{chars = Characters[run], out = {}, i = 1, j, n, ch, buf, word, prev, braceStack = {},
          lastNonSpace = ""},
    n = Length[chars];
    While[i <= n,
      ch = chars[[i]];
      Which[
        (* 数式中の短い和文ラベル ((κ = 鋭角) 等) は \text{} *)
        iDocTeXCJKCodeQ[First[ToCharacterCode[ch]]],
          buf = {};
          While[i <= n && iDocTeXCJKCodeQ[First[ToCharacterCode[chars[[i]]]]],
            AppendTo[buf, chars[[i]]]; i++];
          AppendTo[out, "\\text{" <> StringJoin[buf] <> "}"]; lastNonSpace = "}",
        (* _( ... ) / ^( ... ) は括弧ごと添字にする (t⁰_(κ,+) → t^{0}_{(\kappa,+)}) *)
        (ch === "_" || ch === "^") && i < n && chars[[i + 1]] === "(" &&
          (j = iDocTeXMatchingParen[chars, i + 1]) > 0,
          AppendTo[out, ch <> "{" <>
            StringTake[iDocTeXMathRun[StringJoin[chars[[i + 1 ;; j]]]], {2, -2}] <> "}"];
          lastNonSpace = "}"; i = j + 1,
        (* _ / ^ の直後の 1 文字は単独の添字にする (C_cN_c → C_c N_c) *)
        (ch === "_" || ch === "^") && i < n &&
          StringMatchQ[chars[[i + 1]], RegularExpression["[A-Za-z0-9]"]],
          AppendTo[out, ch <> chars[[i + 1]]];
          lastNonSpace = chars[[i + 1]]; i += 2,
        (* 後置の * (t* / S* / (SSR)* 等) は ^{*}。a * b や a*b のような二項の * はそのまま *)
        ch === "*" && i > 1 &&
          (StringMatchQ[chars[[i - 1]], RegularExpression["[A-Za-z0-9)\\]}']"]] ||
           MemberQ[{"sub", "sup", "greek"}, iDocTeXCharClass[chars[[i - 1]]]]) &&
          (i == n || !StringMatchQ[chars[[i + 1]],
            RegularExpression["[A-Za-z0-9(\\[{\\\\\:0391-\:03c9]"]]),
          AppendTo[out, "^{*}"]; lastNonSpace = "}"; i++,
        (* ASCII 英字で始まる識別子 (英字+数字: SR8, PCA など) *)
        StringMatchQ[ch, RegularExpression["[A-Za-z]"]],
          buf = {};
          While[i <= n && StringMatchQ[chars[[i]], RegularExpression["[A-Za-z0-9]"]],
            AppendTo[buf, chars[[i]]]; i++];
          word = StringJoin[buf];
          AppendTo[out,
            Which[
              StringLength[word] == 1,
                Which[
                  word === "Z", "\\mathbb{Z}",
                  word === "R" && !TrueQ[$iDocTeXRIsVar] && i <= n &&
                    (chars[[i]] === "\:00b2" || chars[[i]] === "\:1d48"), "\\mathbb{R}",
                  True, word],
              word === "mod", "\\bmod ",
              MemberQ[$iDocTeXMathFunctionNames, word], "\\" <> word <> " ",
              (* 段落内の変数の文字だけからなる 3 字以下の語は積 (pq, kj, mN) として斜体 *)
              StringLength[word] <= 3 && StringMatchQ[word, RegularExpression["[A-Za-z]+"]] &&
                !MemberQ[$iDocTeXMathWords, word] && !(i <= n && chars[[i]] === "(") &&
                SubsetQ[$iDocTeXVarLetters, Characters[word]],
                word,
              (* 大文字だけの語は記号の並び (BC, SSR) として斜体。
                 関数名 DOWN(c) や略語は従来どおり立体 *)
              StringMatchQ[word, RegularExpression["[A-Z]+"]] &&
                !MemberQ[$iDocTeXAcronymStoplist, word] && !(i <= n && chars[[i]] === "("),
                word,
              True, "\\mathrm{" <> word <> "}"]];
          lastNonSpace = word,
        (* 下付き Unicode 列 *)
        KeyExistsQ[$iDocTeXSubscriptMap, ch],
          buf = {};
          While[i <= n && KeyExistsQ[$iDocTeXSubscriptMap, chars[[i]]],
            AppendTo[buf, $iDocTeXSubscriptMap[chars[[i]]]]; i++];
          AppendTo[out, "_{" <> StringJoin[buf] <> "}"]; lastNonSpace = "}",
        (* 上付き Unicode 列 *)
        KeyExistsQ[$iDocTeXSuperscriptMap, ch],
          buf = {};
          While[i <= n && KeyExistsQ[$iDocTeXSuperscriptMap, chars[[i]]],
            AppendTo[buf, $iDocTeXSuperscriptMap[chars[[i]]]]; i++];
          AppendTo[out, "^{" <> StringJoin[buf] <> "}"]; lastNonSpace = "}",
        (* 集合の中括弧 vs 添字のグループ化中括弧 *)
        ch === "{",
          If[lastNonSpace === "_" || lastNonSpace === "^",
            AppendTo[out, "{"]; AppendTo[braceStack, "group"],
            AppendTo[out, "\\{"]; AppendTo[braceStack, "set"]];
          lastNonSpace = "{"; i++,
        ch === "}",
          If[Length[braceStack] > 0 && Last[braceStack] === "group",
            AppendTo[out, "}"],
            AppendTo[out, "\\}"]];
          If[Length[braceStack] > 0, braceStack = Most[braceStack]];
          lastNonSpace = "}"; i++,
        ch === "#", AppendTo[out, "\\#"]; lastNonSpace = ch; i++,
        ch === "%", AppendTo[out, "\\%"]; lastNonSpace = ch; i++,
        ch === "&", AppendTo[out, "\\&"]; lastNonSpace = ch; i++,
        ch === "$", AppendTo[out, "\\$"]; lastNonSpace = ch; i++,
        ch === "~", AppendTo[out, "\\sim "]; lastNonSpace = ch; i++,
        ch === "\\", AppendTo[out, "\\backslash "]; lastNonSpace = ch; i++,
        KeyExistsQ[$iDocTeXMathSymbolMap, ch],
          AppendTo[out, $iDocTeXMathSymbolMap[ch]]; lastNonSpace = ch; i++,
        True,
          AppendTo[out, ch];
          If[!StringMatchQ[ch, RegularExpression["\\s"]], lastNonSpace = ch];
          i++]];
    (* 未対応の中括弧を閉じる (安全策) *)
    Do[AppendTo[out, If[b === "group", "}", "\\}"]], {b, Reverse[braceStack]}];
    "$" <> StringJoin[out] <> "$"];

(* 数式でない Latin 部分のエスケープ *)
iDocTeXTextRun[run_String] :=
  StringJoin[Map[
    Function[ch,
      Which[
        ch === "#", "\\#", ch === "%", "\\%", ch === "&", "\\&", ch === "_", "\\_",
        ch === "$", "\\$", ch === "{", "\\{", ch === "}", "\\}",
        ch === "^", "\\^{}", ch === "~", "\\textasciitilde{}",
        ch === "\\", "\\textbackslash{}",
        ch === "<", "$<$", ch === ">", "$>$", ch === "|", "$|$",
        KeyExistsQ[$iDocTeXTextSymbolMap, ch], $iDocTeXTextSymbolMap[ch],
        iDocTeXMathCharQ[ch], "$" <> StringTrim[iDocTeXConvertMathUnicode[ch]] <> "$",
        True, ch]],
    Characters[run]]];

(* 保護トークンを含まない自由テキストの変換。
   和文と英数字が混ざった本文から、変数・式の部分だけを $...$ にする。
   1. トークン化 (iDocTeXTokenize) し、各トークンに役割を付ける
        M = 数式 (英字 1 字の変数, ギリシャ文字, 上付き/下付き, ∈ → 等の記号)
        T = 地の文 (和文, 2 字以上の英単語, 2D/1st, 引用符等)
        N = 中立 (空白, 数字, 句読点, 括弧, ASCII 演算子)
      ただし (a)〜(d) のような列挙ラベル、K. Imai / e.g. の頭文字、英文の冠詞 a / I は T。
   2. 括弧を対応付け、中身が数式の括弧 ((c, e), {0, 1}, (SSR)*, (κ = 鋭角)) を数式扱いにし、
      その中の短い漢字・カタカナ語 (鋭角 等) は \text{} のラベルとして式に含める。
   3. 2 字以上の英字語は、式の一部と分かるときだけ M に昇格する
        関数適用 Per(P)、添字 cor_Δ、記号に密着 |AB| ∠BAC、関係演算子の相手 SR8 = (...)、
        段落内の単独変数の文字だけからなる大文字語 (BC, SSR)、数式括弧の中の非英単語。
   4. T を含まない区間ごとに、対応の取れない括弧・「式 (注記)」の空白・「変数 数字」の空白で切り、
      両端の空白・句読点・演算子を外して、M を含む区間を iDocTeXMathRun で $...$ にする。 *)
iDocTeXFreeText[text_String] :=
  Module[{toks, nt, typ, str, role, match, encl, stack, prevNS, nextNS, labelQ, asciiWordQ,
          englishWordQ, stopwordQ, relQ, mqTok, opAdjQ, gm, groupMathyQ, inMathyQ, promoteQ,
          numwordPromoteQ, singleQ, gluedQ, atomEndQ, r, runs, renderRun},
    toks = iDocTeXTokenize[text];
    nt = Length[toks];
    If[nt == 0, Return[""]];
    typ = toks[[All, 1]]; str = toks[[All, 2]];

    prevNS[i_] := Module[{j = i - 1}, While[j >= 1 && typ[[j]] === "space", j--]; j];
    nextNS[i_] := Module[{j = i + 1}, While[j <= nt && typ[[j]] === "space", j++];
      If[j > nt, 0, j]];
    singleQ[i_] := typ[[i]] === "word" && StringMatchQ[str[[i]], RegularExpression["[A-Za-z]"]];
    asciiWordQ[i_] := typ[[i]] === "word" && StringMatchQ[str[[i]], RegularExpression["[A-Za-z][A-Za-z0-9]+"]];
    (* 英単語らしい語: 小文字だけの 2 字以上 (数式語・添字/引数付きを除く)、または非 ASCII/所有格 *)
    englishWordQ[i_] := typ[[i]] === "word" && StringLength[str[[i]]] >= 2 &&
      (!asciiWordQ[i] ||
        (StringMatchQ[str[[i]], RegularExpression["[a-z]+"]] && !MemberQ[$iDocTeXMathWords, str[[i]]] &&
          !(i < nt && (MemberQ[{"_", "^", "("}, str[[i + 1]]] ||
            MemberQ[{"sub", "sup"}, typ[[i + 1]]]))));
    (* 英文の機能語 (これを含む括弧は数式にしない) *)
    stopwordQ[i_] := typ[[i]] === "word" && StringLength[str[[i]]] >= 2 &&
      MemberQ[$iDocTeXEnglishStopwords, ToLowerCase[str[[i]]]];
    (* 関係演算子 (= < > と ∈ → ≤ 等の記号) *)
    relQ[i_] := (typ[[i]] === "op" && MemberQ[{"=", "<", ">"}, str[[i]]]) || typ[[i]] === "sym";
    (* 式の一部とみなせるトークン (後置の ' * は直前に密着したものをたどる) *)
    mqTok[x_] := x > 0 && (role[[x]] === "M" || typ[[x]] === "num" || typ[[x]] === "close" ||
      (MemberQ[{"'", "*"}, str[[x]]] && x > 1 && typ[[x - 1]] =!= "space" && mqTok[x - 1]));
    (* 短い漢字・カタカナ語 (数式括弧の中のラベル) *)
    labelQ[i_] := typ[[i]] === "cjk" && StringLength[str[[i]]] <= 8 &&
      AllTrue[ToCharacterCode[str[[i]]],
        (19968 <= # <= 40959) || (13312 <= # <= 19903) || (12448 <= # <= 12543) ||
        (63744 <= # <= 64255) || # == 12293 &];
    (* 左右の非空白トークンが演算子・数式記号 *)
    opAdjQ[i_] := AnyTrue[{prevNS[i], nextNS[i]},
      # > 0 && ((typ[[#]] === "op" && str[[#]] =!= "'") || typ[[#]] === "sym") &];

    (* - _ . / で 2 字以上の語に密着している (ファイル名・複合語 deg4-DB, L-system, cert_SSSR)。
       英字 1 字には _ を使わない (C_cN_c の C は添字付きの変数) *)
    gluedQ[i_, seps_:{"-", "_", ".", "/"}] := Or[
      i > 2 && MemberQ[seps, str[[i - 1]]] &&
        MemberQ[{"word", "numword"}, typ[[i - 2]]] && StringLength[str[[i - 2]]] >= 2,
      i + 2 <= nt && MemberQ[seps, str[[i + 1]]] &&
        MemberQ[{"word", "numword"}, typ[[i + 2]]] && StringLength[str[[i + 2]]] >= 2];

    (* --- 1. 基本の役割 --- *)
    role = Table[
      Switch[typ[[i]],
        "word", If[singleQ[i] && !gluedQ[i, {"-", ".", "/"}], "M", "T"],
        "greek" | "sub" | "sup" | "sym", "M",
        "cjk" | "numword" | "other", "T",
        _, "N"],
      {i, nt}];

    (* 和文の語に密着した数 (1類, 4タイル) は地の文。ただし x = 4個 のように関係演算子の後と、
       句読点・括弧 (φ + 1、) の前は式のまま *)
    Do[
      If[typ[[i]] === "num" && i < nt && typ[[i + 1]] === "cjk" &&
         !(12288 <= First[ToCharacterCode[str[[i + 1]]]] <= 12351) &&
         !(65280 <= First[ToCharacterCode[str[[i + 1]]]] <= 65519) &&
         !(prevNS[i] > 0 && relQ[prevNS[i]]),
        role[[i]] = "T"],
      {i, nt}];

    (* 見出しの番号 (規則拡張 I:) *)
    Do[If[str[[i]] === "I" && singleQ[i] && i < nt && str[[i + 1]] === ":", role[[i]] = "T"], {i, nt}];

    (* 和文や括弧・読点に挟まれた単独の符号 (状態 *, +, - / 正 (+) と負 (-)) は記号として数式 *)
    Do[
      If[typ[[i]] === "op" && MemberQ[{"+", "-", "*", "\:2212"}, str[[i]]],
        Module[{p = prevNS[i], q = nextNS[i]},
          If[p > 0 && q > 0 &&
             (typ[[p]] === "cjk" || typ[[p]] === "open" || str[[p]] === ",") &&
             (typ[[q]] === "cjk" || typ[[q]] === "close" || str[[q]] === ","),
            role[[i]] = "M"]]],
      {i, nt}];

    (* 頭文字・略語: e.g. / i.e. / K. Imai / Imai, K. *)
    Do[
      If[singleQ[i] && i < nt && str[[i + 1]] === ".",
        Which[
          i + 3 <= nt && singleQ[i + 2] && str[[i + 3]] === ".",
            role[[i]] = "T"; role[[i + 2]] = "T",
          UpperCaseQ[str[[i]]] &&
            ((i + 3 <= nt && typ[[i + 2]] === "space" && typ[[i + 3]] === "word" &&
               StringLength[str[[i + 3]]] >= 2 && UpperCaseQ[StringTake[str[[i + 3]], 1]]) ||
             (i + 2 <= nt && (str[[i + 2]] === "-" || singleQ[i + 2])) ||
             (prevNS[i] >= 2 && str[[prevNS[i]]] === "," && asciiWordQ[prevNS[prevNS[i]]] &&
               UpperCaseQ[StringTake[str[[prevNS[prevNS[i]]]], 1]])),
            role[[i]] = "T"]],
      {i, nt}];

    (* 英文の冠詞 (a tiling, 文頭の A turtle) と、保守モードの英字 1 字 *)
    If[TrueQ[$iDocTeXEnglishMode] || TrueQ[$iDocTeXConservative],
      Do[
        If[singleQ[i] && role[[i]] === "M" && !opAdjQ[i],
          Which[
            TrueQ[$iDocTeXConservative], role[[i]] = "T",
            str[[i]] === "a" && i < nt && typ[[i + 1]] === "space" &&
              nextNS[i] > 0 && typ[[nextNS[i]]] === "word",
              role[[i]] = "T",
            str[[i]] === "A" &&
              (prevNS[i] == 0 || MemberQ[{".", ":", "!", "?"}, str[[prevNS[i]]]]) &&
              nextNS[i] > 0 && typ[[nextNS[i]]] === "word" &&
              LowerCaseQ[StringTake[str[[nextNS[i]]], 1]],
              role[[i]] = "T"]],
        {i, nt}]];

    (* --- 2. 括弧の対応 (encl = 直近の外側の開き括弧) --- *)
    match = ConstantArray[0, nt]; encl = ConstantArray[0, nt]; stack = {};
    Do[
      encl[[i]] = If[stack === {}, 0, Last[stack]];
      Which[
        typ[[i]] === "open", AppendTo[stack, i],
        typ[[i]] === "close" && stack =!= {} &&
          MemberQ[{{"(", ")"}, {"[", "]"}, {"{", "}"}}, {str[[Last[stack]]], str[[i]]}],
          match[[Last[stack]]] = i; match[[i]] = Last[stack]; stack = Most[stack]],
      {i, nt}];

    (* 列挙ラベル (a) (A) (ii) (3): 直前が語や式でなく、直後に * ^ ' 添字や関係演算子が続かないもの *)
    Do[
      If[typ[[i]] === "open" && str[[i]] === "(" && match[[i]] == i + 2 &&
         (singleQ[i + 1] || typ[[i + 1]] === "num" ||
          MemberQ[{"i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x"}, str[[i + 1]]]) &&
         (i == 1 || MemberQ[{"space", "cjk", "punct", "open", "other"}, typ[[i - 1]]]) &&
         (i + 2 == nt || !(MemberQ[{"*", "^", "_", "'"}, str[[i + 3]]] ||
           MemberQ[{"sub", "sup", "open"}, typ[[i + 3]]])) &&
         !(UpperCaseQ[str[[i + 1]]] && nextNS[i + 2] > 0 && relQ[nextNS[i + 2]]),
        role[[i]] = "T"; role[[i + 1]] = "T"; role[[i + 2]] = "T"],
      {i, nt}];

    (* 中身が数式の括弧: 変数等を含み (または後置 * ^ ' 添字付き、または数と記号だけの {}) 、
       和文はラベルだけ、英単語を含まない。
       直後に括弧が続く和文 (「テール (+ | → +), 中央 (...)」のテール) は後続の式の名前なので、
       それを含む括弧は地の文とみなす *)
    groupMathyQ[o_] := Module[{m = match[[o]], content, postfixed, subsup},
      content = Range[o + 1, m - 1];
      postfixed = m < nt && (MemberQ[{"*", "^", "'"}, str[[m + 1]]] || MemberQ[{"sub", "sup"}, typ[[m + 1]]]);
      (* 添字・指数の {} (D_{2mM+2}, S^{kj}) *)
      subsup = o > 1 && MemberQ[{"_", "^"}, str[[o - 1]]];
      role[[o]] =!= "T" &&
      AllTrue[content, typ[[#]] =!= "cjk" ||
        (labelQ[#] && !(nextNS[#] > 0 && typ[[nextNS[#]]] === "open")) &] &&
      (* 英単語は、機能語でなく関係記号を伴う (slot ↦ slot + 2 mod 4) か、
         添字の中か、後置記号付きの 1 語 ((pq)⁺) のときだけ許す *)
      NoneTrue[content, stopwordQ] &&
      (NoneTrue[content, englishWordQ] || AnyTrue[content, relQ] || subsup ||
       (postfixed && Length[content] == 1)) &&
      (AnyTrue[content, role[[#]] === "M" &] || postfixed || subsup ||
       (str[[o]] === "{" && content =!= {} &&
         AllTrue[content, role[[#]] =!= "T" || labelQ[#] &]))];
    gm = Table[typ[[i]] === "open" && match[[i]] > i && groupMathyQ[i], {i, nt}];
    (* 数式に密着した括弧 ((SR)³(SSR) の (SSR)) や、関係演算子で数式と結ばれた括弧
       ((SSR)(SSSSR) = (SSRSSSSR)* の左辺) も、中身が英単語・和文を含まなければ数式扱い *)
    Do[
      Do[
        If[typ[[o]] === "open" && match[[o]] > o && !gm[[o]] && role[[o]] =!= "T" &&
           NoneTrue[Range[o + 1, match[[o]] - 1],
             typ[[#]] === "cjk" || englishWordQ[#] || MemberQ[{"numword", "other"}, typ[[#]]] &],
          Module[{c = match[[o]], mq, pn, nn},
            mq[x_] := x > 0 && (role[[x]] === "M" || (typ[[x]] === "open" && gm[[x]]) ||
              (typ[[x]] === "close" && gm[[match[[x]]]]) ||
              (MemberQ[{"'", "*"}, str[[x]]] && x > 1 && typ[[x - 1]] =!= "space" && mq[x - 1]));
            pn = prevNS[o]; nn = nextNS[c];
            If[(o > 1 && mq[o - 1] && typ[[o - 1]] =!= "open") ||
               (c < nt && mq[c + 1] && typ[[c + 1]] =!= "close") ||
               (nn > 0 && relQ[nn] && mq[nextNS[nn]]) ||
               (pn > 0 && relQ[pn] && mq[prevNS[pn]]),
              gm[[o]] = True]]],
        {o, nt}],
      {2}];
    inMathyQ[i_] := Module[{o = encl[[i]]},
      While[o > 0 && !gm[[o]], o = encl[[o]]]; o > 0];
    Do[
      Which[
        gm[[i]], role[[i]] = "M"; role[[match[[i]]]] = "M",
        labelQ[i] && inMathyQ[i], role[[i]] = "M"],
      {i, nt}];

    (* --- 3. 2 字以上の英字語の昇格 --- *)
    promoteQ[i_] := Module[{pn = prevNS[i], nn = nextNS[i]},
      Or[
        (* 関数適用 Per(P), cos(2πj/5), lcm(3, 4), inp[1] = X *)
        i < nt && MemberQ[{"(", "["}, str[[i + 1]]] && match[[i + 1]] > 0 &&
          (gm[[i + 1]] || MemberQ[$iDocTeXMathWords, str[[i]]] ||
           (r = nextNS[match[[i + 1]]]; r > 0 && relQ[r])),
        (* 添字・指数 cor_Δ, x^2 *)
        i < nt && (MemberQ[{"sub", "sup"}, typ[[i + 1]]] || str[[i + 1]] === "^" ||
          (str[[i + 1]] === "_" && i + 2 <= nt &&
            (MemberQ[{"greek", "sub", "num"}, typ[[i + 2]]] || str[[i + 2]] === "{" || singleQ[i + 2]))),
        (* x_max の max *)
        i > 2 && MemberQ[{"_", "^"}, str[[i - 1]]] && role[[i - 2]] === "M",
        (* 記号に密着 |AB|, ∠BAC, 後置 * *)
        (i > 1 && (str[[i - 1]] === "|" || MemberQ[{"greek", "sym"}, typ[[i - 1]]])) ||
        (i < nt && (str[[i + 1]] === "|" || MemberQ[{"greek", "sym"}, typ[[i + 1]]])),
        i < nt && str[[i + 1]] === "*" &&
          (i + 1 == nt || !MemberQ[{"word", "num", "greek", "open"}, typ[[i + 2]]]),
        (* プライム付きの短い語 (辺 pp') *)
        StringLength[str[[i]]] <= 3 && i < nt && str[[i + 1]] === "'" &&
          (i + 1 == nt || !MemberQ[{"word", "xletter"}, typ[[i + 2]]]),
        (* 関係演算子の相手 SR8 = (...), 420 = lcm(...) *)
        nn > 0 && relQ[nn] &&
          (r = nextNS[nn]; r > 0 && (role[[r]] === "M" || typ[[r]] === "num" || str[[r]] === "|")),
        pn > 0 && relQ[pn] && mqTok[prevNS[pn]],
        (* 数式関数名 cos θ, log 2, sin 36° *)
        MemberQ[$iDocTeXMathFunctionNames, str[[i]]] && nn > 0 &&
          (role[[nn]] === "M" || str[[nn]] === "(" ||
           (typ[[nn]] === "num" &&
             !MemberQ[{"max", "min", "sup", "inf", "arg", "dim", "det", "lim"}, str[[i]]])),
        (* 二項の mod (Σk_i mod 5) *)
        str[[i]] === "mod" && pn > 0 && nn > 0 &&
          (role[[pn]] === "M" || typ[[pn]] === "num") && (role[[nn]] === "M" || typ[[nn]] === "num"),
        (* 段落内の単独変数の文字だけからなる大文字語 BC, SSR (ファイル名の一部は除く) *)
        StringMatchQ[str[[i]], RegularExpression["[A-Z]{2,}"]] && !gluedQ[i] &&
          !MemberQ[$iDocTeXAcronymStoplist, str[[i]]] &&
          SubsetQ[$iDocTeXVarLetters, Characters[str[[i]]]],
        (* 数式括弧の中の語 (機能語以外) *)
        inMathyQ[i] && !stopwordQ[i]]];
    (* 2mN, 2P のような数字始まりの語は、数式括弧の中か二項・関係演算子で式とつながるときだけ *)
    numwordPromoteQ[i_] := Module[{pn = prevNS[i], nn = nextNS[i]},
      inMathyQ[i] ||
      (nn > 0 && (relQ[nn] || MemberQ[{"+", "-", "*", "/"}, str[[nn]]]) &&
        (r = nextNS[nn]; r > 0 && (role[[r]] === "M" || typ[[r]] === "num"))) ||
      (pn > 0 && (relQ[pn] || MemberQ[{"+", "-", "*", "/"}, str[[pn]]]) && mqTok[prevNS[pn]])];
    Do[
      Do[
        If[role[[i]] === "T" &&
           ((asciiWordQ[i] && promoteQ[i]) || (typ[[i]] === "numword" && numwordPromoteQ[i])),
          role[[i]] = "M"],
        {i, nt}],
      {2}];

    (* --- 4. 区間ごとに数式/地の文を決めて出力 --- *)
    (* 式の末尾になりうるトークン (演算子記号 → ∈ × 等は除く) *)
    atomEndQ[i_] := MemberQ[{"word", "greek", "sub", "sup", "close", "num"}, typ[[i]]] ||
      (typ[[i]] === "sym" && MemberQ[{"\:2124", "\:211d", "\:2115", "\:211a", "\:2102",
        "\:221e", "\:2205", "\:2032", "\:2033", "\:2034", "\:2113"}, str[[i]]]) ||
      (MemberQ[{"*", "'"}, str[[i]]] && i > 1 && typ[[i - 1]] =!= "space");
    renderRun[run_List] := Module[{cut = {}, pieces, out = {}},
      (* 切れ目: 「式 (注記)」の空白 (括弧の後に演算子が続く U S (c, e) = ... は切らない)、
         「変数 数字」「数字 変数」の空白 *)
      Do[
        If[typ[[s]] === "space" && s > First[run] && s < Last[run],
          Module[{a = s - 1, b = s + 1},
            If[(str[[b]] === "(" && atomEndQ[a] &&
                 !(match[[b]] > 0 && nextNS[match[[b]]] > 0 &&
                   (typ[[nextNS[match[[b]]]]] === "sym" ||
                    MemberQ[{"=", "<", ">", "+", "-", "|"}, str[[nextNS[match[[b]]]]]]))) ||
               (typ[[a]] === "num" && (singleQ[b] || typ[[b]] === "greek")) ||
               ((singleQ[a] || MemberQ[{"greek", "sub", "sup", "close"}, typ[[a]]]) &&
                 typ[[b]] === "num"),
              AppendTo[cut, s]]]],
        {s, run}];
      pieces = Split[run, !MemberQ[cut, #1] && !MemberQ[cut, #2] &];
      (* 区間外と対応する括弧は地の文に出して区間を分ける *)
      pieces = Flatten[Map[
        Function[pc, Split[pc,
          Function[{x, y},
            !(MemberQ[{"open", "close"}, typ[[x]]] && !MemberQ[pc, match[[x]]]) &&
            !(MemberQ[{"open", "close"}, typ[[y]]] && !MemberQ[pc, match[[y]]])]]],
        pieces], 1];
      Do[
        Module[{seg = pc, lead = {}, trail = {}, bars, keepQ},
          bars[] := Count[str[[seg]], "|"];
          (* 両端から外すもの: 空白・句読点・(後置以外の) 演算子・対応外の括弧。
             省略記号は読点の後 (x₁, x₂, …) / 前 (…, xₙ) なら残す *)
          keepQ[i_, side_] := Which[
            MemberQ[{"space", "punct"}, typ[[i]]], False,
            typ[[i]] === "ellipsis",
              If[side === "trail",
                MemberQ[seg, prevNS[i]] && str[[prevNS[i]]] === ",",
                MemberQ[seg, nextNS[i]] && str[[nextNS[i]]] === ","],
            MemberQ[{"open", "close"}, typ[[i]]], MemberQ[seg, match[[i]]],
            role[[i]] === "M", True,
            typ[[i]] === "op",
              Which[
                str[[i]] === "|", bars[] >= 2,
                (* 先頭の負号は残す。ただし語に密着したハイフン (deg4-D) は外す *)
                side === "lead", (str[[i]] === "-" || str[[i]] === "\:2212") && i < nt &&
                  (role[[i + 1]] === "M" || typ[[i + 1]] === "num") &&
                  !(i > 1 && MemberQ[{"word", "numword", "num"}, typ[[i - 1]]]),
                True, MemberQ[{"'", "!", "*"}, str[[i]]]],
            True, True];
          While[seg =!= {} && !keepQ[First[seg], "lead"],
            AppendTo[lead, First[seg]]; seg = Rest[seg]];
          While[seg =!= {} && !keepQ[Last[seg], "trail"],
            PrependTo[trail, Last[seg]]; seg = Most[seg]];
          AppendTo[out, iDocTeXTextRun[StringJoin[str[[lead]]]]];
          AppendTo[out, If[AnyTrue[seg, role[[#]] === "M" &],
            iDocTeXMathRun[StringJoin[str[[seg]]]],
            iDocTeXTextRun[StringJoin[str[[seg]]]]]];
          AppendTo[out, iDocTeXTextRun[StringJoin[str[[trail]]]]]],
        {pc, pieces}];
      StringJoin[out]];

    runs = Split[Range[nt], role[[#1]] =!= "T" && role[[#2]] =!= "T" &];
    StringJoin[Map[
      If[role[[First[#]]] === "T",
        iDocTeXTextRun[StringJoin[str[[#]]]],
        renderRun[#]] &,
      runs]]];

(* 段落 1 つ分のテキストを LaTeX 安全にする。
   \cite{} \ref{} \label{} \figurename~\ref{} と既存の $...$ / \(...\) は保護し、
   \cite / \ref / \label のキーは iDocLaTeXSafeKey で正規化する。URL は \url{} にする。
   数式判定の段落文脈 (英文か / 単独変数の大文字 / R が変数か) をここで求めて
   iDocTeXFreeText に渡す。 *)
iDocLaTeXSanitizeText[text_String] :=
  Module[{pattern, pieces, protectedRule},
    (* 保護対象: URL, \figurename~\ref{}, \cite{} 等, $...$, \(...\),
       その他の LaTeX コマンド語 (LLM 数式整形の出力に含まれうる), \% \_ 等のエスケープ済み特殊文字 *)
    pattern = RegularExpression[
      "\\\\href\\{[^}]*\\}\\{[^{}]*\\}|https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]+|" <>
      "\\\\figurename~\\\\ref\\{[^}]*\\}|\\\\(?:cite|ref|label|eqref|pageref)\\{[^}]*\\}|" <>
      "\\$[^$]*\\$|\\\\\\(.*?\\\\\\)|\\\\[A-Za-z]+\\*?(?:\\{[^{}]*\\})?|\\\\[%_#&{}$~^\\\\]"];
    pieces = StringSplit[text, p : pattern :> {"PROTECTED", p}];
    protectedRule[{"PROTECTED", p_}] :=
      Which[
        StringStartsQ[p, "http"],
          (* 末尾の句読点や対応しない閉じ括弧は URL に含めない *)
          Module[{url = p, tail = ""},
            While[StringLength[url] > 8 &&
                (StringMatchQ[StringTake[url, -1], RegularExpression["[.,;:!?']"]] ||
                 (StringEndsQ[url, ")"] && StringCount[url, ")"] > StringCount[url, "("]) ||
                 (StringEndsQ[url, "]"] && StringCount[url, "]"] > StringCount[url, "["])),
              tail = StringTake[url, -1] <> tail; url = StringDrop[url, -1]];
            "\\url{" <> url <> "}" <> iDocTeXTextRun[tail]],
        StringStartsQ[p, "\\href{"],
          Module[{url = First[StringCases[p, RegularExpression["^\\\\href\\{([^}]*)\\}"] -> "$1"]]},
            "\\href{" <> url <> "}{" <>
              iDocTeXTextRun[StringTake[p, {StringLength[url] + 9, -2}]] <> "}"],
        StringStartsQ[p, "\\figurename~\\ref{"],
          "\\figurename~\\ref{" <> iDocLaTeXSafeKey[StringTake[p, {18, -2}]] <> "}",
        StringMatchQ[p, RegularExpression["\\\\(cite|ref|label|eqref|pageref)\\{.*\\}"]],
          Module[{cmd, keys},
            cmd = First[StringCases[p, RegularExpression["^\\\\[a-z]+"]]];
            keys = StringSplit[StringTake[p, {StringLength[cmd] + 2, -2}], ","];
            (* \cite{key} の key を正規化。fig: 接頭辞は残す *)
            keys = Map[
              Function[k,
                If[StringStartsQ[StringTrim[k], "fig:"],
                  "fig:" <> iDocLaTeXSafeKey[StringDrop[StringTrim[k], 4]],
                  iDocLaTeXSafeKey[k]]],
              keys];
            cmd <> "{" <> StringRiffle[keys, ","] <> "}"],
        StringStartsQ[p, "$"],
          "$" <> iDocTeXConvertMathUnicode[StringTake[p, {2, -2}]] <> "$",
        StringStartsQ[p, "\\("],
          "\\(" <> iDocTeXConvertMathUnicode[StringTake[p, {3, -3}]] <> "\\)",
        True, p];
    Block[{
        $iDocTeXEnglishMode = !AnyTrue[ToCharacterCode[text], iDocTeXCJKCodeQ],
        $iDocTeXVarLetters = Union[StringCases[text,
          RegularExpression["(?<![A-Za-z0-9'_\\\\])([A-Za-z])(?![A-Za-z0-9.])"] -> "$1"]],
        $iDocTeXRIsVar = StringContainsQ[text,
          RegularExpression["(?<![A-Za-z0-9\\\\])R(?![A-Za-z0-9\:00b2\:1d48])"]]},
      StringJoin[Map[
        If[ListQ[#], protectedRule[#], iDocTeXFreeText[#]] &,
        pieces]]]];

(* セル 1 個分のエクスポート文字列 (複数行の可能性あり) を LaTeX 安全にする。
   lstlisting / verbatim / \[ \] / figure 環境の中身は本文として扱わない。 *)
iDocLaTeXSanitizeChunk[chunk_String] :=
  Module[{lines = StringSplit[chunk, "\n", All], out = {}, mode = "text", l},
    Do[
      l = lines[[k]];
      Which[
        mode === "verbatim",
          AppendTo[out, l];
          If[StringStartsQ[l, "\\end{lstlisting}"] || StringStartsQ[l, "\\end{verbatim}"],
            mode = "text"],
        mode === "display",
          If[StringTrim[l] === "\\]", AppendTo[out, l]; mode = "text",
            AppendTo[out, iDocTeXConvertMathUnicode[l]]],
        mode === "figure",
          Which[
            StringStartsQ[l, "\\caption{"] && StringEndsQ[l, "}"],
              AppendTo[out, "\\caption{" <>
                iDocLaTeXSanitizeText[StringTake[l, {10, -2}]] <> "}"],
            StringStartsQ[l, "\\label{fig:"] && StringEndsQ[l, "}"],
              AppendTo[out, "\\label{fig:" <>
                iDocLaTeXSafeKey[StringTake[l, {12, -2}]] <> "}"],
            True, AppendTo[out, l]];
          If[StringStartsQ[l, "\\end{figure}"], mode = "text"],
        StringStartsQ[l, "\\begin{lstlisting}"] || StringStartsQ[l, "\\begin{verbatim}"],
          AppendTo[out, l]; mode = "verbatim",
        StringTrim[l] === "\\[",
          AppendTo[out, l]; mode = "display",
        StringStartsQ[l, "\\begin{figure}"],
          AppendTo[out, l]; mode = "figure",
        StringMatchQ[l, RegularExpression[
            "^\\\\(section|subsection|subsubsection|paragraph|title|subtitle|chapter)\\*?\\{.*\\}$"]],
          Module[{cmd = First[StringCases[l, RegularExpression["^\\\\[a-z]+\\*?\\{"]]]},
            AppendTo[out, cmd <>
              iDocLaTeXSanitizeText[StringTake[l, {StringLength[cmd] + 1, -2}]] <> "}"]],
        StringMatchQ[l, RegularExpression["^%%[A-Z]+%%\\s*\\\\item .*"]],
          Module[{pre = First[StringCases[l, RegularExpression["^%%[A-Z]+%%\\s*\\\\item "]]]},
            AppendTo[out, pre <> iDocLaTeXSanitizeText[StringDrop[l, StringLength[pre]]]]],
        True,
          AppendTo[out, iDocLaTeXSanitizeText[l]]],
      {k, Length[lines]}];
    StringRiffle[out, "\n"]];

(* figure 環境 (図が参照位置付近に置かれるよう [!htbp] と高さ制限)。
   fullPage -> True (TaggingRules documentation/figFullPage) のときは独立ページ [p] に
   ほぼページ全体の高さで置く (付録の一覧図など)。 *)
iDocLaTeXFigureEnv[relPath_String, caption_String, label_String, fullPage_:False] :=
  If[TrueQ[fullPage],
    "\\begin{figure}[p]\n" <>
    "\\centering\n" <>
    "\\includegraphics[width=\\textwidth,height=0.9\\textheight,keepaspectratio]{" <>
      relPath <> "}\n",
    "\\begin{figure}[!htbp]\n" <>
    "\\centering\n" <>
    "\\includegraphics[width=\\textwidth,height=0.42\\textheight,keepaspectratio]{" <>
      relPath <> "}\n"] <>
  "\\caption{" <> caption <> "}\n" <>
  "\\label{fig:" <> label <> "}\n" <>
  "\\end{figure}";

(* ============================================================
   LaTeX 数式自動フォーマット (LLM ベース)
   テキスト中の数式表現を検出し、LaTeX 数式モードでラップする。
   ============================================================ *)

$iDocLaTeXifyPrompt =
  "You are a LaTeX typesetting expert specializing in mathematical notation. " <>
  "The following text will be included in a LaTeX document body (already inside \\begin{document}). " <>
  "Your task is to identify ALL mathematical expressions, symbols, variables, and notation " <>
  "in the text and wrap them in appropriate LaTeX inline math mode $...$.\n\n" <>
  "CRITICAL RULES:\n" <>
  "- Single variables used as mathematical symbols: $P$, $U$, $R$, $D$, $L$, $f_p$, $F_p$, $n$\n" <>
  "- Subscripted terms: f_p → $f_p$, F_p → $F_p$\n" <>
  "- Set notation: {0, 1} → $\\{0, 1\\}$\n" <>
  "- Superscripts: Z² → $\\mathbb{Z}^2$\n" <>
  "- Arrows: → or \\[RightArrow] → $\\to$\n" <>
  "- Products/crosses: × or * (when used as math operator) → $\\times$\n" <>
  "- Tuples with math: (Z², U, R, D, L, f_p) → $(\\mathbb{Z}^2, U, R, D, L, f_p)$\n" <>
  "- Function signatures: f_p: D * L * U * R → U * R * D * L → $f_p: D \\times L \\times U \\times R \\to U \\times R \\times D \\times L$\n" <>
  "- Equality statements with variables: U = R = D = L = {0, 1} → $U = R = D = L = \\{0, 1\\}$\n" <>
  "- Model names with numbers used mathematically: 2PCA(4) → 2PCA(4) (keep as-is if not pure math)\n" <>
  "- 2*2 or 2×2 blocks → $2 \\times 2$\n" <>
  "- Do NOT change any non-mathematical text — preserve it EXACTLY\n" <>
  "- CRITICAL: Preserve ALL existing LaTeX commands EXACTLY as they appear, including:\n" <>
  "  \\cite{...}, \\ref{...}, \\figurename, \\label{...}, and any other LaTeX commands.\n" <>
  "  These must appear in the output character-for-character identical to the input.\n" <>
  "- Do NOT add any explanation, preamble, or commentary\n" <>
  "- Do NOT add \\begin{document}, \\documentclass, or any LaTeX preamble commands\n" <>
  "- Do NOT wrap entire sentences in math mode — only the mathematical parts\n" <>
  "- Output ONLY the improved text, starting from the first character\n" <>
  "- If reference context from a PDF is provided, use it to identify the correct mathematical notation\n\n" <>
  "Text to format:\n";

(* 同期 LLM 呼び出しで数式フォーマットする。
   アタッチされた PDF の内容を参照コンテキストとして使用。
   Opus モデルで高精度に変換する。 *)
iDocLaTeXifyMath[text_String, pdfContext_String:"", nb_:None, pl_:0.0] :=
  Module[{prompt, result, protected, placeholders = <||>, counter = 0,
          restored, matches},
    (* 短すぎるテキストやセクション見出しのみのセルはスキップ *)
    If[StringLength[text] < 30, Return[text]];
    (* LaTeX コマンドで始まる行（見出し等）は中身だけ処理 *)
    If[StringMatchQ[text, "\\\\section{*}" | "\\\\subsection{*}" |
        "\\\\subsubsection{*}" | "\\\\title{*}" |
        "\\\\chapter{*}"],
      Return[text]];


    (* === LaTeX コマンドをプレースホルダーで保護 ===
       \cite{...}, \ref{...}, \figurename~\ref{...}, \label{...} 等を
       LLM に送る前に一意のプレースホルダーに置換し、戻り後に復元する。 *)
    protected = text;
    (* \figurename~\ref{...} を先に保護（\ref 単体の前に） *)
    matches = StringCases[protected,
      RegularExpression["\\\\figurename~\\\\ref\\{[^}]+\\}"]];
    Do[Module[{tag = "LATEXCMD" <> ToString[++counter] <> "XDMC"},
      placeholders[tag] = m;
      protected = StringReplace[protected, m -> tag, 1]],
    {m, matches}];
    (* \cite{...}, \ref{...}, \label{...}, \eqref{...}, \pageref{...} を保護 *)
    matches = StringCases[protected,
      RegularExpression["\\\\(cite|ref|label|eqref|pageref)\\{[^}]+\\}"]];
    Do[Module[{tag = "LATEXCMD" <> ToString[++counter] <> "XDMC"},
      placeholders[tag] = m;
      protected = StringReplace[protected, m -> tag, 1]],
    {m, matches}];
    (* Markdown 引用・図参照リンク [text](#ref-key) / [Figure N](#fig-label) を保護 *)
    matches = StringCases[protected,
      RegularExpression["\\[[^\\]]+\\]\\(#(ref|fig)-[^)]+\\)"]];
    Do[Module[{tag = "LATEXCMD" <> ToString[++counter] <> "XDMC"},
      placeholders[tag] = m;
      protected = StringReplace[protected, m -> tag, 1]],
    {m, matches}];

    prompt = $iDocLaTeXifyPrompt <>
      If[StringLength[pdfContext] > 0,
        "\n\n=== Reference context from attached PDF (use for accurate math notation) ===\n" <>
        StringTake[pdfContext, Min[8000, StringLength[pdfContext]]] <>
        "\n=== End reference context ===\n\n", ""] <>
      protected;

    result = Quiet[iDocCallLLM[prompt, nb, pl]];
    If[StringQ[result] && StringLength[result] > 0 &&
       !StringStartsQ[result, "Error"] &&
       !StringStartsQ[result, "[ERROR]"] &&
       StringLength[result] > StringLength[protected] * 0.3,
      (* プレースホルダーを元の LaTeX コマンドに復元 *)
      restored = result;
      Do[restored = StringReplace[restored, tag -> placeholders[tag]],
        {tag, Keys[placeholders]}];
      restored,
      text]
  ];

(* ノートブックのアタッチメント PDF からテキストを抽出する *)
iDocExtractPDFContext[nb_NotebookObject] :=
  Module[{atts, pdfFiles, texts = {}},
    atts = Quiet[NBAccess`NBHistoryGetAttachments[nb, "history"]];
    If[!ListQ[atts] || Length[atts] === 0, Return[""]];
    pdfFiles = Select[atts, StringEndsQ[#, ".pdf", IgnoreCase -> True] &];
    If[Length[pdfFiles] === 0, Return[""]];
    Do[
      Module[{txt},
        If[FileExistsQ[f],
          txt = Quiet[Check[Import[f, "Plaintext"], ""]];
          If[StringQ[txt] && StringLength[txt] > 50,
            AppendTo[texts, StringTake[txt, Min[4000, StringLength[txt]]]]]]],
    {f, Take[pdfFiles, Min[3, Length[pdfFiles]]]}];
    StringRiffle[texts, "\n---\n"]
  ];

(* ノートブックの現在のアタッチメントリストを取得する *)
iDocGetCurrentAttachments[nb_NotebookObject] :=
  Module[{atts},
    atts = Quiet[NBAccess`NBHistoryGetAttachments[nb, "history"]];
    If[ListQ[atts], atts, {}]
  ];

(* セルの refSources を取得する。
   形式: {{"filepath.pdf", All}, {"other.pdf", {1, 3, 5}}, ...}
   または旧形式（文字列リスト）も受け付ける *)
iDocGetRefSources[nb_NotebookObject, cellIdx_Integer] :=
  Module[{raw},
    raw = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagRefSources];
    Which[
      ListQ[raw] && Length[raw] > 0 && ListQ[First[raw]], raw,
      ListQ[raw], {#, All} & /@ raw,  (* 旧形式: 文字列リスト → All ページ *)
      True, {}]
  ];

(* セルに refSources を設定する *)
iDocSetRefSources[nb_NotebookObject, cellIdx_Integer, sources_List] :=
  NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagRefSources, sources];

(* PDF ファイルから指定ページのテキストを抽出する。
   pages = All → 全ページ（上限あり）、pages = {1, 3, 5} → 指定ページのみ *)
iDocExtractPDFPages[filePath_String, pages_] :=
  Module[{txt, nPages, selectedPages, result = ""},
    If[!FileExistsQ[filePath], Return[""]];
    If[pages === All,
      txt = Quiet[Check[Import[filePath, "Plaintext"], ""]];
      If[StringQ[txt], Return[StringTake[txt, Min[4000, StringLength[txt]]]]];
      Return[""]];
    (* ページ指定: Import で個別ページ抽出を試みる *)
    nPages = Quiet[Check[Import[filePath, {"PageCount"}], 0]];
    If[!IntegerQ[nPages] || nPages === 0,
      (* PageCount 取得失敗: 全文フォールバック *)
      txt = Quiet[Check[Import[filePath, "Plaintext"], ""]];
      If[StringQ[txt], Return[StringTake[txt, Min[4000, StringLength[txt]]]]];
      Return[""]];
    selectedPages = Select[pages, IntegerQ[#] && 1 <= # <= nPages &];
    If[Length[selectedPages] === 0, Return[""]];
    Do[
      Module[{pageTxt},
        pageTxt = Quiet[Check[Import[filePath, {"Plaintext", p}], ""]];
        If[StringQ[pageTxt] && StringLength[pageTxt] > 0,
          result = result <> "[Page " <> ToString[p] <> "]\n" <> pageTxt <> "\n\n"]],
    {p, selectedPages}];
    StringTake[result, Min[4000, StringLength[result]]]
  ];

(* セル固有の PDF コンテキストを抽出する。
   refSources が設定されていればそれを使い、なければ全アタッチメントにフォールバック。 *)
iDocExtractCellPDFContext[nb_NotebookObject, cellIdx_Integer] :=
  Module[{refs, texts = {}, atts, pdfFiles},
    refs = iDocGetRefSources[nb, cellIdx];
    If[Length[refs] > 0,
      (* refSources が設定済み: 指定ソース (File/URL/sv URI)・ページのみ抽出 *)
      Do[
        Module[{f = ref[[1]], pages = ref[[2]], txt, label},
          txt = iDocExtractSourceText[f, pages];
          label = If[iDocRefSourceKind[f] === "File", FileNameTake[f], f];
          If[StringLength[txt] > 0,
            AppendTo[texts, "[" <> label <> "]\n" <> txt]]],
      {ref, refs}];
      Return[StringRiffle[texts, "\n---\n"]]];
    (* フォールバック: ノートブックの全アタッチメント *)
    iDocExtractPDFContext[nb]
  ];

(* 依存資料編集ダイアログ *)
DocEditRefSources[nb_NotebookObject, cellIdx_Integer] :=
  Module[{refs, atts, candidates, dlgRefs, dispNames},
    refs = iDocGetRefSources[nb, cellIdx];
    atts = iDocGetCurrentAttachments[nb];
    (* 候補 = 全アタッチメント + 既設定の URL/sv 等アタッチメント外ソース *)
    candidates = DeleteDuplicates @ Join[atts,
      Select[First /@ refs, !MemberQ[atts, #] &]];
    dispNames = Map[
      If[iDocRefSourceKind[#] === "File", FileNameTake[#],
        StringTake[#, UpTo[50]]] &, candidates];
    (* ダイアログ用: {表示名, ページ指定文字列, ソース文字列, 有効フラグ} *)
    dlgRefs = Table[
      Module[{existing, pageStr},
        existing = Select[refs, #[[1]] === candidates[[i]] &];
        pageStr = If[Length[existing] > 0,
          Module[{ps = existing[[1, 2]]},
            If[ps === All, "All", StringRiffle[ToString /@ ps, ","]]],
          ""];
        {dispNames[[i]], pageStr, candidates[[i]], pageStr =!= ""}],
    {i, Length[candidates]}];
    If[Length[dlgRefs] === 0,
      MessageDialog[iL["アタッチされた資料がありません。",
        "No attachments found."]];
      Return[$Failed]];
    DialogInput[
      DynamicModule[{rows = dlgRefs},
      Column[{
        Style[iL["依存資料", "Reference Sources"], Bold, 12],
        Style[iL["ページ: 数字をカンマ区切り (例: 1,3,5) または All",
          "Pages: comma-separated numbers (e.g. 1,3,5) or All"], 8, GrayLevel[0.5]],
        Spacer[3],
        Dynamic[Column[
          Table[
            Row[{
              Checkbox[Dynamic[rows[[i, 4]]]],
              Style[" " <> rows[[i, 1]], 10],
              Spacer[5],
              InputField[Dynamic[rows[[i, 2]]], String, FieldSize -> 10]
            }],
          {i, Length[rows]}], Spacings -> 0.3]],
        Spacer[5],
        Row[{
          DefaultButton[(
            Module[{newRefs = {}},
              Do[
                If[rows[[j, 4]],
                  Module[{pages, pageStr = StringTrim[rows[[j, 2]]]},
                    pages = If[pageStr === "" || ToLowerCase[pageStr] === "all",
                      All,
                      Quiet[ToExpression["{" <> pageStr <> "}"]]];
                    If[!ListQ[pages], pages = All];
                    AppendTo[newRefs, {rows[[j, 3]], pages}]]],
              {j, Length[rows]}];
              iDocSetRefSources[nb, cellIdx, newRefs]];
            DialogReturn[])],
          CancelButton[DialogReturn[]]
        }, Spacer[10]]
      }, Alignment -> Left]],
      WindowTitle -> iL["依存資料", "Reference Sources"],
      WindowSize -> {320, Automatic}]
  ];

iDocEditRefSourcesAction[] :=
  Module[{nb, cellIdx},
    {nb, cellIdx} = iDocResolveTargetCell[];
    If[cellIdx === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    DocEditRefSources[nb, cellIdx]
  ];


(* ============================================================
   参照ソース解決 (File / URL / sv URI) + cite キーレジストリ

   refSources のソース文字列はローカルファイルパスに加えて
   http(s) URL / SourceVault URI (sv://..) を許容する。
   - 解決: ClaudeAttach キャッシュ (claude_attachments) →
           SourceVault raw snapshot の順でローカルファイルへ落とす。
   - cite レジストリ: アタッチメント・refSources・Bibliography セルから
     <<cite:key>> → ソースの対応表を構築し、指示セル内の
     「<<cite:owens2008>> に従って書く」等の参照を解決する。
   ============================================================ *)

(* ソース文字列の種別: "File" | "URL" | "SV" *)
iDocRefSourceKind[src_String] :=
  Which[
    StringStartsQ[src, "sv://"], "SV",
    StringMatchQ[src, ("http://" | "https://") ~~ __], "URL",
    True, "File"];

(* ソース文字列 → 読めるローカルファイル。未解決は "" *)
iDocResolveRefSourceFile[src_String] :=
  Module[{kind, f},
    kind = iDocRefSourceKind[src];
    If[kind === "File",
      Return[If[FileExistsQ[src], src, ""]]];
    (* URL / SV: ClaudeAttach キャッシュを優先 *)
    If[Length[DownValues[ClaudeCode`ClaudeAttachmentCachedFile]] > 0,
      f = Quiet @ Check[ClaudeCode`ClaudeAttachmentCachedFile[src], $Failed];
      If[StringQ[f] && FileExistsQ[f], Return[f]]];
    (* SourceVault raw snapshot (弱結合: 未ロードならスキップ) *)
    If[Length[Names["SourceVault`SourceVaultResolveReference"]] > 0 &&
       Length[DownValues[SourceVault`SourceVaultResolveReference]] > 0,
      Module[{r = Quiet @ Check[
          SourceVault`SourceVaultResolveReference[src], $Failed]},
        If[AssociationQ[r] && Lookup[r, "Status", ""] === "OK" &&
           StringQ[Lookup[r, "File", ""]] && r["File"] =!= "" &&
           FileExistsQ[r["File"]],
          Return[r["File"]]]]];
    ""
  ];

(* ソースの表示タイトル: アタッチメタ title → キャッシュファイル名 (hash 除去)
   → ソース文字列そのもの *)
iDocRefSourceTitle[src_String] :=
  Module[{f, meta, t, base},
    f = iDocResolveRefSourceFile[src];
    meta = If[f =!= "" &&
        Length[DownValues[ClaudeCode`ClaudeAttachmentMetadata]] > 0,
      Quiet @ Check[ClaudeCode`ClaudeAttachmentMetadata[f], <||>], <||>];
    If[!AssociationQ[meta], meta = <||>];
    t = Lookup[meta, "title", ""];
    If[StringQ[t] && t =!= "", Return[t]];
    If[f =!= "",
      base = StringReplace[FileBaseName[f],
        RegularExpression["\\.[0-9a-f]{8}$"] -> ""];
      If[base =!= "", Return[base]]];
    src
  ];

(* タイトル/名前文字列から cite キー・著者・年を推定する。
   iDocParsePDFFileName の空白・括弧対応版 (URL/sv タイトル向け)。 *)
iDocParseRefName[name_String] :=
  Module[{year = "", author = "", parts, key},
    Module[{ym = StringCases[name, RegularExpression["(19|20)\\d{2}"]]},
      If[Length[ym] > 0, year = First[ym]]];
    parts = StringSplit[name,
      {" ", "-", "_", ".", ",", "(", ")", ":", ";", "\t"}];
    parts = Select[parts,
      StringLength[#] > 1 && !StringMatchQ[#, NumberString] &];
    If[author === "" && Length[parts] > 0, author = First[parts]];
    key = ToLowerCase[StringReplace[author,
      RegularExpression["[^\\p{L}\\p{N}]"] -> ""]] <> year;
    {key, author, year}
  ];

(* ソースからテキスト抽出 (種別を問わない汎用版)。
   PDF はページ指定抽出、それ以外 (HTML/テキスト等) は Plaintext 全文 (上限 4000)。 *)
iDocExtractSourceText[src_String, pages_] :=
  Module[{f, ext, txt},
    f = iDocResolveRefSourceFile[src];
    If[f === "", Return[""]];
    ext = ToLowerCase[FileExtension[f]];
    If[ext === "pdf", Return[iDocExtractPDFPages[f, pages]]];
    txt = Quiet[Check[Import[f, "Plaintext"], ""]];
    If[!StringQ[txt], Return[""]];
    StringTake[txt, Min[4000, StringLength[txt]]]
  ];

(* アタッチメントキャッシュパスを現マシンに合わせて再解決する。
   claude_attachments は Dropbox 共有ディレクトリなので、他マシンの絶対パス
   (例 F:\Dropbox\...) はローカルのキャッシュディレクトリ + ファイル名で
   読み替えられる。見つからなければ ""。 *)
iDocRebaseAttachPath[path_String] :=
  If[FileExistsQ[path], path,
    Module[{cand = Quiet @ Check[
        FileNameJoin[{Global`$packageDirectory,
          "claude_attachments", FileNameTake[path]}], ""]},
      If[StringQ[cand] && cand =!= "" && FileExistsQ[cand], cand, ""]]];

(* アタッチメント (キャッシュパス + メタ情報) から cite レジストリエントリを導出。
   戻り値: {key, <|"Source", "File", "Title", "Author", "Year"|>} *)
iDocRegistryEntryFromMeta[att_String, info0_] :=
  Module[{info = info0, srcRef, title, nameForKey, key, author, year, file},
    If[!AssociationQ[info], info = <||>];
    srcRef = Which[
      StringQ[Lookup[info, "svURI", None]], info["svURI"],
      StringQ[Lookup[info, "source", None]] &&
        iDocRefSourceKind[Lookup[info, "source", ""]] =!= "File",
        info["source"],
      True, att];
    file = iDocRebaseAttachPath[att];
    If[file === "" && srcRef =!= att,
      file = iDocResolveRefSourceFile[srcRef]];
    title = Lookup[info, "title", ""];
    nameForKey = If[StringQ[title] && title =!= "", title,
      StringReplace[FileBaseName[att],
        RegularExpression["\\.[0-9a-f]{8}$"] -> ""]];
    {key, author, year} = If[iDocRefSourceKind[srcRef] === "File",
      iDocParsePDFFileName[att],
      iDocParseRefName[nameForKey]];
    {key, <|"Source" -> srcRef, "File" -> file,
      "Title" -> nameForKey, "Author" -> author, "Year" -> year|>}
  ];

(* cite キーレジストリ構築:
   <|key -> <|"Source", "File", "Title", "Author", "Year"|>, ...|>
   1. このノートブックのアタッチメントからキー導出
   2. 各セルの refSources のうち未収載ソース
   3. グローバルアタッチメントメタ DB (_meta.json = 他ノートブック/過去
      セッションのアタッチ)。現マシンで実体が読めるもののみ弱い候補として追加
   4. Bibliography セル (キー明示 → 書誌情報を上書き)  *)
iDocBuildCiteRegistry[nb_NotebookObject] :=
  Module[{atts, allMeta, reg = <||>, bib, addEntry, coveredQ},
    addEntry = Function[{key0, entry},
      Module[{key = key0},
        If[key === "", key = "ref" <> ToString[Length[reg] + 1]];
        If[KeyExistsQ[reg, key],
          If[reg[key]["Source"] =!= entry["Source"],
            key = key <> "-" <> ToString[Length[reg] + 1];
            reg[key] = entry],
          reg[key] = entry]]];
    coveredQ = Function[{srcOrFile},
      StringQ[srcOrFile] && srcOrFile =!= "" &&
        AnyTrue[Values[reg],
          (#["Source"] === srcOrFile || #["File"] === srcOrFile) &]];
    atts = iDocGetCurrentAttachments[nb];
    allMeta = If[Length[DownValues[ClaudeCode`ClaudeAttachmentMetadata]] > 0,
      Quiet @ Check[ClaudeCode`ClaudeAttachmentMetadata[], <||>], <||>];
    If[!AssociationQ[allMeta], allMeta = <||>];
    (* 1. このノートブックのアタッチメント *)
    Do[
      Module[{ke = iDocRegistryEntryFromMeta[att, Lookup[allMeta, att, <||>]]},
        addEntry[ke[[1]], ke[[2]]]],
      {att, atts}];
    (* 2. refSources 済みソース (未収載のもの) *)
    Module[{nCells = NBAccess`NBCellCount[nb]},
      Do[
        Do[
          Module[{s = ref[[1]], title2, k2, a2, y2, f2},
            If[!coveredQ[s],
              title2 = iDocRefSourceTitle[s];
              {k2, a2, y2} = If[iDocRefSourceKind[s] === "File",
                iDocParsePDFFileName[s],
                iDocParseRefName[title2]];
              f2 = iDocResolveRefSourceFile[s];
              addEntry[k2, <|"Source" -> s, "File" -> f2,
                "Title" -> title2, "Author" -> a2, "Year" -> y2|>]]],
          {ref, iDocGetRefSources[nb, i]}],
        {i, nCells}]];
    (* 3. グローバルアタッチメントメタ DB: 別ノートブックでアタッチした文献も
       cite できるようにする (result4 検証で発覚した制限の解消)。
       現マシンでファイル実体が解決できるもののみ追加。
       キー衝突時は先着優先なので、投入順を「明示 Title あり → cachedAt 新しい順」
       にソートし、ユーザーが Title を指定した新しいアタッチが基底キーを取るように
       する (result5 検証: 旧ファイル名由来エントリがキーを先取りした問題の対策)。 *)
    Module[{globals = KeyValueMap[List, allMeta]},
      globals = SortBy[globals,
        Function[{pi},
          Module[{info = pi[[2]]},
            If[!AssociationQ[info], {2, 0},
              {If[StringQ[Lookup[info, "title", None]] &&
                  Lookup[info, "title", ""] =!= "", 0, 1],
               -Quiet @ Check[
                  AbsoluteTime[Lookup[info, "cachedAt", ""]], 0]}]]]];
      Do[
        Module[{path = pi[[1]], info = pi[[2]], ke, entry},
          If[AssociationQ[info] && !coveredQ[path],
            ke = iDocRegistryEntryFromMeta[path, info];
            entry = ke[[2]];
            If[entry["File"] =!= "" &&
               !coveredQ[entry["Source"]] && !coveredQ[entry["File"]],
              addEntry[ke[[1]], entry]]]],
        {pi, globals}]];
    (* 4. Bibliography セル: キー明示 (書誌情報を上書き、File/Source は保持) *)
    bib = iDocCollectBibliography[nb];
    KeyValueMap[
      Function[{k, e},
        reg[k] = Join[
          Lookup[reg, k, <|"Source" -> "", "File" -> ""|>],
          <|"Author" -> Lookup[e, "Author", ""],
            "Year" -> Lookup[e, "Year", ""],
            "Title" -> Lookup[e, "Title", ""]|>]],
      bib];
    reg
  ];

(* テキスト中の <<cite:key>> キー一覧 *)
iDocCiteKeysInText[text_String] :=
  DeleteDuplicates @ StringCases[text,
    RegularExpression["<<cite:([^>]+)>>"] -> "$1"];

(* 指示テキスト中の <<cite:key>> を解決したプロンプトコンテキストブロック。
   cite が無ければ ""。
   展開/同期の本流に挟まるため、いかなる失敗でも "" に落ちる
   (レガシー環境 = SourceVault 未ロードでも展開を壊さない)。 *)
iDocCiteContext[nb_NotebookObject, ideaText_String] :=
  Quiet @ Check[iDocCiteContextCore[nb, ideaText], ""];
iDocCiteContext[___] := "";

iDocCiteContextCore[nb_NotebookObject, ideaText_String] :=
  Module[{keys, reg, lines},
    keys = iDocCiteKeysInText[ideaText];
    If[Length[keys] === 0, Return[""]];
    reg = Quiet @ Check[iDocBuildCiteRegistry[nb], <||>];
    lines = Map[
      Function[k,
        Module[{e = Lookup[reg, k, None], line, sibs},
          line = Which[
            AssociationQ[e] && StringQ[Lookup[e, "File", ""]] &&
              e["File"] =!= "" && FileExistsQ[e["File"]],
              "cite:" <> k <> " = " <> Lookup[e, "Author", ""] <> " " <>
                Lookup[e, "Year", ""] <> ", " <> Lookup[e, "Title", ""] <>
                "\n  source: " <> ToString @ Lookup[e, "Source", ""] <>
                "\n  FILE (READ this file for the cited content): " <> e["File"],
            AssociationQ[e],
              "cite:" <> k <> " = " <> Lookup[e, "Author", ""] <> " " <>
                Lookup[e, "Year", ""] <> ", " <> Lookup[e, "Title", ""] <>
                "\n  source: " <> ToString @ Lookup[e, "Source", ""] <>
                " (no local file; use bibliographic info only)",
            True,
              "cite:" <> k <>
                " = UNRESOLVED (no matching attachment or bibliography entry)"];
          (* キー衝突で退避された同基底キー (key-N) があれば注記して可視化 *)
          sibs = Select[Keys[reg],
            StringMatchQ[#, k ~~ "-" ~~ Repeated[DigitCharacter]] &];
          If[Length[sibs] > 0,
            line = line <>
              "\n  note: other documents share this base key: " <>
              StringRiffle[
                Map[(# <> " = " <>
                  ToString @ Lookup[Lookup[reg, #, <||>], "Title", ""]) &,
                  sibs], "; "]];
          line]],
      keys];
    "=== Cited references (the instruction refers to these via <<cite:key>>) ===\n" <>
      StringRiffle[lines, "\n"] <> "\n" <>
      "Rules: base the cited content ONLY on these sources (READ the FILE when given). " <>
      "Keep each <<cite:key>> marker verbatim in the output at the natural citation position.\n" <>
      "=== End cited references ===\n\n"
  ];

(* 指示テキスト中の <<cite:key>> から refSources リスト {{src, All}..} を構築。
   失敗時は {} (レガシー環境でも展開完了処理を壊さない)。 *)
iDocCitedRefSources[nb_NotebookObject, ideaText_String] :=
  Quiet @ Check[iDocCitedRefSourcesCore[nb, ideaText], {}];
iDocCitedRefSources[___] := {};

iDocCitedRefSourcesCore[nb_NotebookObject, ideaText_String] :=
  Module[{keys, reg, srcs = {}},
    keys = iDocCiteKeysInText[ideaText];
    If[Length[keys] === 0, Return[{}]];
    reg = Quiet @ Check[iDocBuildCiteRegistry[nb], <||>];
    Do[
      Module[{e = Lookup[reg, k, None], s},
        If[AssociationQ[e],
          s = Lookup[e, "Source", ""];
          If[!StringQ[s] || s === "", s = Lookup[e, "File", ""]];
          If[StringQ[s] && s =!= "" && !MemberQ[First /@ srcs, s],
            AppendTo[srcs, {s, All}]]]],
      {k, keys}];
    srcs
  ];


(* ============================================================
   自動引用挿入 (Auto-Citation) — 非同期チェーン実行
   
   Phase 1: refSources から文献リスト構築 + LLM で書誌情報を正確化
   Phase 2: 各セルのパラグラフに代表引用を1つ挿入
   Phase 3: 未引用文献を関連パラグラフに配置 / 無関係なら取り消し
   Phase 5: Bibliography セルを生成/更新
   ============================================================ *)

(* PDF ファイル名から引用キー・著者・年を推定する *)
iDocParsePDFFileName[path_String] :=
  Module[{name, parts, year = "", author = "", key},
    name = FileBaseName[path];
    Module[{yearMatch = StringCases[name, RegularExpression["(\\d{4})"] -> "$1"]},
      If[Length[yearMatch] > 0, year = First[yearMatch]]];
    parts = StringSplit[name, {"-", "_", "."}];
    Do[If[!StringMatchQ[p, NumberString] && StringLength[p] > 1,
      author = p; Break[]], {p, parts}];
    If[author === "" && Length[parts] > 0, author = First[parts]];
    key = ToLowerCase[author] <> year;
    {key, author, year}
  ];

(* 初期文献データベースを refSources から構築する。
   ソースはファイルパスに加えて URL / sv URI を許容する
   ("SourceKind" キーで区別、"FilePath" にはソース文字列をそのまま保持)。 *)
iDocBuildBibFromRefSources[nb_NotebookObject] :=
  Module[{nCells, refs, bib = <||>, seen = <||>},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      refs = iDocGetRefSources[nb, i];
      Do[Module[{f = ref[[1]], key, author, year, kind, title},
        If[!KeyExistsQ[seen, f],
          seen[f] = True;
          kind = iDocRefSourceKind[f];
          If[kind === "File",
            {key, author, year} = iDocParsePDFFileName[f];
            title = FileBaseName[f],
            (* URL / SV: タイトルから推定 *)
            title = iDocRefSourceTitle[f];
            {key, author, year} = iDocParseRefName[title]];
          If[key === "", key = "ref" <> ToString[Length[bib] + 1]];
          If[KeyExistsQ[bib, key],
            key = key <> "-" <> ToString[Length[bib] + 1]];
          bib[key] = <|"Author" -> author, "Year" -> year,
            "Title" -> title, "FilePath" -> f, "SourceKind" -> kind,
            "CiteKey" -> key, "Enriched" -> False, "AutoInserted" -> False,
            "Unrelated" -> False|>]],
      {ref, refs}],
    {i, nCells}];
    bib
  ];

(* セルの refSources から引用キーリストを取得する *)
iDocCellCiteKeys[nb_NotebookObject, cellIdx_Integer, bibDB_Association] :=
  Module[{refs, keys = {}},
    refs = iDocGetRefSources[nb, cellIdx];
    Do[Module[{f = ref[[1]]},
      Do[If[bibDB[k]["FilePath"] === f,
        AppendTo[keys, k]; Break[]], {k, Keys[bibDB]}]],
    {ref, refs}];
    keys
  ];

(* Phase 1: LLM で書誌情報を正確化 *)
iDocEnrichBibPrompt[pdfText_String, fileName_String] :=
  "You are a bibliographic reference expert. " <>
  "Extract the EXACT bibliographic information for the paper from the text below.
" <>
  "If the text is insufficient, use your knowledge to identify the paper from the filename.

" <>
  "Filename: " <> fileName <> "

" <>
  "CRITICAL: Output ONLY in this exact format, one field per line:
" <>
  "Author: <full author names>
Year: <year>
Title: <exact title>
" <>
  "Journal: <journal or Book/Thesis/Preprint>
" <>
  "Volume: <volume or empty>
Pages: <pages or empty>

" <>
  "Paper text (first pages):
" <>
  StringTake[pdfText, Min[3000, StringLength[pdfText]]];

iDocParseEnrichResponse[response_String] :=
  Module[{lines, result = <||>},
    lines = StringSplit[response, "
"];
    Do[Which[
      StringStartsQ[line, "Author:"],
        result["Author"] = StringTrim[StringDrop[line, 7]],
      StringStartsQ[line, "Year:"],
        result["Year"] = StringTrim[StringDrop[line, 5]],
      StringStartsQ[line, "Title:"],
        result["Title"] = StringTrim[StringDrop[line, 6]],
      StringStartsQ[line, "Journal:"],
        result["Journal"] = StringTrim[StringDrop[line, 8]],
      StringStartsQ[line, "Volume:"],
        result["Volume"] = StringTrim[StringDrop[line, 7]],
      StringStartsQ[line, "Pages:"],
        result["Pages"] = StringTrim[StringDrop[line, 6]]],
    {line, lines}];
    result
  ];

iDocEnrichBibChain[nb_, bibDB_, keys_, pos_, completionFn_, fb_] :=
  If[pos > Length[keys],
    completionFn[bibDB],
    Module[{key = keys[[pos]], entry, pdfText, prompt},
      entry = bibDB[key];
      If[TrueQ[entry["Enriched"]],
        iDocEnrichBibChain[nb, bibDB, keys, pos + 1, completionFn, fb],
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["文献情報を取得中: ", "Enriching bibliography: "] <>
            ToString[pos] <> "/" <> ToString[Length[keys]]];
        pdfText = If[StringQ[entry["FilePath"]],
          iDocExtractSourceText[entry["FilePath"], All], ""];
        prompt = iDocEnrichBibPrompt[
          If[StringQ[pdfText], pdfText, ""],
          If[Lookup[entry, "SourceKind", "File"] === "File",
            FileNameTake[entry["FilePath"]],
            ToString @ Lookup[entry, "Title", entry["FilePath"]] <>
              " (" <> entry["FilePath"] <> ")"]];
        NBAccess`$NBLLMQueryFunc[prompt,
          Function[response,
            Module[{parsed, updatedDB = bibDB},
              If[StringQ[response] && StringContainsQ[response, "Author:"],
                parsed = iDocParseEnrichResponse[response];
                If[KeyExistsQ[parsed, "Author"],
                  updatedDB[key] = Join[updatedDB[key], parsed,
                    <|"Enriched" -> True|>]]];
              iDocEnrichBibChain[nb, updatedDB, keys, pos + 1, completionFn, fb]]],
          (* 資料の本文を送るので、資料を付けたセルの PL に従う (2026-12-20) *)
          nb, PrivacyLevel -> iDocBibPrivacyLevel[nb], Fallback -> fb]]]
  ];

(* Phase 2: 各セルに代表引用を1つ挿入 *)
iDocInsertCitePrompt[text_String, citeKey_String, bibEntry_Association] :=
  "Insert a single citation marker into the following paragraph.

" <>
  "Reference: " <> citeKey <> " = " <>
    bibEntry["Author"] <> " (" <> bibEntry["Year"] <> "). " <>
    Lookup[bibEntry, "Title", ""] <> "

" <>
  "Rules:
" <>
  "- Insert exactly ONE <<cite:" <> citeKey <> ">> at the MOST appropriate position
" <>
  "- Best: after mentioning the author/work, or after a claim from this reference
" <>
  "- If author with year appears (e.g. Morita (1996)), convert to Morita <<cite:" <> citeKey <> ">>
" <>
  "- Do NOT change any text content
" <>
  "- If already contains <<cite:" <> citeKey <> ">>, output unchanged
" <>
  "- CRITICAL: Output ONLY the text with the citation inserted

" <>
  "Text:
" <> text;

iDocCiteCellChain[nb_, bibDB_, cellIdxs_, pos_, completionFn_, fb_] :=
  If[pos > Length[cellIdxs],
    completionFn[],
    Module[{cellIdx = cellIdxs[[pos]], mode, text, citeKeys, key, entry, prompt},
      NBAccess`NBInvalidateCellsCache[nb];
      mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
      If[mode === "idea" || iDocIsMetaCell[nb, cellIdx],
        iDocCiteCellChain[nb, bibDB, cellIdxs, pos + 1, completionFn, fb];
        Return[]];
      citeKeys = iDocCellCiteKeys[nb, cellIdx, bibDB];
      text = NBAccess`NBCellGetText[nb, cellIdx];
      If[Length[citeKeys] === 0 || !StringQ[text] || StringLength[text] < 20,
        iDocCiteCellChain[nb, bibDB, cellIdxs, pos + 1, completionFn, fb];
        Return[]];
      key = First[citeKeys];
      If[StringContainsQ[text, "<<cite:" <> key <> ">>"],
        iDocCiteCellChain[nb, bibDB, cellIdxs, pos + 1, completionFn, fb];
        Return[]];
      entry = bibDB[key];
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["引用挿入中: ", "Inserting citations: "] <>
          ToString[pos] <> "/" <> ToString[Length[cellIdxs]]];
      prompt = iDocInsertCitePrompt[text, key, entry];
      iDocSetJobAnchorCell[nb, cellIdx];
      With[{nb2 = nb, ci = cellIdx, db = bibDB, idxs = cellIdxs,
            p = pos, cfn = completionFn, f = fb},
        NBAccess`$NBLLMQueryFunc[prompt,
          Function[response,
            If[StringQ[response] && StringLength[response] > StringLength[text] * 0.3 &&
               StringContainsQ[response, "<<cite:"],
              NBAccess`NBInvalidateCellsCache[nb2];
              NBAccess`NBCellWriteText[nb2, ci, StringTrim[response]];
              NBAccess`NBCellSetTaggingRule[nb2, ci,
                $iDocTagCleanText, StringTrim[response]]];
            iDocCiteCellChain[nb2, db, idxs, p + 1, cfn, f]],
          nb, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb, cellIdx],
          Fallback -> fb]]]
  ];

(* Phase 3: 未引用文献の処理 *)
iDocFindUncitedKeys[nb_NotebookObject, bibDB_Association] :=
  Module[{nCells, allText = "", cited = {}},
    nCells = NBAccess`NBCellCount[nb];
    Do[If[!iDocIsMetaCell[nb, i],
      Module[{t = NBAccess`NBCellGetText[nb, i]},
        If[StringQ[t], allText = allText <> t]]],
    {i, nCells}];
    Do[If[StringContainsQ[allText, "<<cite:" <> k <> ">>"],
      AppendTo[cited, k]], {k, Keys[bibDB]}];
    Complement[Keys[bibDB], cited]
  ];

iDocPlaceUncitedPrompt[uncitedKey_String, bibEntry_Association,
    paragraphs_List] :=
  "You have an uncited reference that needs to be placed in the document.

" <>
  "Reference: " <> uncitedKey <> " = " <>
    bibEntry["Author"] <> " (" <> bibEntry["Year"] <> "). " <>
    Lookup[bibEntry, "Title", ""] <> "

" <>
  "Paragraphs (numbered):
" <>
    StringRiffle[MapIndexed[
      "[" <> ToString[First[#2]] <> "] " <>
        StringTake[#1, Min[200, StringLength[#1]]] <> "..." &,
      paragraphs], "
"] <> "

" <>
  "Rules:
" <>
  "- If this reference is related to any paragraph, output: PLACE <number>
" <>
  "- If clearly unrelated to ALL paragraphs, output: UNRELATED
" <>
  "- Output ONLY one of these two formats";

iDocPlaceUncitedChain[nb_, bibDB_, uncitedKeys_, pos_, completionFn_, fb_,
    paragraphs_, paraIdxs_] :=
  If[pos > Length[uncitedKeys],
    completionFn[bibDB],
    Module[{key = uncitedKeys[[pos]], entry, prompt},
      entry = bibDB[key];
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["未引用文献を配置中: ", "Placing uncited: "] <>
          ToString[pos] <> "/" <> ToString[Length[uncitedKeys]]];
      prompt = iDocPlaceUncitedPrompt[key, entry, paragraphs];
      With[{nb2 = nb, db = bibDB, uks = uncitedKeys, p = pos,
            cfn = completionFn, f = fb, pIdxs = paraIdxs, k = key,
            paras = paragraphs},
        NBAccess`$NBLLMQueryFunc[prompt,
          Function[response,
            Module[{updatedDB = db, placeNum, targetIdx, targetText},
              If[StringQ[response],
                Which[
                  StringStartsQ[StringTrim[response], "UNRELATED"],
                    updatedDB[k] = Join[updatedDB[k], <|"Unrelated" -> True|>],
                  StringStartsQ[StringTrim[response], "PLACE"],
                    placeNum = Quiet[ToExpression[
                      StringTrim[StringReplace[response, "PLACE" -> ""]]]];
                    If[IntegerQ[placeNum] && 1 <= placeNum <= Length[pIdxs],
                      targetIdx = pIdxs[[placeNum]];
                      NBAccess`NBInvalidateCellsCache[nb2];
                      targetText = NBAccess`NBCellGetText[nb2, targetIdx];
                      If[StringQ[targetText] &&
                         !StringContainsQ[targetText, "<<cite:" <> k <> ">>"],
                        Module[{newText = targetText <> " <<cite:" <> k <> ">>"},
                          NBAccess`NBCellWriteText[nb2, targetIdx, newText];
                          NBAccess`NBCellSetTaggingRule[nb2, targetIdx,
                            $iDocTagCleanText, newText]]]]
                ]];
              iDocPlaceUncitedChain[nb2, updatedDB, uks, p + 1, cfn, f,
                paras, pIdxs]]],
          (* 全段落の冒頭を 1 つの問い合わせに載せるので、その中の最大の PL に従う (2026-12-20) *)
          nb, PrivacyLevel -> Max[iDocBibPrivacyLevel[nb],
            NBAccess`NBCellPrivacyLevel[nb, #] & /@ paraIdxs], Fallback -> fb]]]
  ];

(* Phase 5: Bibliography セル生成/更新 *)
iDocGenerateBibCell[nb_NotebookObject, bibDB_Association] :=
  Module[{existingBib, mergedBib, nCells, bibCellIdx = 0, bibText, bibCell,
          normalEntries, unrelatedEntries},
    existingBib = iDocCollectBibliography[nb];
    mergedBib = existingBib;
    Do[If[!KeyExistsQ[mergedBib, key], mergedBib[key] = bibDB[key]],
      {key, Keys[bibDB]}];
    If[Length[mergedBib] === 0, Return[]];
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];
    Do[If[NBAccess`NBCellStyle[nb, i] === "Bibliography",
      bibCellIdx = i; Break[]], {i, nCells}];
    normalEntries = Select[Keys[mergedBib],
      !TrueQ[Lookup[mergedBib[#], "Unrelated", False]] &];
    unrelatedEntries = Select[Keys[mergedBib],
      TrueQ[Lookup[mergedBib[#], "Unrelated", False]] &];
    bibText = "{" <> StringRiffle[
      Prepend[
        Join[
          (Module[{e = mergedBib[#]},
            "{\"" <> # <> "\", \"" <> Lookup[e, "Author", "?"] <>
            "\", \"" <> Lookup[e, "Year", "?"] <> "\", \"" <>
            Lookup[e, "Title", "?"] <>
            If[StringQ[Lookup[e, "Journal", ""]] &&
               StringLength[Lookup[e, "Journal", ""]] > 0,
              ", " <> e["Journal"] <>
              If[StringQ[Lookup[e, "Volume", ""]] &&
                 StringLength[e["Volume"]] > 0, " " <> e["Volume"], ""] <>
              If[StringQ[Lookup[e, "Pages", ""]] &&
                 StringLength[e["Pages"]] > 0, ", pp. " <> e["Pages"], ""],
              ""] <>
            (* URL / sv URI ソースは出典を併記 *)
            If[Lookup[e, "SourceKind", "File"] =!= "File" &&
               StringQ[Lookup[e, "FilePath", ""]] && e["FilePath"] =!= "",
              " <" <> e["FilePath"] <> ">", ""] <> "\"}"] & /@ normalEntries),
          (Module[{e = mergedBib[#]},
            "{\"" <> # <> "\", \"" <> Lookup[e, "Author", "?"] <>
            "\", \"" <> Lookup[e, "Year", "?"] <>
            "\", \"UNRELATED: " <> Lookup[e, "Title", "?"] <>
            "\"}"] & /@ unrelatedEntries)],
        "{<<Key>>, <<Author>>, <<Year>>, <<Title>>}"],
      ", "] <> "}";
    If[bibCellIdx > 0,
      NBAccess`NBInvalidateCellsCache[nb];
      NBAccess`NBCellWriteText[nb, bibCellIdx, bibText],
      bibCell = Cell[bibText, "Bibliography",
        Sequence @@ $iDocBibliographyCellOpts];
      SelectionMove[nb, After, Notebook];
      NotebookWrite[nb, bibCell]];
  ];

(* メインオーケストレータ *)
DocAutoInsertCitations[nb_NotebookObject] :=
  Module[{bibDB, nCells, cellsWithRefs = {}, paragraphs = {}, paraIdxs = {},
          fb},
    NBAccess`NBInvalidateCellsCache[nb];
    bibDB = iDocBuildBibFromRefSources[nb];
    If[Length[bibDB] === 0,
      MessageDialog[iL["依存資料が設定されたセルがありません。
" <>
        "「依存資料」ボタンでセルに資料を関連付けてください。",
        "No cells have reference sources set.
" <>
        "Use Ref Src button to associate sources with cells."]];
      Return[$Failed]];
    fb = ClaudeCode`GetPaletteFallback[];
    nCells = NBAccess`NBCellCount[nb];
    Do[If[!iDocIsMetaCell[nb, i],
      Module[{mode = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagMode],
              text = NBAccess`NBCellGetText[nb, i]},
        If[Length[iDocGetRefSources[nb, i]] > 0 && mode =!= "idea",
          AppendTo[cellsWithRefs, i]];
        If[StringQ[text] && StringLength[text] > 30 && mode =!= "idea",
          AppendTo[paragraphs, text]; AppendTo[paraIdxs, i]]]],
    {i, nCells}];
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["自動引用: 書誌情報を取得中...", "Auto-cite: enriching bibliography..."]];
    iDocEnrichBibChain[nb, bibDB, Keys[bibDB], 1,
      Function[enrichedDB,
        Quiet[CurrentValue[nb, WindowStatusArea] =
          iL["自動引用: 引用を挿入中...", "Auto-cite: inserting citations..."]];
        iDocCiteCellChain[nb, enrichedDB, cellsWithRefs, 1,
          Function[],  fb];
        iDocOneShotAfter[
          Module[{uncited},
            NBAccess`NBInvalidateCellsCache[nb];
            uncited = iDocFindUncitedKeys[nb, enrichedDB];
            If[Length[uncited] > 0,
              Quiet[CurrentValue[nb, WindowStatusArea] =
                iL["自動引用: 未引用文献を配置中...",
                   "Auto-cite: placing uncited refs..."]];
              iDocPlaceUncitedChain[nb, enrichedDB, uncited, 1,
                Function[finalDB,
                  iDocGenerateBibCell[nb, finalDB];
                  Quiet[CurrentValue[nb, WindowStatusArea] =
                    iL["自動引用完了", "Auto-cite done"]];
                  iDocOneShotAfter[With[{pNb = nb},
                    Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {5}]],
                fb, paragraphs, paraIdxs],
              iDocGenerateBibCell[nb, enrichedDB];
              Quiet[CurrentValue[nb, WindowStatusArea] =
                iL["自動引用完了", "Auto-cite done"]];
              iDocOneShotAfter[With[{pNb = nb},
                Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {5}]]],
          {3}]],
      fb]
  ];

iDocAutoInsertCitationsAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocAutoInsertCitations[nb]
  ];

DocExportLaTeX[nb_NotebookObject, opts:OptionsPattern[]] :=
  Module[{outDir, nCells, lines = {}, imgCounter = 1,
          result, line, outFile, baseName, header, footer,
          figTable, bibTable, bibLines, styleRemap, mathFmt, mathCount = 0,
          exportLang},
    $iDocLLMFailCount = 0; $iDocLastLLMError = "";
    mathFmt = TrueQ[OptionValue["MathFormat"]];
    outDir = iDocEnsureExportDir[nb, "LaTeX"];
    If[outDir === $Failed,
      MessageDialog[iL[
        "ノートブックのディレクトリを取得できません。\n先にノートブックを保存してください。",
        "Cannot get notebook directory.\nPlease save the notebook first."]];
      Return[$Failed]];
    baseName = iDocNotebookBaseName[nb];
    NBAccess`NBInvalidateCellsCache[nb];
    nCells = NBAccess`NBCellCount[nb];

    (* エクスポート言語を検出 *)
    exportLang = iDocDetectExportLanguage[nb];

    (* 図テーブル・参考文献・スタイル読み替えを構築 *)
    figTable = iDocBuildFigureTable[nb];
    bibTable = iDocCollectBibliography[nb];
    styleRemap = iDocParseStyleRemap[nb];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["LaTeX エクスポート中...", "Exporting LaTeX..."]];

    Do[
      Quiet[CurrentValue[nb, WindowStatusArea] =
        If[mathFmt,
          iL["エクスポート中 (数式最適化): ", "Exporting (math): "] <>
            ToString[i] <> "/" <> ToString[nCells],
          iL["エクスポート中: ", "Exporting: "] <>
            ToString[i] <> "/" <> ToString[nCells]]];
      {line, imgCounter} = iDocCellToExport[nb, i, outDir, imgCounter, "latex",
        figTable, bibTable, styleRemap, exportLang];
      If[line =!= Null && StringQ[line] && StringTrim[line] =!= "",
        (* 数式最適化: テキスト行のみ対象（コードブロック・figure環境は除外） *)
        If[mathFmt &&
           !StringStartsQ[line, "\\begin{lstlisting}"] &&
           !StringStartsQ[line, "\\begin{verbatim}"] &&
           !StringStartsQ[line, "\\begin{figure}"] &&
           !StringStartsQ[line, "\\["] &&
           StringLength[line] > 20,
          line = iDocLaTeXifyMath[line,
            iDocExtractCellPDFContext[nb, i], nb,
            NBAccess`NBCellPrivacyLevel[nb, i]];
          mathCount++];
        (* 決定的サニタイズ: Unicode 数式記号の変換・特殊文字のエスケープ・
           キーの正規化 (LLM 変換の有無によらず常に適用) *)
        line = iDocLaTeXSanitizeChunk[line];
        AppendTo[lines, line]],
    {i, nCells}];

    If[mathFmt && mathCount > 0,
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL[ToString[mathCount] <> " セルの数式を最適化しました。",
           ToString[mathCount] <> " cells math-formatted."]]];

    (* 参考文献セクションの出力: Bibliography セル + refSources を統合 *)
    Module[{bibFromRefs, mergedBib = bibTable},
      bibFromRefs = iDocBuildBibFromRefSources[nb];
      Do[If[!KeyExistsQ[mergedBib, key], mergedBib[key] = bibFromRefs[key]],
        {key, Keys[bibFromRefs]}];
      (* 翻訳モードなら日本語タイトルを翻訳 *)
      If[exportLang =!= "source",
        With[{bibPL = iDocBibPrivacyLevel[nb]},
          Do[mergedBib[key] = iDocTranslateBibTitle[mergedBib[key], exportLang, nb, bibPL],
            {key, Keys[mergedBib]}]]];
      If[Length[mergedBib] > 0,
        bibLines = {"\\begin{thebibliography}{99}"};
        Do[
          (* 文献欄は著者の頭文字 (Imai, K.) 等を変数にしないよう保守モードで変換 *)
          AppendTo[bibLines, Block[{$iDocTeXConservative = True},
            "\\bibitem{" <> iDocLaTeXSafeKey[key] <> "} " <>
            iDocLaTeXSanitizeText[mergedBib[key]["Author"]] <> " (" <>
            iDocLaTeXSanitizeText[mergedBib[key]["Year"]] <> "). " <>
            iDocLaTeXSanitizeText[mergedBib[key]["Title"]] <> "."]],
        {key, Keys[mergedBib]}];
        AppendTo[bibLines, "\\end{thebibliography}"];
        AppendTo[lines, StringRiffle[bibLines, "\n"]]]];

    (* LaTeX ヘッダー・フッター
       エンジン自動判別: pLaTeX/upLaTeX (Overleaf の和文設定, platex+dvipdfmx) なら
       jsarticle、それ以外 (pdfLaTeX) なら article + CJKutf8。
       図は [!htbp] + 高さ制限で参照位置付近に置き、float パラメータも緩める。 *)
    header = "\\RequirePackage{iftex}\n" <>
      "\\ifptex\n" <>
      "  \\documentclass[a4paper,11pt,dvipdfmx,autodetect-engine]{jsarticle}\n" <>
      "  \\usepackage{graphicx}\n" <>
      "  \\usepackage{hyperref}\n" <>
      "  \\usepackage{pxjahyper}\n" <>
      "\\else\n" <>
      "  \\documentclass[a4paper,11pt]{article}\n" <>
      "  \\usepackage[utf8]{inputenc}\n" <>
      "  \\usepackage[T1]{fontenc}\n" <>
      "  \\usepackage{CJKutf8}\n" <>
      "  \\usepackage{graphicx}\n" <>
      "  \\usepackage{hyperref}\n" <>
      "  \\usepackage[margin=2.5cm]{geometry}\n" <>
      "\\fi\n" <>
      "\\usepackage{amsmath,amssymb,amsfonts}\n" <>
      "\\usepackage{listings}\n" <>
      "\\usepackage[section]{placeins}\n" <>
      "\\lstset{basicstyle=\\ttfamily\\small,breaklines=true,frame=single,\n" <>
      "  columns=fullflexible,keepspaces=true}\n" <>
      "\\renewcommand{\\topfraction}{0.9}\n" <>
      "\\renewcommand{\\bottomfraction}{0.8}\n" <>
      "\\renewcommand{\\textfraction}{0.05}\n" <>
      "\\renewcommand{\\floatpagefraction}{0.75}\n" <>
      "\\setcounter{topnumber}{3}\n" <>
      "\\setcounter{bottomnumber}{2}\n" <>
      "\\setcounter{totalnumber}{5}\n" <>
      "\n\\begin{document}\n" <>
      "\\ifptex\\else\\begin{CJK}{UTF8}{min}\\fi\n";
    footer = "\n\\ifptex\\else\\end{CJK}\\fi\n\\end{document}\n";

    (* ファイル出力 *)
    outFile = FileNameJoin[{outDir, baseName <> ".tex"}];
    Module[{body = StringRiffle[lines, "\n\n"]},
      body = iDocPostProcessLaTeXLists[body];
      Export[outFile, header <> body <> footer,
        "Text", CharacterEncoding -> "UTF-8"]];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["LaTeX エクスポート完了: " <> outFile,
         "LaTeX export complete: " <> outFile] <> iDocLLMFailNote[]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {If[$iDocLLMFailCount > 0, 15, 5]}];

    outFile
  ];

(* Word (.docx) エクスポート: Markdown → Pandoc → .docx *)

DocExportWord[nb_NotebookObject, opts:OptionsPattern[]] :=
  Module[{mdFile, outDir, baseName, docxFile, refDoc, pandocArgs, result,
          mathFmt},
    mathFmt = TrueQ[OptionValue["MathFormat"]];
    (* まず Markdown エクスポートを実行（数式オプションを伝搬） *)
    mdFile = DocExportMarkdown[nb, "MathFormat" -> mathFmt];
    If[!StringQ[mdFile] || !FileExistsQ[mdFile],
      MessageDialog[iL[
        "Markdown エクスポートに失敗しました。",
        "Markdown export failed."]];
      Return[$Failed]];

    outDir = DirectoryName[mdFile];
    baseName = FileBaseName[mdFile];
    docxFile = FileNameJoin[{outDir, baseName <> ".docx"}];
    refDoc = OptionValue["ReferenceDoc"];

    (* Pandoc の存在確認 *)
    result = Quiet[RunProcess[{"pandoc", "--version"}, "ExitCode"]];
    If[result =!= 0,
      MessageDialog[iL[
        "Pandoc が見つかりません。\n" <>
        "インストール: https://pandoc.org/installing.html\n" <>
        "macOS: brew install pandoc\n" <>
        "Windows: choco install pandoc",
        "Pandoc not found.\n" <>
        "Install: https://pandoc.org/installing.html\n" <>
        "macOS: brew install pandoc\n" <>
        "Windows: choco install pandoc"]];
      Return[$Failed]];

    (* Pandoc コマンド構築: 作業ディレクトリを画像フォルダに設定 *)
    pandocArgs = {
      "pandoc",
      FileNameTake[mdFile],  (* 相対パスで指定 *)
      "-o", FileNameTake[docxFile],
      "--from=markdown+implicit_figures"
    };
    If[StringQ[refDoc] && FileExistsQ[refDoc],
      AppendTo[pandocArgs, "--reference-doc=" <> refDoc]];

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["Word 変換中...", "Converting to Word..."]];

    result = RunProcess[pandocArgs, ProcessDirectory -> outDir];
    If[result["ExitCode"] === 0 && FileExistsQ[docxFile],
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["Word エクスポート完了: " <> docxFile,
           "Word export complete: " <> docxFile] <> iDocLLMFailNote[]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {If[$iDocLLMFailCount > 0, 15, 5]}];
      docxFile,
      (* エラー *)
      MessageDialog[iL[
        "Pandoc 変換エラー:\n" <> result["StandardError"],
        "Pandoc conversion error:\n" <> result["StandardError"]]];
      Quiet[CurrentValue[nb, WindowStatusArea] = ""];
      $Failed]
  ];

(* パレットからのエクスポートアクション *)
iDocExportMarkdownAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocExportMarkdown[nb]
  ];

iDocExportLaTeXAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocExportLaTeX[nb]
  ];

iDocExportLaTeXMathAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocExportLaTeX[nb, "MathFormat" -> True]
  ];

iDocExportWordAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocExportWord[nb]
  ];

iDocExportWordMathAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocExportWord[nb, "MathFormat" -> True]
  ];

iDocInsertNoteAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocInsertNote[nb]
  ];

iDocInsertDictionaryAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocInsertDictionary[nb]
  ];

iDocInsertDirectiveAction[] :=
  Module[{nb = iDocUserNotebook[]},
    If[Head[nb] =!= NotebookObject,
      MessageDialog[iL["ノートブックが見つかりません。", "No notebook found."]];
      Return[$Failed]];
    DocInsertDirective[nb]
  ];

(* ============================================================
   パレット設定
   ============================================================ *)

(* ============================================================
   メインパレット
   ============================================================ *)

(* 設定ラベル (P/M/エフォート/課金API) は自前変数に保持し、各設定ボタンの
   クリック時に iDocRefreshSettingsLabels[] で更新する。
   旧実装はパレット本体を UpdateInterval -> 8 の常駐 Dynamic で包み、毎描画で
   ClaudeCode 関数を preemptive 評価していたが、これは別ノートブックの長時間
   ClaudeEval 等でカーネルが占有されている間に FE をデッドロックさせた
   (このファイル 6454-6456 のコメント参照 / claudecode.wl と同一病理)。
   SlideWorkflow.wl と同じく常駐タイマを廃止し、各ラベルはローカル変数を追う
   軽い Dynamic (SynchronousUpdating -> False) にする。 *)
$iDocProviderLabel = "P: -";
$iDocModelLabel = "M: -";
$iDocEffortLabel = "Effort: -";
$iDocFallbackLabel = "Paid API: -";

iDocRefreshSettingsLabels[] := If[Length[DownValues[ClaudeCode`GetPaletteProvider]] > 0,
  $iDocProviderLabel = iL["P: ", "P: "] <> ToString[Quiet[Check[
    ClaudeCode`PaletteProviderLabel[ClaudeCode`GetPaletteProvider[]], "?"]]];
  $iDocModelLabel = iL["M: ", "M: "] <> ToString[Quiet[Check[
    ClaudeCode`PaletteShortenModelName[ClaudeCode`GetPaletteModelName[]], "?"]]];
  $iDocEffortLabel = iL["エフォート: ", "Effort: "] <> Switch[Quiet[ClaudeCode`GetPaletteEffort[]],
    "low", "Low", "medium", "Medium", "high", "High", "max", "Max", _, "Medium"];
  $iDocFallbackLabel = iL["課金API: ", "Paid API: "] <> If[TrueQ[Quiet[ClaudeCode`GetPaletteFallback[]]],
    iL["許可", "On"], iL["禁止", "Off"]]];

ShowDocPalette[] := (
  If[$docPalette =!= None, Quiet@NotebookClose[$docPalette]];
  Module[{initNb = Quiet[InputNotebook[]]},
    If[Head[initNb] === NotebookObject,
      ClaudeCode`LoadPaletteSettings[initNb]]];
  $iDocLastPaletteNb = None;
  iDocRefreshSettingsLabels[];
  $docPalette = Quiet[CreatePalette[
    Dynamic[
      Module[{curNb = Quiet[InputNotebook[]]},
        If[Head[curNb] === NotebookObject &&
           Quiet[CurrentValue[curNb, WindowClickSelect]] =!= False &&
           curNb =!= $iDocLastPaletteNb,
          $iDocLastPaletteNb = curNb;
          ClaudeCode`LoadPaletteSettings[curNb]]];
    Column[{
      Style["Documentation", Bold, 11, RGBColor[0.2, 0.5, 0.3]],

      (* -- 執筆ツール -- *)
      Style[iL[" 執筆ツール", " Writing Tools"], Bold, 8, GrayLevel[0.3]],
      iDocButtonRow[
        iDocButton2[iL["展開", "Expand"],
          RGBColor[0.2, 0.55, 0.35], iDocExpandSelected[]],
        iDocButton2[iL["\[Times]展開", "\[Times]Exp"],
          RGBColor[0.6, 0.35, 0.35], iDocDeleteExpandSelected[]]],
      iDocButtonRow[
        iDocButton2[iL["翻訳", "Translate"],
          RGBColor[0.3, 0.4, 0.65], iDocTranslateSelected[]],
        iDocButton2[iL["\[Times]翻訳", "\[Times]Tr"],
          RGBColor[0.6, 0.35, 0.35], iDocDeleteTranslateSelected[]]],
      iDocButtonRow[
        iDocButton2[iL["計算", "Compute"],
          RGBColor[0.7, 0.4, 0.2], iDocComputeSelected[]],
        iDocButton2[iL["\[Times]計算", "\[Times]Cmp"],
          RGBColor[0.6, 0.35, 0.35], iDocDeleteComputeSelected[]]],
      iDocButtonRow[
        iDocButton2[iL["清書(図)", "Clean(F)"],
          RGBColor[0.45, 0.55, 0.4], iDocCleanFigureSelected[]],
        iDocButton2[iL["\[Times]清書", "\[Times]Cln"],
          RGBColor[0.6, 0.35, 0.35], iDocDeleteCleanFigureSelected[]]],
      iDocButtonRow[
        iDocButton2[iL["修正", "Refine"],
          RGBColor[0.4, 0.55, 0.55], iDocRefineSelected[]],
        iDocButton2[iL["更新", "Polish"],
          RGBColor[0.5, 0.4, 0.6], iDocPolishSelected[]]],
      iDocButtonRow[
        iDocButton2[iL["分割", "Split"],
          RGBColor[0.5, 0.45, 0.35], iDocSplitCell[]],
        iDocButton2[iL["合併", "Merge"],
          RGBColor[0.4, 0.5, 0.35], iDocMergeCells[]]],
      Spacer[3],
      iDocButton[iL["\[LeftRightArrow] 切替", "\[LeftRightArrow] Toggle"],
        RGBColor[0.35, 0.45, 0.65],
        iDocToggleSelected[]],
      Spacer[3],
      iDocButtonRow[
        iDocButton2[iL["メモ", "Note"],
          RGBColor[0.7, 0.63, 0.35], iDocInsertNoteAction[]],
        iDocButton2[iL["指示", "Directive"],
          RGBColor[0.65, 0.35, 0.5], iDocInsertDirectiveAction[]]],
      iDocButtonRow[
        iDocButton2[iL["辞書", "Dict"],
          RGBColor[0.35, 0.65, 0.65], iDocInsertDictionaryAction[]],
        iDocButton2[iL["文献", "Bib"],
          RGBColor[0.4, 0.45, 0.6], iDocInsertBibliographyAction[]]],
      (* 図メタ〜自動引用は2列化して縦の余白を作る (清書ボタン追加分の確保) *)
      iDocButtonRow[
        iDocButton2[iL["図メタ", "Fig Meta"],
          RGBColor[0.5, 0.5, 0.4], iDocEditFigureMetaAction[]],
        iDocButton2[iL["参照挿入", "Ref Ins"],
          RGBColor[0.45, 0.45, 0.55], iDocInsertReferenceAction[]]],
      iDocButtonRow[
        iDocButton2[iL["依存資料", "Ref Src"],
          RGBColor[0.45, 0.4, 0.5], iDocEditRefSourcesAction[]],
        iDocButton2[iL["自動引用", "Auto Cite"],
          RGBColor[0.4, 0.4, 0.6], iDocAutoInsertCitationsAction[]]],
      Spacer[1],

      (* -- 一括表示切替 -- *)
      Style[iL[" 一括表示", " View All"], Bold, 8, GrayLevel[0.3]],
      iDocButton[iL["\[Ellipsis] 全プロンプト", "\[Ellipsis] All Prompts"],
        RGBColor[0.65, 0.5, 0.2],
        iDocShowAllAs["idea"]],
      iDocButton[iL["\[Paragraph] 全パラグラフ", "\[Paragraph] All Paragraphs"],
        RGBColor[0.25, 0.5, 0.4],
        iDocShowAllAs["paragraph"]],
      iDocButton[iL["\[CapitalAHat] 全翻訳", "\[CapitalAHat] All Translations"],
        RGBColor[0.3, 0.4, 0.65],
        iDocTranslateAllAndShow[]],
      Spacer[3],

      (* -- 一括同期（指示/辞書の変更を全セルに反映） --
         セル内容を上書きする重要操作のため、切替ボタン同様に
         前後に余白を設けて視覚的に分離する。 *)
      iDocButton[iL["\[Equilibrium] 一括同期", "\[Equilibrium] Sync All"],
        RGBColor[0.65, 0.45, 0.2],
        iDocSyncAllAction[]],
      Spacer[3],

      (* -- エクスポート -- *)
      Style[iL[" エクスポート", " Export"], Bold, 8, GrayLevel[0.3]],
      iDocButton[iL["\[RightArrowBar] Markdown", "\[RightArrowBar] Markdown"],
        RGBColor[0.3, 0.5, 0.55],
        iDocExportMarkdownAction[]],
      iDocButtonRow[
        iDocButton2[iL["LaTeX", "LaTeX"],
          RGBColor[0.4, 0.4, 0.55], iDocExportLaTeXAction[]],
        iDocButton2[iL["+Math", "+Math"],
          RGBColor[0.45, 0.35, 0.55], iDocExportLaTeXMathAction[]]],
      iDocButtonRow[
        iDocButton2[iL["Word", "Word"],
          RGBColor[0.3, 0.45, 0.6], iDocExportWordAction[]],
        iDocButton2[iL["+Math", "+Math"],
          RGBColor[0.35, 0.35, 0.6], iDocExportWordMathAction[]]],
      (* 逆変換: 論文 PDF → ノートブック (documentation_paper2nb.wl)。
         ファイル選択ダイアログ → DocImportPaper。数分かかりカーネルを占有する。 *)
      iDocButton[iL["\[LeftArrowBar] 論文PDF", "\[LeftArrowBar] Paper PDF"],
        RGBColor[0.35, 0.5, 0.45],
        iDocImportPaperAction[]],
      iDocButton[iL["\[Times] 除外切替", "\[Times] Excl Toggle"],
        RGBColor[0.6, 0.35, 0.35],
        iDocToggleExportExclude[]],
      Spacer[1],

      (* -- 設定 -- *)
      Style[iL[" 設定", " Settings"], Bold, 8, GrayLevel[0.3]],
      (* Phase 28 (2026-05-12): Provider + Model の 2 ボタン化。
         P ボタン: claudecode -> anthropic -> openai -> lmstudio 循環。
         M ボタン: 現プロバイダの候補モデルを循環。
         claudecode.wl Public API (Get/Set/Cycle PaletteProvider/Model) を使用。 *)
      (* 常駐 Dynamic 廃止: 各ボタンはラベルだけを自前変数で Dynamic 表示し、
         クリック時に iDocRefreshSettingsLabels[] で更新する (SlideWorkflow.wl 同型)。 *)
      Button[
        Dynamic[Style[$iDocProviderLabel, 9, Bold, GrayLevel[0.2]],
          TrackedSymbols :> {$iDocProviderLabel}, SynchronousUpdating -> False],
        (ClaudeCode`CyclePaletteProvider[];
         ClaudeCode`SetPaletteEffort["medium"];
         ClaudeCode`SavePaletteSettings[InputNotebook[]];
         iDocRefreshSettingsLabels[]),
        Appearance -> "Frameless", Method -> "Queued"],
      Button[
        Dynamic[Style[$iDocModelLabel, 9, Bold, GrayLevel[0.2]],
          TrackedSymbols :> {$iDocModelLabel}, SynchronousUpdating -> False],
        (ClaudeCode`CyclePaletteModel[];
         ClaudeCode`SavePaletteSettings[InputNotebook[]];
         iDocRefreshSettingsLabels[]),
        Appearance -> "Frameless", Method -> "Queued"],
      Button[
        Dynamic[Style[$iDocEffortLabel, 9, Bold, GrayLevel[0.2]],
          TrackedSymbols :> {$iDocEffortLabel}, SynchronousUpdating -> False],
        (If[ClaudeCode`GetPaletteModel[] =!= "sonnet",
           Module[{newEffort},
             newEffort = Switch[ClaudeCode`GetPaletteEffort[],
               "low", "medium", "medium", "high", "high", "max", "max", "low", _, "medium"];
             ClaudeCode`SetPaletteEffort[newEffort];
             ClaudeCode`SavePaletteSettings[InputNotebook[]]]];
         iDocRefreshSettingsLabels[]),
        Appearance -> "Frameless", Method -> "Queued"],
      Button[
        Dynamic[Style[$iDocFallbackLabel, 9, Bold, GrayLevel[0.2]],
          TrackedSymbols :> {$iDocFallbackLabel}, SynchronousUpdating -> False],
        (ClaudeCode`SetPaletteFallback[!ClaudeCode`GetPaletteFallback[]];
         ClaudeCode`SavePaletteSettings[InputNotebook[]];
         iDocRefreshSettingsLabels[]),
        Appearance -> "Frameless", Method -> "Queued"],
      Spacer[1]
      (* セル数カウント等のステータス表示は削除 (2026-06-18)。
         全セルを走査する O(N) の FE 問い合わせがフロントエンドの整形と衝突して
         フリーズの原因になっていたため。設定表示 (P/M/エフォート/課金API) は
         各自の Dynamic が担う。 *)

    }, Alignment -> Center, Spacings -> 0],
    TrackedSymbols :> {},
    (* 2026-07-21 フリーズ修正: 旧実装は UpdateInterval -> 8 の常駐ポーリングで
       本体全体を再描画し、別ノートブックの長時間 ClaudeEval や SourceVault の
       メールシャード読込等でカーネルが占有されている間に FE をデッドロックさせた
       (このファイル 6454-6456 のコメントで既知の症状。claudecode.wl と同一病理)。
       常駐タイマを廃止。設定ラベル (P/M/エフォート/課金API) は各自のローカル変数を
       追う Dynamic が担い、iDocRefreshSettingsLabels[] (各設定ボタンのクリック時) で
       更新する。外側 Dynamic は TrackedSymbols :> {} で初回のみ描画 (常駐背景評価ゼロ)。 *)
    SynchronousUpdating -> False
    ],
    WindowTitle -> "Documentation",
    WindowSize -> {105, All},
    WindowFloating -> True,
    WindowClickSelect -> False,
    WindowMargins -> {{Automatic, 113}, {Automatic, 4}},
    Saveable -> False
  ], General::newsym]
);

(* Job システムのアンカーを対象セル直後に配置する。
   ClaudeQueryAsync → iBeginJobAtCapturedCell → NBBeginJob が
   $iCurrentEvalCell を参照してアンカー位置を決定する。
   未設定だと SelectionMove[nb, After, Notebook] でノートブック末尾にジャンプし
   ちらつきが発生するため、LLM 呼び出し前に必ずこれを呼ぶ。 *)
iDocSetJobAnchorCell[nb_NotebookObject, cellIdx_Integer] :=
  Module[{cell},
    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell =!= $Failed,
      ClaudeCode`Private`$iCurrentEvalCell = cell]];

(* テキストを書き込み、クリーンコピーを保存し、セル選択位置を復元する。
   切替時に編集検出に使う。 *)
iDocComputePromptFn[promptText_String, context_String:""] :=
  context <>
  iL[
    "あなたは Wolfram Language / Mathematica の専門家です。以下のプロンプトに基づいて実行可能なコードを生成してください。\n" <>
    "ルール:\n" <>
    "- 有効な Mathematica / Wolfram Language コードのみを出力する\n" <>
    "- 必要な場合のみ (* ... *) コメントを含める\n" <>
    "- すべてを1つのコードブロックにまとめ、複数に分割しない\n" <>
    "- マークダウン記法、コードフェンス（```）、コード外の説明は一切含めない\n" <>
    "- 出力の最初の文字から最後の文字まで、すべてが直接実行可能なコードでなければならない\n" <>
    "- ファイルを参照する場合は FileNameJoin でパスを構築する\n" <>
    "- グラフや可視化には自己完結した式を生成する\n" <>
    "- ドキュメントコンテキストがある場合は、略語や固有名詞の意味を文脈から判断する\n" <>
    "- Directives（指示）が提供されている場合は、その内容を厳守する\n" <>
    "- リクエストを実行できない場合は、コードではなく (* ERROR: 理由 *) をコメントとして出力する\n\n" <>
    "プロンプト:\n" <> promptText,
    "You are an expert Wolfram Language / Mathematica programmer. " <>
    "Generate executable code based on the following prompt.\n" <>
    "Rules:\n" <>
    "- Output ONLY valid Mathematica / Wolfram Language code\n" <>
    "- Include (* ... *) comments only when necessary for clarity\n" <>
    "- Put everything in a single code block - do NOT split into multiple parts\n" <>
    "- Do NOT include markdown formatting, code fences (```), or explanations outside of code\n" <>
    "- The very first character to the very last must be directly executable code\n" <>
    "- For file references, use FileNameJoin for path construction\n" <>
    "- For plots and visualizations, produce self-contained expressions\n" <>
    "- If document context is provided, use it to disambiguate abbreviations and proper nouns\n" <>
    "- If Directives are provided, strictly follow their instructions\n" <>
    "- If you cannot fulfill the request, output ONLY: (* ERROR: reason *) as a comment\n\n" <>
    "Prompt:\n" <> promptText
  ];

(* LLM 応答からマークダウンコードフェンスを除去する *)
iDocCleanComputeResponse[response_String] :=
  Module[{code = StringTrim[response]},
    code = StringReplace[code,
      RegularExpression["^\\s*```(?:mathematica|wolfram|wl)?\\s*\\n?"] -> ""];
    code = StringReplace[code,
      RegularExpression["\\n?\\s*```\\s*$"] -> ""];
    StringTrim[code]
  ];

(* 計算タグで生成された Input セルを検索する *)
iDocFindComputeCell[nb_NotebookObject, tag_String] :=
  Module[{nCells, val},
    nCells = NBAccess`NBCellCount[nb];
    Do[
      val = NBAccess`NBCellGetTaggingRule[nb, i, $iDocTagComputeSourceTag];
      If[val === tag, Return[i, Module]],
    {i, nCells}];
    0
  ];

(* ============================================================
   コア関数: 計算
   プロンプトテキストから Mathematica コードを生成し、
   セル直後に実行可能な Input セルとして挿入する。
   ============================================================ *)

DocCompute[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  Module[{promptText, useFallback, context, directives, dictionary,
          prompt, privLevel, savedScroll, computeTag, syncTag, mode},
    useFallback = TrueQ[OptionValue[Fallback]];
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];

    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];

    NBAccess`NBInvalidateCellsCache[nb];
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];

    (* コード表示中のセルには計算を再適用できない（切替でプロンプトに戻してから） *)
    If[mode === "compute",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["切替でプロンプトに戻してから計算してください。",
           "Toggle to prompt view before re-computing."]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}];
      Return[$Failed]];

    (* プロンプトテキスト取得: computePrompt モード時はセルの現在テキスト（編集済み含む） *)
    promptText = NBAccess`NBCellGetText[nb, cellIdx];

    If[!StringQ[promptText] || StringTrim[promptText] === "",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Return[$Failed]];

    (* コンテキスト収集 *)
    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
    prompt = iDocComputePromptFn[promptText, context];

    (* 計算タグ: プロンプトセルと生成 Input セルを紐付ける *)
    computeTag = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagComputeTag];
    If[!StringQ[computeTag],
      computeTag = "doc-compute-" <> ToString[UnixTime[]] <> "-" <>
        ToString[RandomInteger[99999]];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagComputeTag, computeTag]];

    (* 同期タグ: Job セル挿入によるインデックスずれ対策 *)
    syncTag = "doc-csync-" <> ToString[UnixTime[]] <> "-" <>
      ToString[RandomInteger[99999]];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, {$iDocTagRoot, "syncTag"}, syncTag];

    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["コード生成中...", "Generating code..."]];
    iDocSetJobAnchorCell[nb, cellIdx];

    With[{nb2 = nb, ci = cellIdx, ss = savedScroll,
          stag = syncTag, origPrompt = promptText},
      NBAccess`$NBLLMQueryFunc[prompt,
        Function[response,
          Module[{idx, code},
            NBAccess`NBInvalidateCellsCache[nb2];
            idx = iDocFindSyncTag[nb2, stag];
            If[idx === 0, idx = ci];
            If[StringQ[response] && !StringStartsQ[response, "Error"] &&
               !StringStartsQ[response, "[ERROR]"],
              code = iDocCleanComputeResponse[response];

              (* プロンプトセルを計算モードに切り替え: コード表示、プロンプト保存 *)
              NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagAlternate, origPrompt];
              NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagComputeCode, code];
              NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagMode, "compute"];
              NBAccess`NBCellSetOptions[nb2, idx, Sequence @@ $iDocComputeCellOpts];
              (* NBCellWriteCode が Cell 式全体を Input スタイルで書き換える *)
              iDocWriteCodeAndTrack[nb2, idx, code];
              NBAccess`NBSelectCell[nb2, idx];
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["コード生成完了", "Code generation complete"]],
              (* エラー *)
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL["コード生成エラー", "Code generation error"]];
              NBAccess`NBSelectCell[nb2, idx]];
            NBAccess`NBCellSetTaggingRule[nb2, idx,
              {$iDocTagRoot, "syncTag"}, Inherited];
            Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
            iDocOneShotAfter[With[{pNb = nb2},
              Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]],
        nb, PrivacyLevel -> privLevel, Fallback -> useFallback]];
    NBAccess`NBSelectCell[nb, cellIdx];
  ];

iDocComputeSelected[] :=
  iDocEntryDeferred[iDocComputeSelectedImpl[]];

iDocComputeSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[Length[cellIdxs] === 1,
      DocCompute[nb, First[cellIdxs], Fallback -> ClaudeCode`GetPaletteFallback[]];
      NBAccess`NBSelectCell[nb, First[cellIdxs]],
      iDocComputeSelectedChain[nb, cellIdxs, 1, ClaudeCode`GetPaletteFallback[]]]
  ];

iDocComputeSelectedChain[nb_, idxs_, pos_, fb_] :=
  If[pos > Length[idxs],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[Length[idxs]] <> " セルのコードを生成しました。",
         ToString[Length[idxs]] <> " cells computed."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["コード生成中: ", "Computing: "] <>
        ToString[pos] <> "/" <> ToString[Length[idxs]]];
    Module[{cellIdx = idxs[[pos]]},
      If[iDocIsMetaCell[nb, cellIdx],
        iDocComputeSelectedChain[nb, idxs, pos + 1, fb],
        DocCompute[nb, cellIdx, Fallback -> fb];
        iDocOneShotAfter[
          With[{pNb = nb, is = idxs, p = pos, f = fb},
            iDocComputeSelectedChain[pNb, is, p + 1, f]], {2}]]]
  ];

(* 選択セルから計算結果を削除し、プロンプト状態に復元する *)
iDocDeleteComputeSelected[] :=
  iDocEntryDeferred[iDocDeleteComputeSelectedImpl[]];

iDocDeleteComputeSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[ChoiceDialog[
        iL["選択セルの計算結果を削除しますか？\nこの操作は元に戻せません。",
           "Delete compute results from selected cell(s)?\nThis cannot be undone."],
        {iL["削除", "Delete"] -> True, iL["キャンセル", "Cancel"] -> False},
        WindowTitle -> iL["確認", "Confirm"]],
      Do[
        Module[{currentMode, origPrompt},
          NBAccess`NBInvalidateCellsCache[nb];
          currentMode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
          If[currentMode === "compute" || currentMode === "computePrompt",
            origPrompt = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagAlternate];
            (* computePrompt の場合、セルの現在テキストがプロンプト *)
            If[!StringQ[origPrompt] || StringTrim[origPrompt] === "",
              origPrompt = NBAccess`NBCellGetText[nb, idx]];
            (* タグをクリア（Cell 式書き換え前に実施） *)
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagAlternate, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagComputeCode, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanText, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagCleanMode, Inherited];
            (* CellFrame/CellFrameColor をクリア *)
            NBAccess`NBCellSetOptions[nb, idx,
              CellFrame -> Inherited, CellFrameColor -> Inherited];
            (* テキストとスタイルを復元（Cell 式全体を書き換え） *)
            NBAccess`NBCellWriteText[nb, idx,
              If[StringQ[origPrompt], origPrompt, ""]];
            NBAccess`NBInvalidateCellsCache[nb];
            NBAccess`NBCellSetStyle[nb, idx, "Text"]];
          NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagComputeTag, None]],
      {idx, Reverse[cellIdxs]}]]
  ];
$iDocTagComputeTag = {$iDocTagRoot, "computeTag"};
$iDocTagComputeSourceTag = {$iDocTagRoot, "computeSourceTag"};
$iDocTagComputeCode = {$iDocTagRoot, "computeCode"};

(* 計算表示モード: 左側にオレンジの枠線 *)
$iDocComputeCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.7, 0.4, 0.2]
};

(* コードを Input スタイルで書き込み、編集追跡用クリーンコピーを保存する。 *)
iDocWriteCodeAndTrack[nb_NotebookObject, cellIdx_Integer, code_String] :=
  Module[{savedScroll},
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];
    NBAccess`NBInvalidateCellsCache[nb];
    NBAccess`NBCellWriteCode[nb, cellIdx, code];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagCleanText, code];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagCleanMode,
      ToString[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode]] <> ":" <>
      ToString[TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation]]]];
    NBAccess`NBSelectCell[nb, cellIdx];
    Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]]];

(* ============================================================
   コア関数: 図清書 (Figure clean-up / 清書)
   ------------------------------------------------------------
   手書きの図セルをラスタライズしてビジョン対応 LLM に渡し、
   清書済みのベクター図 (Wolfram Graphics) を再構成する。
   - 可能な限り Graphics プリミティブ (ベクター) で生成。
   - 生成コードが図にならなければビットマップ (Image) も許容。
   - 元の手書き図と清書図はセル切替 (DocToggleView) で往復できる。
   ★ マルチモーダル送信には課金 API (画像対応モデル) が必須。
     パレット設定の「課金API: 許可」が前提。
   ============================================================ *)

(* 清書表示中のセル: 左に緑のフレーム *)
$iDocCleanFigCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.45, 0.55, 0.4]
};
(* 手書き表示中 (清書済みセル) のセル: 左に黄土色のフレーム *)
$iDocOutlineFigCellOpts = {
  CellFrame      -> {{3, 0}, {0, 0}},
  CellFrameColor -> RGBColor[0.65, 0.55, 0.3]
};

(* セルの内容部 (Cell の第1引数) を取得する。失敗時は $Failed。 *)
iDocReadCellContent[nb_NotebookObject, cellIdx_Integer] :=
  Module[{expr},
    expr = NBAccess`NBCellRead[nb, cellIdx];
    If[MatchQ[expr, _Cell] && Length[expr] >= 1, First[expr], $Failed]];

(* TaggingRules に Compress 文字列で保存された内容を復元する。失敗時は $Failed。 *)
iDocGetCompressedTag[nb_NotebookObject, cellIdx_Integer, tag_] :=
  Module[{v},
    v = NBAccess`NBCellGetTaggingRule[nb, cellIdx, tag];
    If[StringQ[v], Quiet @ Check[Uncompress[v], $Failed], $Failed]];

(* セルの内容部のみを置換する。スタイル・オプション・TaggingRules は保持。 *)
iDocWriteCellContent[nb_NotebookObject, cellIdx_Integer, content_] :=
  Module[{cell, expr, newExpr, savedScroll},
    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell === $Failed, Return[$Failed]];
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];
    expr = Quiet @ NotebookRead[cell];
    newExpr = Replace[expr,
      {Cell[_, rest___] :> Cell[content, rest],
       _                :> Cell[content]}];
    NotebookWrite[cell, newExpr, All, AutoScroll -> False];
    NBAccess`NBInvalidateCellsCache[nb];
    Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
    cellIdx];

(* 図セルへの確定書き込み (タグ保存 + 内容差し替え + 枠 + ステータス) を
   「新しい短い tick」に切り離して実行する。長い API 呼び出しを行った tick の中で
   重いセル書き込みを同時に行うとフロントエンドの整形がデッドロックしやすいため、
   書き込みだけを別 tick に逃がす。code が文字列なら figCleanCode も保存する。 *)
iDocCommitFigure[nb_, cellIdx_, origContent_, cleanContent_, code_, doneMsg_String] :=
  iDocOneShotAfter[
    With[{nb2 = nb, ci = cellIdx, oc = origContent, cc = cleanContent,
          cd = code, dm = doneMsg},
      Quiet[
        NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagFigOutline, Compress[oc]];
        NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagFigCleanBoxes, Compress[cc]];
        If[StringQ[cd],
          NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagFigCleanCode, cd]];
        NBAccess`NBCellSetTaggingRule[nb2, ci, $iDocTagMode, "figClean"];
        iDocWriteCellContent[nb2, ci, cc];
        NBAccess`NBCellSetOptions[nb2, ci, Sequence @@ $iDocCleanFigCellOpts];
        NBAccess`NBSelectCell[nb2, ci];
        CurrentValue[nb2, WindowStatusArea] = dm];
      iDocOneShotAfter[With[{pNb = nb2},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]],
    {0.15}];

(* 生成式が図 (ベクター or ビットマップ) として表示可能か判定する。 *)
iDocFigureBoxesQ[boxes_] :=
  boxes =!= $Failed &&
  ! FreeQ[boxes, _GraphicsBox | _Graphics3DBox | _RasterBox];

(* LLM が Graphics コードでよく間違える関数名を決定的に補正する。
   例: DropShadow → DropShadowing (末尾 ing が正)。これで描画時のメッセージを防ぐ。 *)
iDocFixGraphicsCode[code_String] :=
  StringReplace[code, RegularExpression["\\bDropShadow\\b"] -> "DropShadowing"];
iDocFixGraphicsCode[x_] := x;

(* 図セルの表示形式。True(既定)=ベクター(Graphics)でそのまま表示。
   以前フリーズの原因はベクターの整形ではなく、図経路だけが同期呼び出しでカーネルを
   占有しパレットの Dynamic と衝突したことだった(text→diagram は非同期化で解消)。
   そのため既定はベクター表示に戻している。
   False にするとラスター画像で表示する(同期のままの画像経路でフリーズが出る場合の保険)。
   いずれの場合も生成コードは figCleanCode タグに保存される。 *)
$iDocFigureVectorDisplay = True;

(* gfx (Graphics) をセル表示用の BoxData に変換する。
   既定はラスター化(フリーズ回避)、$iDocFigureVectorDisplay=True ならベクター。 *)
iDocFigureContent[gfx_] :=
  If[TrueQ[$iDocFigureVectorDisplay],
    BoxData[ToBoxes[gfx]],
    Module[{img},
      img = Quiet @ Check[
        TimeConstrained[
          Rasterize[gfx, ImageResolution -> 120, Background -> White], 60, $Failed],
        $Failed];
      If[ImageQ[img], BoxData[ToBoxes[img]], BoxData[ToBoxes[gfx]]]]];

(* 既定フォント: ClaudeCode`$ClaudeStandardFont (未定義なら Yu Gothic UI)。
   日本語を含む図でも文字化け/豆腐にならないようにこのフォントを既定とする。 *)
iDocStandardFont[] :=
  With[{f = Quiet @ Check[ClaudeCode`$ClaudeStandardFont, $Failed]},
    If[StringQ[f] && StringTrim[f] =!= "", f, "Yu Gothic UI"]];

(* 図の最大表示幅 (px)。これを超える巨大 Graphics はフロントエンドの
   整形が極端に重くなり、清書セル書き込み時にフリーズ/デッドロックの原因になる。
   ここで上限を掛けて整形コストを有界にする。 *)
$iDocFigureMaxWidth = 760;

(* 生成した図に既定フォントを適用し、表示サイズに上限を掛ける。
   Graphics/Graphics3D は BaseStyle の FontFamily を差し込み (既存 BaseStyle は保持、
   FontFamily のみ上書き)、ImageSize を UpTo[$iDocFigureMaxWidth] に制限 (既存は上書き)。
   それ以外 (Grid/Legended 等) は Style でフォントを与える。 *)
iDocApplyFont[g_, font_String] :=
  Module[{h = Head[g], prims, opts, bs},
    If[h === Graphics || h === Graphics3D,
      prims = First[g];
      opts = Rest[List @@ g];
      bs = Replace[
        FirstCase[opts, HoldPattern[BaseStyle -> v_] :> v, {}],
        {Automatic | None -> {}, r_Rule :> {r}, x_ /; ! ListQ[x] :> {x}}];
      bs = Prepend[DeleteCases[bs, HoldPattern[FontFamily -> _]], FontFamily -> font];
      h[prims, BaseStyle -> bs, ImageSize -> UpTo[$iDocFigureMaxWidth],
        Sequence @@ DeleteCases[opts,
          HoldPattern[BaseStyle -> _] | HoldPattern[ImageSize -> _]]],
      (* それ以外 *)
      Style[g, FontFamily -> font]]
  ];

(* 清書プロンプト: 手書き図をクリーンなベクター図に再構成させる *)
iDocCleanFigurePromptFn[] :=
  iL[
    "添付画像は手書きで描かれたダイアグラム（四角形・矢印・テキストラベルなど）です。\n" <>
    "これを清書し、きれいなダイアグラムを Wolfram Language の Graphics 式として再構成してください。\n" <>
    "ルール:\n" <>
    "- できる限りベクターのプリミティブ (Rectangle, Arrow, Line, Text, Disk, Circle, Polygon 等) を使う\n" <>
    "- テキストラベルは画像内の文字を正確に保持する (例: \"LM Studio\", \"SourceVault\")\n" <>
    "- 要素の配置・矢印の向き・接続関係を元の図に忠実に再現する\n" <>
    "- 直線・直角・等間隔を整え、太さや色を統一して見やすくする\n" <>
    "- EdgeForm/FaceForm/Style を使ってよいが、配色は控えめにする\n" <>
    "- テキストに FontFamily は指定しない (既定の日本語対応フォントが自動適用される)\n" <>
    "- 出力は単一の Graphics[...] 式のみ。そのまま評価可能であること\n" <>
    "- 外部ファイル・未定義シンボル・Import 等は使わない (自己完結)\n" <>
    "- 下に「EXTRACTED HINTS」がある場合、そのテキスト文字列・座標・配置を最優先(正)とする(画像より優先)\n" <>
    "- マークダウン記法、コードフェンス (```)、説明文は一切含めない\n" <>
    "- 最初の文字から最後の文字まで、すべてが Graphics 式でなければならない",
    "The attached image is a hand-drawn diagram (rectangles, arrows, text labels, etc.).\n" <>
    "Clean it up and reconstruct it as a tidy diagram expressed as a Wolfram Language Graphics expression.\n" <>
    "Rules:\n" <>
    "- Prefer vector primitives (Rectangle, Arrow, Line, Text, Disk, Circle, Polygon, etc.)\n" <>
    "- Preserve text labels exactly as written in the image (e.g., \"LM Studio\", \"SourceVault\")\n" <>
    "- Faithfully reproduce element placement, arrow directions, and connections\n" <>
    "- Straighten lines, square up corners, even out spacing, and unify stroke/colors for clarity\n" <>
    "- You may use EdgeForm/FaceForm/Style, but keep the palette subtle\n" <>
    "- Do NOT set FontFamily on any text (a default CJK-capable font is applied automatically)\n" <>
    "- Output a SINGLE Graphics[...] expression that is directly evaluable\n" <>
    "- Do NOT use external files, undefined symbols, or Import (self-contained)\n" <>
    "- If an 'EXTRACTED HINTS' section appears below, treat its text strings, coordinates, and layout as authoritative (over the image)\n" <>
    "- Do NOT include markdown, code fences (```), or any explanation\n" <>
    "- From the very first to the very last character, everything must be a Graphics expression"
  ];

(* 数値を座標表示用に短く整える *)
iDocNumStr[x_] := If[NumericQ[x], ToString[N[Round[x, 0.01]]], ToString[x]];

(* ストローク外接矩形を近接でクラスタリングし、各クラスタのインデックス群を返す。
   bboxes: {{{xmin,xmax},{ymin,ymax}}, ...}, gap: 近接とみなす許容ギャップ。 *)
iDocClusterBoxes[bboxes_List, gap_] :=
  Module[{n = Length[bboxes], near, edges},
    If[n === 0, Return[{}]];
    If[n === 1, Return[{{1}}]];
    near[i_, j_] := With[{bi = bboxes[[i]], bj = bboxes[[j]]},
      bi[[1, 1]] - gap <= bj[[1, 2]] && bj[[1, 1]] - gap <= bi[[1, 2]] &&
      bi[[2, 1]] - gap <= bj[[2, 2]] && bj[[2, 1]] - gap <= bi[[2, 2]]];
    edges = Select[Subsets[Range[n], {2}], near[#[[1]], #[[2]]] &];
    ConnectedComponents[Graph[Range[n], UndirectedEdge @@@ edges]]
  ];

(* GraphicsBox から清書の精度を上げる「抽出ヒント」テキストを作る。
   - テキスト挿入の正確な文字列と位置 (打ち込み文字は OCR より確実)
   - 全体の座標範囲
   - ストロークを近接クラスタにまとめた外接矩形 (手書きの箱/矢印/文字に対応)
   ラスタライズ画像と併用して LLM に渡す。図が無い/失敗時は "" を返す。 *)
iDocExtractFigureHints[content_] :=
  Quiet @ Check[
  Module[{lines, ptlists, allpts, xr, yr, texts, bboxes, groups, clusterLines, span},
    lines = Cases[content, LineBox[p_] :> p, Infinity];
    ptlists = Map[
      Function[p, Cases[
        Replace[p, CompressedData[s_String] :> Uncompress[s]],
        {a_?NumericQ, b_?NumericQ} :> {N[a], N[b]}, {0, Infinity}]],
      lines];
    ptlists = Select[ptlists, Length[#] > 0 &];
    texts = Cases[content,
      InsetBox[c_, pos : {_?NumericQ, _?NumericQ}, ___] :>
        {FirstCase[c, Cell[t_String, ___] :> t,
           FirstCase[c, t_String, "", Infinity], Infinity], N[pos]},
      Infinity];
    texts = Select[texts, StringQ[#[[1]]] && StringTrim[#[[1]]] =!= "" &];
    If[Length[ptlists] === 0 && Length[texts] === 0, Return["", Module]];
    allpts = Join @@ ptlists;
    {xr, yr} = If[Length[allpts] > 0,
      {MinMax[allpts[[All, 1]]], MinMax[allpts[[All, 2]]]}, {{0, 0}, {0, 0}}];
    bboxes = Map[{MinMax[#[[All, 1]]], MinMax[#[[All, 2]]]} &, ptlists];
    span = Max[xr[[2]] - xr[[1]], yr[[2]] - yr[[1]], 0.001];
    groups = iDocClusterBoxes[bboxes, 0.06 * span];
    clusterLines = MapIndexed[
      Function[{g, idx}, Module[{bs = bboxes[[g]], cx, cy},
        cx = MinMax[Flatten[bs[[All, 1]]]]; cy = MinMax[Flatten[bs[[All, 2]]]];
        "  cluster" <> ToString[First[idx]] <> ": x[" <> iDocNumStr[cx[[1]]] <>
          "," <> iDocNumStr[cx[[2]]] <> "] y[" <> iDocNumStr[cy[[1]]] <> "," <>
          iDocNumStr[cy[[2]]] <> "] (" <> ToString[Length[g]] <> " strokes)"]],
      groups];
    "\n\n=== EXTRACTED HINTS (from the original Mathematica vector data \[Dash] authoritative) ===\n" <>
    "Coordinate system: x in [" <> iDocNumStr[xr[[1]]] <> ", " <> iDocNumStr[xr[[2]]] <>
      "], y in [" <> iDocNumStr[yr[[1]]] <> ", " <> iDocNumStr[yr[[2]]] <> "]\n" <>
    If[Length[texts] > 0,
      "Typed text labels (use these EXACT strings at ~these positions):\n" <>
      StringRiffle[Map["  \"" <> #[[1]] <> "\" @ (" <> iDocNumStr[#[[2, 1]]] <>
        ", " <> iDocNumStr[#[[2, 2]]] <> ")" &, texts], "\n"] <> "\n", ""] <>
    If[Length[clusterLines] > 0,
      "Stroke-cluster bounding boxes (ROUGH spatial groupings; touching elements may be merged \[Dash] " <>
      "use only as region hints, and defer to the image for the exact shapes/count):\n" <>
      StringRiffle[clusterLines, "\n"] <> "\n", ""] <>
    "Keep the same overall layout, positions, and proportions as these coordinates. " <>
    "The typed text labels above are exact; handwritten labels are NOT listed \[Dash] read those from the image."
  ], ""];

(* 直近の清書エラー全文を保持する (MessageDialog を出さずに後から確認できる)。
   確認: Documentation`Private`$iDocLastFigError *)
$iDocLastFigError = "";

(* 清書で使う Anthropic モデル ID の手動上書き。"" なら自動判定。
   自動判定が外す場合に Documentation`Private`$iDocCleanFigureModel = "claude-..." で固定できる。 *)
$iDocCleanFigureModel = "";

(* 「更新」ボタンで図を高品質化する方法のスイッチ:
   "gptimage" : OpenAI gpt-image-1 の img2img。現在の図を画像として送り、影/装飾を加えて
                再生成する (ラスター画像)。要 SystemCredential["OPENAI_API_KEY"]。
   "vector"   : Anthropic で DropShadowing 等を加えた Graphics を再生成 (ベクター保持・新キー不要)。
   "dalle"    : OpenAI dall-e-3。図の説明文から新規生成 (ラスター・元図とは別物)。要 OPENAI_API_KEY。
   既定は "vector"。ダイアグラムでは最も綺麗(文字くっきり・影/角丸)で速く、カーネルも固まらない。
   gptimage/dalle は同期の長い画像生成呼び出しのため処理中カーネルがブロックする点に注意。
   変更例: Documentation`Private`$iDocFigurePolishMethod = "gptimage"; *)
$iDocFigurePolishMethod = "vector";

(* vector 更新のスタイル設定 (Documentation`Private` で変更可) *)
(* 配色テーマ: "auto"|"pastel"|"monotone"|"vivid"|"blueprint"|"warm"|"cool" *)
$iDocPolishColorTheme = "auto";
(* 影の強さ: "none"|"subtle"|"medium"|"strong" *)
$iDocPolishShadow = "subtle";
(* 角丸: "none"|"small"|"medium"|"large" *)
$iDocPolishRounding = "medium";
(* 生成する案の数 (1=単一, 2〜4=複数案を出してダイアログで選択)。複数案は案数ぶん時間がかかる。 *)
$iDocPolishVariants = 1;

(* ステータスバーにメッセージを表示し、secs 秒後に消す。MessageDialog と違い
   フォーカスを奪わない (= パレットが他ウィンドウから設定を再読込して
   「課金API」表示が一瞬「禁止」に化ける現象を避ける)。 *)
iDocFigStatus[nb_, msg_String, secs_:6] := (
  Quiet[CurrentValue[nb, WindowStatusArea] = msg];
  iDocOneShotAfter[With[{pNb = nb},
    Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {secs}];);

(* プロンプト(+任意の画像)を Anthropic Messages API に送信し、応答テキストを返す。
   LLMSynthesize は使わず、パッケージと同じ NBGetAPIKey["anthropic"] のキーで直接呼ぶ。
   img が Image なら画像ブロックを付けてマルチモーダル送信、None ならテキストのみ。
   送信するのは「この内容」だけ (セッション添付を巻き込まない)。失敗時は "Error: <理由>"。 *)
iDocAnthropicLLM[promptText_String, img_:None] :=
  Module[{key, model, allModels, b64, content, body, json, resp, status, bodyText, parsed, text},
    key = Quiet @ Check[
      NBAccess`NBGetAPIKey["anthropic", PrivacySpec -> <|"AccessLevel" -> 1.0|>], $Failed];
    If[! StringQ[key] || StringTrim[key] === "", Return["Error: NOKEY"]];
    (* モデル: 手動上書きがあれば優先。無ければフォールバックモデル登録から
       実モデル ID を構造に依らず1つ拾う。Anthropic のモデル ID は必ず "claude-..."
       (ハイフン付き)。"claudecode"/"claude" 等のプロバイダ名は除外する。既定 claude-opus-4-6。 *)
    If[StringQ[$iDocCleanFigureModel] && StringTrim[$iDocCleanFigureModel] =!= "",
      model = StringTrim[$iDocCleanFigureModel],
      allModels = Quiet @ Check[NBAccess`NBGetAvailableFallbackModels[0.0], {}];
      model = SelectFirst[
        Cases[allModels, _String, Infinity],
        StringStartsQ[ToLowerCase[#], "claude-"] &,
        "claude-opus-4-6"]];
    If[! StringQ[model] || StringTrim[model] === "", model = "claude-opus-4-6"];
    content = If[ImageQ[img],
      b64 = Quiet @ Check[BaseEncode[ExportByteArray[img, "PNG"]], $Failed];
      If[! StringQ[b64], Return["Error: ENCODE"]];
      {<|"type" -> "image",
         "source" -> <|"type" -> "base64",
           "media_type" -> "image/png", "data" -> b64|>|>,
       <|"type" -> "text", "text" -> promptText|>},
      {<|"type" -> "text", "text" -> promptText|>}];
    body = <|
      "model" -> model,
      "max_tokens" -> 8192,
      "messages" -> {<|"role" -> "user", "content" -> content|>}
    |>;
    (* ExportString[_,"RawJSON"] は非ASCIIをバイト列文字として吐き、後段の
       StringToByteArray["UTF8"] で二重エンコードされ日本語が壊れる。
       Developer`WriteRawJSONString は適正な Unicode 文字列を返す。 *)
    json = Quiet @ Check[Developer`WriteRawJSONString[body], $Failed];
    If[! StringQ[json], Return["Error: JSON"]];
    resp = Quiet @ Check[
      URLRead[HTTPRequest["https://api.anthropic.com/v1/messages",
        <|"Method" -> "POST",
          "Headers" -> {"x-api-key" -> key, "anthropic-version" -> "2023-06-01"},
          "ContentType" -> "application/json",
          "Body" -> StringToByteArray[json, "UTF8"]|>],
        {"StatusCode", "BodyByteArray"}, TimeConstraint -> 300], $Failed];
    If[resp === $Failed, Return["Error: HTTP request failed (timeout/network)"]];
    status = resp[[1]]; bodyText = resp[[2]];
    (* 応答は BodyByteArray で受け取り、必ず UTF-8 として復号する
       (URLRead の "Body" は応答の charset 推定を誤り日本語が文字化けするため) *)
    If[ByteArrayQ[bodyText],
      bodyText = Quiet @ Check[ByteArrayToString[bodyText, "UTF-8"], bodyText]];
    If[! StringQ[bodyText], bodyText = ToString[bodyText]];
    If[status =!= 200,
      Return["Error: HTTP " <> ToString[status] <> " " <> StringTake[bodyText, UpTo[500]]]];
    (* パッケージと同じ JSON パーサを使用。連想で無ければ規則リストを連想化。 *)
    parsed = Quiet @ Check[Developer`ReadRawJSONString[bodyText], $Failed];
    If[parsed === $Failed,
      parsed = Quiet @ Check[ImportString[bodyText, "RawJSON"], $Failed]];
    If[MatchQ[parsed, {___Rule}], parsed = Association[parsed]];
    If[! AssociationQ[parsed],
      Return["Error: response parse failed; body[1..600]: " <> StringTake[bodyText, UpTo[600]]]];
    text = Quiet @ Check[
      StringJoin[Cases[Lookup[parsed, "content", {}],
        a_Association /; Lookup[a, "type", ""] === "text" :> Lookup[a, "text", ""]]],
      $Failed];
    If[! StringQ[text] || StringTrim[text] === "",
      Return["Error: empty/parse mismatch; body[1..600]: " <> StringTake[bodyText, UpTo[600]]]];
    text
  ];

(* 機密セルの図は外部へ送らない。清書・修正・更新は、パレットのモデルに関係なく Anthropic / OpenAI へ
   画像を直接送るため、送信の前 (ラスタライズより前) にここで止める。True なら送ってはいけない。
   数値でない PrivacyLevel も止める側に倒す。2026-12-20 追加: 以前はセルの PL を見ていなかった。 *)
iDocFigConfidentialQ[nb_NotebookObject, cellIdx_Integer] :=
  Module[{pl = NBAccess`NBCellPrivacyLevel[nb, cellIdx]},
    If[TrueQ[pl <= 0.5], Return[False, Module]];
    iDocFigStatus[nb, iL[
      "機密セルの図なので、外部の AI (Anthropic / OpenAI) へは送信しません (PrivacyLevel " <> ToString[pl] <> ")。",
      "This figure is in a confidential cell, so it is not sent to Anthropic / OpenAI (PrivacyLevel " <> ToString[pl] <> ")."], 10];
    True];

(* 1セルを清書する (同期: マルチモーダルは Anthropic API 直接呼び出し = 課金 API)。
   refine=True (修正ボタン経由) のときは、既に清書済みのセルでも、現在の表示内容
   (清書図+手書きの追記) をそのまま入力として再清書する。追記分を取り込んで整える用途。 *)
iDocCleanFigure[nb_NotebookObject, cellIdx_Integer, refine_:False] :=
  Module[{cellExpr, cell, img, prompt, response, code, gfx, boxes,
          origContent, cleanContent, mode, busyMsg, doneMsg},
    NBAccess`NBInvalidateCellsCache[nb];
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    If[iDocFigConfidentialQ[nb, cellIdx], Return[$Failed]];
    busyMsg = If[TrueQ[refine],
      iL["修正(再清書)中... (課金API)", "Refining figure... (Paid API)"],
      iL["清書中... (課金API)", "Cleaning up... (Paid API)"]];
    doneMsg = If[TrueQ[refine],
      iL["修正完了", "Refine complete"], iL["清書完了", "Clean-up complete"]];

    (* 課金 API ゲート: 画像のマルチモーダル送信に必須 *)
    If[! TrueQ[ClaudeCode`GetPaletteFallback[]],
      iDocFigStatus[nb, iL[
        "清書には「課金API: 許可」が必要です (画像送信のため)。",
        "Clean-up needs 'Paid API: On' (to send the image)."]];
      Return[$Failed]];

    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[! MatchQ[cellExpr, _Cell], Return[$Failed]];

    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    (* 清書表示中の再清書は通常ブロック。ただし refine(修正) のときは現在内容で再清書する。 *)
    If[mode === "figClean" && ! TrueQ[refine],
      iDocFigStatus[nb, iL[
        "再清書は「修正」ボタンで。手書き図の清書は切替で手書きに戻してから。",
        "Use 'Refine' to re-clean; or toggle back to the sketch first."], 4];
      Return[$Failed]];

    If[! NBAccess`NBCellHasImage[cellExpr],
      iDocFigStatus[nb, iL["選択セルに手書きの図が見つかりません。",
        "No drawing/figure found in the selected cell."]];
      Return[$Failed]];

    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell === $Failed, Return[$Failed]];
    img = Quiet @ Check[Rasterize[cell, ImageResolution -> 144], $Failed];
    If[! ImageQ[img],
      iDocFigStatus[nb, iL["図のラスタライズに失敗しました。",
        "Failed to rasterize the figure."]];
      Return[$Failed]];

    Quiet[CurrentValue[nb, WindowStatusArea] = busyMsg];
    (* 画像に加えて、元のベクターデータから正確なテキスト/座標ヒントを抽出して併用する *)
    prompt = iDocCleanFigurePromptFn[] <> iDocExtractFigureHints[First[cellExpr]];
    response = iDocAnthropicLLM[prompt, img];

    If[! StringQ[response] || StringTrim[response] === "" ||
        StringStartsQ[response, "Error"] || StringStartsQ[response, "[ERROR]"],
      $iDocLastFigError = If[StringQ[response], response, "(no response)"];
      iDocFigStatus[nb,
        If[StringQ[response] && StringContainsQ[response, "NOKEY"],
          iL["清書失敗: Anthropic 課金APIキー未設定 (SystemCredential[\"ANTHROPIC_API_KEY\"])",
             "Clean-up failed: no Anthropic key (SystemCredential[\"ANTHROPIC_API_KEY\"])"],
          iL["清書失敗: " <> StringTake[$iDocLastFigError, UpTo[160]] <>
               " … (全文: $iDocLastFigError)",
             "Clean-up failed: " <> StringTake[$iDocLastFigError, UpTo[160]] <>
               " … (full text in $iDocLastFigError)"]], 12];
      Return[$Failed]];

    code = iDocFixGraphicsCode[iDocCleanComputeResponse[response]];
    gfx = Quiet @ TimeConstrained[Check[ToExpression[code], $Failed], 30, $Failed];
    (* 既定フォント ($ClaudeStandardFont) を適用: 日本語が豆腐/文字化けしないように *)
    If[gfx =!= $Failed,
      gfx = Quiet @ Check[iDocApplyFont[gfx, iDocStandardFont[]], gfx]];
    boxes = If[gfx === $Failed, $Failed, Quiet @ Check[ToBoxes[gfx], $Failed]];
    If[! iDocFigureBoxesQ[boxes],
      (* デバッグ用に生成コードをタグと大域変数へ残す *)
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagFigCleanCode, code];
      $iDocLastFigError = code;
      iDocFigStatus[nb, iL[
        "清書: 生成コードが図になりませんでした (コードは figCleanCode タグ/$iDocLastFigError)",
        "Clean-up: generated code is not a figure (see figCleanCode tag / $iDocLastFigError)"], 10];
      Return[$Failed]];

    (* 書き込みは別 tick へ逃がす (重い整形のデッドロック回避)。表示はラスター(既定) *)
    iDocCommitFigure[nb, cellIdx, First[cellExpr], iDocFigureContent[gfx], code, doneMsg];
    cellIdx
  ];

(* テキスト(アイデア/説明)から概念図を生成するプロンプト *)
iDocDiagramFromTextPromptFn[text_String] :=
  iL[
    "次の説明・アイデアを、分かりやすい概念図(ダイアグラム)として Wolfram Language の Graphics 式で描いてください。\n" <>
    "ルール:\n" <>
    "- 主要な要素を箱(Rectangle)やノード(Disk/Circle)で表し、関係を Arrow/Line でつなぐ\n" <>
    "- ラベルは Text[\"...\"] で配置 (日本語可)。要素名は説明文の語をそのまま使う\n" <>
    "- レイアウトは見やすく、重なりを避け、左→右 または 上→下 の自然な流れにする\n" <>
    "- ベクタープリミティブ (Rectangle, Arrow, Line, Text, Disk, Circle, Polygon 等) のみ使用\n" <>
    "- 配色は控えめ。EdgeForm/FaceForm/Style は可\n" <>
    "- テキストに FontFamily は指定しない (既定の日本語対応フォントが自動適用される)\n" <>
    "- 出力は単一の Graphics[...] 式のみ、そのまま評価可能であること\n" <>
    "- 外部ファイル・未定義シンボル・Import は使わない (自己完結)\n" <>
    "- マークダウン・コードフェンス(```)・説明文は一切含めない\n" <>
    "- 最初の文字から最後の文字まで、すべて Graphics 式でなければならない\n\n" <>
    "説明・アイデア:\n" <> text,
    "Draw a clear conceptual diagram for the following description/idea, as a Wolfram Language Graphics expression.\n" <>
    "Rules:\n" <>
    "- Represent key elements as boxes (Rectangle) or nodes (Disk/Circle); connect relations with Arrow/Line\n" <>
    "- Place labels with Text[\"...\"]; reuse the wording from the description\n" <>
    "- Keep the layout clear, avoid overlaps, use a natural left-to-right or top-to-bottom flow\n" <>
    "- Use only vector primitives (Rectangle, Arrow, Line, Text, Disk, Circle, Polygon, etc.)\n" <>
    "- Keep colors subtle; EdgeForm/FaceForm/Style allowed\n" <>
    "- Do NOT set FontFamily on any text (a default CJK-capable font is applied automatically)\n" <>
    "- Output a SINGLE Graphics[...] expression, directly evaluable\n" <>
    "- No external files, undefined symbols, or Import (self-contained)\n" <>
    "- No markdown, code fences (```), or explanation\n" <>
    "- From the first to the last character, everything must be a Graphics expression\n\n" <>
    "Description / idea:\n" <> text
  ];

(* テキストセル(アイデアプロンプト等)を、その内容を表す概念図に清書する。
   元テキストを figOutline、生成図を figCleanBoxes として figClean トグルに載せるので、
   切替でテキスト⇔図、×清書でテキストに復元できる。 *)
(* テキスト → 概念図。計算(DocCompute)と同じ **非同期** $NBLLMQueryFunc 経路を使う。
   同期 URLRead でカーネルを数十秒占有するとフローティングパレットの Dynamic
   (UpdateInterval) と干渉してフロントエンドがデッドロックするため、必ず非同期にする。 *)
iDocDiagramFromText[nb_NotebookObject, cellIdx_Integer] :=
  Module[{cellExpr, text, prompt, origContent, privLevel, syncTag},
    NBAccess`NBInvalidateCellsCache[nb];
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    If[! TrueQ[ClaudeCode`GetPaletteFallback[]],
      iDocFigStatus[nb, iL[
        "図生成には「課金API: 許可」が必要です。",
        "Diagram generation needs 'Paid API: On'."]];
      Return[$Failed]];
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[! MatchQ[cellExpr, _Cell], Return[$Failed]];
    text = NBAccess`NBCellGetText[nb, cellIdx];
    If[! StringQ[text] || StringTrim[text] === "",
      iDocFigStatus[nb, iL["セルにテキストがありません。", "The cell has no text."]];
      Return[$Failed]];

    origContent = First[cellExpr];
    (* 非同期で Job セルが挿入されインデックスがずれても再特定できるよう syncTag を付与 *)
    syncTag = "doc-figsync-" <> ToString[UnixTime[]] <> "-" <> ToString[RandomInteger[99999]];
    NBAccess`NBCellSetTaggingRule[nb, cellIdx, {$iDocTagRoot, "syncTag"}, syncTag];
    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["図を生成中... (課金API)", "Generating diagram... (Paid API)"]];
    iDocSetJobAnchorCell[nb, cellIdx];
    prompt = iDocDiagramFromTextPromptFn[text];

    With[{nb2 = nb, ci = cellIdx, oc = origContent, stag = syncTag},
      NBAccess`$NBLLMQueryFunc[prompt,
        Function[response,
          Module[{idx, code, gfx, boxes, content},
            NBAccess`NBInvalidateCellsCache[nb2];
            idx = iDocFindSyncTag[nb2, stag];
            If[idx === 0, idx = ci];
            NBAccess`NBCellSetTaggingRule[nb2, idx, {$iDocTagRoot, "syncTag"}, Inherited];
            If[! StringQ[response] || StringTrim[response] === "" ||
                StringStartsQ[response, "Error"] || StringStartsQ[response, "[ERROR]"],
              $iDocLastFigError = If[StringQ[response], response, "(no response)"];
              iDocFigStatus[nb2,
                iL["図生成失敗: " <> StringTake[$iDocLastFigError, UpTo[160]] <> " … ($iDocLastFigError)",
                   "Diagram failed: " <> StringTake[$iDocLastFigError, UpTo[160]] <> " … ($iDocLastFigError)"], 10],
              (* 正常: コード → 図 *)
              code = iDocFixGraphicsCode[iDocCleanComputeResponse[response]];
              gfx = Quiet @ TimeConstrained[Check[ToExpression[code], $Failed], 30, $Failed];
              If[gfx =!= $Failed, gfx = Quiet @ Check[iDocApplyFont[gfx, iDocStandardFont[]], gfx]];
              boxes = If[gfx === $Failed, $Failed, Quiet @ Check[ToBoxes[gfx], $Failed]];
              If[! iDocFigureBoxesQ[boxes],
                NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagFigCleanCode, code];
                $iDocLastFigError = code;
                iDocFigStatus[nb2, iL[
                  "図生成: 生成コードが図になりませんでした ($iDocLastFigError)",
                  "Diagram: generated code is not a figure ($iDocLastFigError)"], 10],
                (* セルへ反映 (表示はラスター(既定)) *)
                content = iDocFigureContent[gfx];
                NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagFigOutline, Compress[oc]];
                NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagFigCleanBoxes, Compress[content]];
                NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagFigCleanCode, code];
                NBAccess`NBCellSetTaggingRule[nb2, idx, $iDocTagMode, "figClean"];
                iDocWriteCellContent[nb2, idx, content];
                NBAccess`NBCellSetOptions[nb2, idx, Sequence @@ $iDocCleanFigCellOpts];
                NBAccess`NBSelectCell[nb2, idx];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL["図を生成しました", "Diagram generated"]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]]]],
        nb, PrivacyLevel -> privLevel, Fallback -> ClaudeCode`GetPaletteFallback[]]];
    NBAccess`NBSelectCell[nb, cellIdx];
    cellIdx
  ];

(* ============================================================
   更新(高品質化): 画像生成AI / ベクター強化
   ============================================================ *)

iDocOpenAIKey[] :=
  Quiet @ Check[NBAccess`NBGetAPIKey["openai", PrivacySpec -> <|"AccessLevel" -> 1.0|>], $Failed];

(* OpenAI 応答(ByteArray/String)から b64 画像を取り出して Image を返す。失敗時 "Error: ..." *)
iDocOpenAIDecodeImage[resp_] :=
  Module[{status, bodyText, parsed, b64, out},
    If[resp === $Failed, Return["Error: HTTP request failed"]];
    status = resp[[1]];
    bodyText = If[ByteArrayQ[resp[[2]]],
      Quiet @ Check[ByteArrayToString[resp[[2]], "UTF-8"], ToString[resp[[2]]]],
      ToString[resp[[2]]]];
    If[status =!= 200,
      Return["Error: HTTP " <> ToString[status] <> " " <> StringTake[bodyText, UpTo[500]]]];
    parsed = Quiet @ Check[Developer`ReadRawJSONString[bodyText], $Failed];
    If[! AssociationQ[parsed],
      Return["Error: parse failed; body: " <> StringTake[bodyText, UpTo[400]]]];
    b64 = Quiet @ Check[
      Lookup[First[Lookup[parsed, "data", {<||>}], <||>], "b64_json", $Failed], $Failed];
    If[! StringQ[b64],
      Return["Error: no image data; body: " <> StringTake[bodyText, UpTo[400]]]];
    out = Quiet @ Check[ImportByteArray[BaseDecode[b64], "PNG"], $Failed];
    If[! ImageQ[out], Return["Error: image decode failed"]];
    out
  ];

(* img2img: 入力画像+プロンプト → 強化ラスター画像 (gpt-image-1 /images/edits, multipart)。
   画像は一時 PNG ファイルにして File[] で multipart アップロードする (最も確実な形式)。 *)
iDocOpenAIImageEdit[img_Image, promptText_String] :=
  Module[{key, tmpPng, resp, out},
    key = iDocOpenAIKey[];
    If[! StringQ[key] || StringTrim[key] === "", Return["Error: NOKEY-OPENAI"]];
    tmpPng = FileNameJoin[{$TemporaryDirectory,
      "docfig_" <> ToString[$ProcessID] <> "_" <> ToString[Hash[promptText]] <> ".png"}];
    If[! StringQ[Quiet @ Check[Export[tmpPng, img, "PNG"], $Failed]],
      Return["Error: ENCODE"]];
    resp = Quiet @ Check[
      URLRead[HTTPRequest["https://api.openai.com/v1/images/edits",
        <|"Method" -> "POST",
          "Headers" -> {"Authorization" -> "Bearer " <> key},
          "Body" -> {
            "model" -> "gpt-image-1",
            "prompt" -> promptText,
            "image" -> File[tmpPng]}|>],
        {"StatusCode", "BodyByteArray"}, TimeConstraint -> 300], $Failed];
    Quiet[DeleteFile[tmpPng]];
    out = iDocOpenAIDecodeImage[resp];
    out
  ];

(* text2img: プロンプト → 新規ラスター画像 (dall-e-3 /images/generations, JSON) *)
iDocOpenAIImageGen[promptText_String] :=
  Module[{key, body, json, resp},
    key = iDocOpenAIKey[];
    If[! StringQ[key] || StringTrim[key] === "", Return["Error: NOKEY-OPENAI"]];
    body = <|"model" -> "dall-e-3", "prompt" -> promptText, "n" -> 1,
      "size" -> "1024x1024", "response_format" -> "b64_json"|>;
    json = Quiet @ Check[Developer`WriteRawJSONString[body], $Failed];
    If[! StringQ[json], Return["Error: JSON"]];
    resp = Quiet @ Check[
      URLRead[HTTPRequest["https://api.openai.com/v1/images/generations",
        <|"Method" -> "POST",
          "Headers" -> {"Authorization" -> "Bearer " <> key},
          "ContentType" -> "application/json",
          "Body" -> StringToByteArray[json, "UTF8"]|>],
        {"StatusCode", "BodyByteArray"}, TimeConstraint -> 300], $Failed];
    iDocOpenAIDecodeImage[resp]
  ];

(* vector 更新のスタイル設定を文章化する (配色テーマ/影/角丸) *)
iDocPolishStyleInstr[] :=
  Module[{theme, shadow, rounding, colorJa, colorEn, shJa, shEn, rdJa, rdEn},
    theme = ToLowerCase @ If[StringQ[$iDocPolishColorTheme], $iDocPolishColorTheme, "auto"];
    shadow = ToLowerCase @ If[StringQ[$iDocPolishShadow], $iDocPolishShadow, "subtle"];
    rounding = ToLowerCase @ If[StringQ[$iDocPolishRounding], $iDocPolishRounding, "medium"];
    {colorJa, colorEn} = Switch[theme,
      "pastel", {"淡いパステルカラーで統一", "a unified soft pastel palette"},
      "monotone", {"グレースケール(モノトーン)で統一", "grayscale / monotone"},
      "vivid", {"鮮やかでコントラストの高い配色", "vivid, high-contrast colors"},
      "blueprint", {"ブループリント風(紺地に白の線と文字)", "blueprint style (navy background, white lines/text)"},
      "warm", {"暖色系で調和", "harmonized warm colors"},
      "cool", {"寒色系で調和", "harmonized cool colors"},
      _, {"元の配色を尊重しつつ調和させる", "respect the original colors while harmonizing"}];
    {shJa, shEn} = Switch[shadow,
      "none", {"影は付けない", "no drop shadows"},
      "medium", {"中程度のドロップシャドウ", "medium drop shadows"},
      "strong", {"はっきりしたドロップシャドウ", "strong drop shadows"},
      _, {"ごく控えめなドロップシャドウ", "very subtle drop shadows"}];
    {rdJa, rdEn} = Switch[rounding,
      "none", {"角は丸めず直角 (RoundingRadius を使わない)", "square corners (no RoundingRadius)"},
      "small", {"わずかに角丸 (RoundingRadius -> 0.06 程度)", "slightly rounded (RoundingRadius ~ 0.06)"},
      "large", {"大きめに角丸 (RoundingRadius -> 0.2 程度)", "largely rounded (RoundingRadius ~ 0.2)"},
      _, {"適度に角丸 (RoundingRadius -> 0.12 程度)", "moderately rounded (RoundingRadius ~ 0.12)"}];
    iL[
      "\n\nスタイル設定 (厳守):\n- 配色: " <> colorJa <> "\n- 影: " <> shJa <> "\n- 角丸: " <> rdJa,
      "\n\nStyle settings (strict):\n- Colors: " <> colorEn <> "\n- Shadows: " <> shEn <> "\n- Corners: " <> rdEn]
  ];

(* 更新プロンプト(ベクター強化用: 画像を見て影/装飾を加えた Graphics を出させる) *)
iDocPolishVectorPromptFn[variantNote_String:""] :=
  iL[
    "添付画像は Wolfram の Graphics ダイアグラムです。これを見栄え良く仕上げ直した Graphics 式を出力してください。\n" <>
    "- 配置・テキスト・接続関係・図の構造は厳密に保つ (位置や文言を変えない)\n" <>
    "- 箱やノードに控えめなドロップシャドウと角丸を付け、上品に整える\n" <>
    "- 線の太さ・矢印・余白を整え、配色は調和させる (派手にしない)\n" <>
    "- テキストに FontFamily は指定しない\n\n" <>
    "影付き角丸ボックスは必ず次の正しい記法に従うこと:\n" <>
    "  Graphics[{\n" <>
    "    DropShadowing[], EdgeForm[GrayLevel[0.4]], FaceForm[RGBColor[0.87,0.94,1]],\n" <>
    "    Rectangle[{0,0}, {2,1}, RoundingRadius -> 0.12],\n" <>
    "    Text[\"\:30e9\:30d9\:30eb\", {1,0.5}]}]\n" <>
    "厳守事項:\n" <>
    "- 影は必ずディレクティブ DropShadowing[] を対象プリミティブの直前にリストへ置く。" <>
    "関数 DropShadow は存在しない。図形を DropShadowing[図形] のように包む書き方も禁止。\n" <>
    "- 角丸は Rectangle の RoundingRadius オプションのみ。FilledCurve / JoinedCurve で囲まない。\n" <>
    "- 出力は単一の Graphics[...] 式のみ。マークダウン・コードフェンス・説明は含めない。\n" <>
    "- 自己完結 (外部ファイル・未定義シンボル・Import 不可)。そのまま評価でき、メッセージが出ないこと。",
    "The attached image is a Wolfram Graphics diagram. Output a refined, better-looking Graphics expression.\n" <>
    "- Strictly preserve placement, text, connections, and structure (do not change positions or wording)\n" <>
    "- Add subtle drop shadows and rounded corners to boxes/nodes; keep it elegant\n" <>
    "- Tidy stroke widths, arrows, spacing; harmonize colors (not flashy)\n" <>
    "- Do NOT set FontFamily on text\n\n" <>
    "Shadowed rounded boxes MUST follow this exact, valid syntax:\n" <>
    "  Graphics[{\n" <>
    "    DropShadowing[], EdgeForm[GrayLevel[0.4]], FaceForm[RGBColor[0.87,0.94,1]],\n" <>
    "    Rectangle[{0,0}, {2,1}, RoundingRadius -> 0.12],\n" <>
    "    Text[\"Label\", {1,0.5}]}]\n" <>
    "Strict rules:\n" <>
    "- Shadows: use the DIRECTIVE DropShadowing[] placed in the list BEFORE the primitives. " <>
    "There is NO function called DropShadow, and do NOT wrap shapes like DropShadowing[shape].\n" <>
    "- Rounded corners: ONLY via Rectangle's RoundingRadius option. Do not wrap in FilledCurve/JoinedCurve.\n" <>
    "- Output a SINGLE Graphics[...] expression only; no markdown, code fences, or explanation.\n" <>
    "- Self-contained; must evaluate cleanly with no messages."
  ] <> iDocPolishStyleInstr[] <> variantNote;

(* 更新プロンプト(画像生成AI用: 現在の図を高品質ラスターに) *)
iDocPolishImagePromptFn[] :=
  iL[
    "このダイアグラム画像を高品質に仕上げてください。各ボックスに柔らかいドロップシャドウを付け、" <>
    "配色とコントラストを整え、線や矢印を滑らかにし、プロフェッショナルな図にする。" <>
    "ただしテキスト・ラベル・要素の配置・矢印の向き・全体構造は元のまま厳密に保つこと。背景は白。",
    "Polish this diagram image to a clean, professional look: add soft drop shadows to the boxes, " <>
    "refine colors and contrast, and smooth the lines and arrows. " <>
    "Keep ALL text, labels, element positions, arrow directions, and overall structure EXACTLY as in the original. White background."
  ];

(* エラー時の共通処理: 全文を $iDocLastFigError に残し、ステータスバーに要点を出す *)
iDocFigFail[nb_, result_, label_String] := (
  $iDocLastFigError = If[StringQ[result], result, ToString[result]];
  iDocFigStatus[nb,
    Which[
      StringContainsQ[$iDocLastFigError, "NOKEY-OPENAI"],
        iL["更新失敗: OpenAI APIキー未設定 (SystemCredential[\"OPENAI_API_KEY\"])",
           "Polish failed: no OpenAI key (SystemCredential[\"OPENAI_API_KEY\"])"],
      StringContainsQ[$iDocLastFigError, "NOKEY"],
        iL["失敗: Anthropic APIキー未設定 (SystemCredential[\"ANTHROPIC_API_KEY\"])",
           "Failed: no Anthropic key (SystemCredential[\"ANTHROPIC_API_KEY\"])"],
      True,
        iL[label <> "失敗: " <> StringTake[$iDocLastFigError, UpTo[140]] <> " … ($iDocLastFigError)",
           label <> " failed: " <> StringTake[$iDocLastFigError, UpTo[140]] <> " … ($iDocLastFigError)"]],
    12];
  $Failed);

(* vector 更新を1回実行し、レンダリング済み Graphics を返す。失敗時 "Error: ..."。
   img: 元図のラスタ, hints: 抽出ヒント, variantNote: 案ごとの差別化指示。 *)
iDocPolishVectorOne[img_Image, hints_String, variantNote_String] :=
  Module[{result, code, gfx, boxes},
    result = iDocAnthropicLLM[iDocPolishVectorPromptFn[variantNote] <> hints, img];
    If[! StringQ[result] || StringTrim[result] === "" ||
        StringStartsQ[result, "Error"] || StringStartsQ[result, "[ERROR]"],
      Return[If[StringQ[result], result, "Error: no response"]]];
    code = iDocFixGraphicsCode[iDocCleanComputeResponse[result]];
    gfx = Quiet @ TimeConstrained[Check[ToExpression[code], $Failed], 30, $Failed];
    If[gfx =!= $Failed, gfx = Quiet @ Check[iDocApplyFont[gfx, iDocStandardFont[]], gfx]];
    boxes = If[gfx === $Failed, $Failed, Quiet @ Check[ToBoxes[gfx], $Failed]];
    If[! iDocFigureBoxesQ[boxes], Return["Error: 生成コードが図になりませんでした"]];
    gfx
  ];

(* 複数案から1つをダイアログで選ばせ、選択した Graphics を返す。キャンセル時は $Canceled。 *)
iDocChooseVariant[variants_List] :=
  If[Length[variants] === 1, First[variants],
    DialogInput[
      Column[{
        Style[iL["案を選んでください", "Choose a variant"], Bold, 12],
        Grid[
          Partition[
            Table[
              Button[
                Framed[Pane[variants[[i]], ImageSize -> 240],
                  FrameMargins -> 6, Background -> White],
                DialogReturn[variants[[i]]], Appearance -> "Palette"],
              {i, Length[variants]}],
            2, 2, {1, 1}, {}],
          Spacings -> {1, 1}]
      }, Alignment -> Center, Spacings -> 1],
      WindowTitle -> iL["更新: 案の選択", "Polish: choose a variant"]]];

(* 図セルを高品質化する。$iDocFigurePolishMethod で方法を切り替え。
   結果は figClean トグルに載せる (切替で 元図 ⇄ 高品質版、×清書 で元図に復元)。 *)
iDocPolishFigure[nb_NotebookObject, cellIdx_Integer] :=
  Module[{cellExpr, cell, img, method, result, gfx, boxes, desc, cleanContent, origContent,
          hints, nVar, variants, chosen},
    NBAccess`NBInvalidateCellsCache[nb];
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];
    If[iDocFigConfidentialQ[nb, cellIdx], Return[$Failed]];
    If[! TrueQ[ClaudeCode`GetPaletteFallback[]],
      iDocFigStatus[nb, iL[
        "更新(高品質化)には「課金API: 許可」が必要です。",
        "Polish needs 'Paid API: On'."]];
      Return[$Failed]];
    cellExpr = NBAccess`NBCellRead[nb, cellIdx];
    If[! MatchQ[cellExpr, _Cell] || ! TrueQ[NBAccess`NBCellHasImage[cellExpr]],
      iDocFigStatus[nb, iL["更新の対象となる図がありません。", "No figure to polish."]];
      Return[$Failed]];
    cell = NBAccess`NBResolveCell[nb, cellIdx];
    If[cell === $Failed, Return[$Failed]];
    img = Quiet @ Check[Rasterize[cell, ImageResolution -> 144], $Failed];
    If[! ImageQ[img],
      iDocFigStatus[nb, iL["図のラスタライズに失敗しました。", "Failed to rasterize the figure."]];
      Return[$Failed]];

    method = If[StringQ[$iDocFigurePolishMethod],
      ToLowerCase[StringTrim[$iDocFigurePolishMethod]], "gptimage"];
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["更新中(高品質化:" <> method <> ")... (課金API)",
         "Polishing (" <> method <> ")... (Paid API)"]];

    cleanContent = Switch[method,
      (* --- ベクター強化 (Anthropic → Graphics)。スタイル設定 + 複数案対応 --- *)
      "vector",
        hints = iDocExtractFigureHints[First[cellExpr]];
        nVar = If[IntegerQ[$iDocPolishVariants] && $iDocPolishVariants >= 1,
          Min[$iDocPolishVariants, 4], 1];
        If[nVar === 1,
          (* 単一案 *)
          gfx = iDocPolishVectorOne[img, hints, ""];
          If[! MatchQ[Head[gfx], Graphics | Graphics3D],
            Return[iDocFigFail[nb, gfx, "更新"]]];
          iDocFigureContent[gfx],
          (* 複数案 → ダイアログで選択 *)
          variants = Table[
            (Quiet[CurrentValue[nb, WindowStatusArea] =
               iL["更新中(案 " <> ToString[k] <> "/" <> ToString[nVar] <> ")... (課金API)",
                  "Polishing (variant " <> ToString[k] <> "/" <> ToString[nVar] <> ")... (Paid API)"]];
             iDocPolishVectorOne[img, hints,
               iL["\n案" <> ToString[k] <> ": 他案と少し異なる装飾/レイアウトのバリエーションにする。",
                  "\nVariant " <> ToString[k] <> ": make a slightly different decoration/layout from the others."]]),
            {k, nVar}];
          variants = Select[variants, MatchQ[Head[#], Graphics | Graphics3D] &];
          If[Length[variants] === 0,
            Return[iDocFigFail[nb, "全案の生成に失敗しました", "更新"]]];
          chosen = iDocChooseVariant[variants];
          If[! MatchQ[Head[chosen], Graphics | Graphics3D],
            iDocFigStatus[nb, iL["更新をキャンセルしました", "Polish cancelled"], 3];
            Return[$Failed]];
          iDocFigureContent[chosen]],
      (* --- dall-e-3 (説明 → 新規生成) --- *)
      "dalle",
        desc = iDocAnthropicLLM[iL[
          "この図を画像生成AI用に英語で詳しく描写してください。要素・配置・ラベル(原語のまま)・矢印の向き・配色を含め、説明文のみ出力。",
          "Describe this diagram in detail in English for an image generator: elements, layout, labels (verbatim), arrow directions, colors. Output only the description."], img];
        If[! StringQ[desc] || StringStartsQ[desc, "Error"], Return[iDocFigFail[nb, desc, "更新"]]];
        result = iDocOpenAIImageGen[
          "Clean, professional vector-style diagram with soft drop shadows, white background. " <> desc];
        If[! ImageQ[result], Return[iDocFigFail[nb, result, "更新"]]];
        BoxData[ToBoxes[result]],
      (* --- 既定: gpt-image-1 img2img --- *)
      _,
        result = iDocOpenAIImageEdit[img, iDocPolishImagePromptFn[]];
        If[! ImageQ[result], Return[iDocFigFail[nb, result, "更新"]]];
        BoxData[ToBoxes[result]]];

    (* 書き込みは別 tick へ逃がす (重い整形のデッドロック回避)。polish は figCleanCode 無し *)
    iDocCommitFigure[nb, cellIdx, First[cellExpr], cleanContent, Null,
      iL["更新完了", "Polish complete"]];
    cellIdx
  ];

(* セルが「今この瞬間、図を表示しているか」を現在の内容で判定する。
   モードではなく内容で見るので、テキスト⇔図トグルの状態に正しく追従する:
   - 図を表示中 → 清書/修正(再清書) の対象
   - テキストを表示中 → 概念図生成 / テキスト校正 の対象 *)
iDocIsFigureCell[nb_NotebookObject, cellIdx_Integer] :=
  TrueQ[NBAccess`NBCellHasImage[NBAccess`NBCellRead[nb, cellIdx]]];

iDocCleanFigureSelected[] :=
  iDocEntryDeferred[iDocCleanFigureSelectedImpl[]];

(* 清書ボタン: セルが図なら清書、テキスト(アイデア)なら概念図を生成する。 *)
iDocCleanFigureSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    Do[
      NBAccess`NBInvalidateCellsCache[nb];
      If[iDocIsFigureCell[nb, idx],
        iDocCleanFigure[nb, idx],          (* 図 → 清書 *)
        iDocDiagramFromText[nb, idx]],     (* テキスト → 概念図を生成 *)
      {idx, cellIdxs}];
    NBAccess`NBSelectCell[nb, First[cellIdxs]]
  ];

(* figClean ↔ figOutline のトグル。現在表示中の (編集済みの可能性がある)
   内容を保存してから反対側に切り替えるため、双方の手編集が保持される。 *)
iDocToggleFigureClean[nb_NotebookObject, cellIdx_Integer, mode_] :=
  Module[{current, outline, clean},
    current = iDocReadCellContent[nb, cellIdx];
    If[mode === "figClean",
      (* 清書表示中 → 手書きへ。現在の清書内容を保存 *)
      If[current =!= $Failed,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagFigCleanBoxes,
          Compress[current]]];
      outline = iDocGetCompressedTag[nb, cellIdx, $iDocTagFigOutline];
      If[outline === $Failed,
        MessageDialog[iL["元の手書き図が見つかりません。",
          "Original sketch not found."]];
        Return[$Failed]];
      iDocWriteCellContent[nb, cellIdx, outline];
      NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocOutlineFigCellOpts];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "figOutline"],
      (* 手書き表示中 → 清書へ。現在の手書き内容を保存 *)
      If[current =!= $Failed,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagFigOutline,
          Compress[current]]];
      clean = iDocGetCompressedTag[nb, cellIdx, $iDocTagFigCleanBoxes];
      If[clean === $Failed,
        MessageDialog[iL["清書図が見つかりません。",
          "Clean figure not found."]];
        Return[$Failed]];
      iDocWriteCellContent[nb, cellIdx, clean];
      NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocCleanFigCellOpts];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagMode, "figClean"]];
    NBAccess`NBSelectCell[nb, cellIdx];
    cellIdx
  ];

(* ============================================================
   図の翻訳 (figure translation)
   翻訳版の図 (図中の文字を翻訳先言語に置き換えたもの) を、テキストセルの翻訳と同じ
   mode="translated" / showTranslation で切り替える。内容の保持は図清書と同じ Compress 方式。
   ============================================================ *)

(* 図の翻訳データをもつセルか (どちらかの Compress タグがあれば翻訳セル) *)
iDocFigureTranslationCellQ[nb_NotebookObject, cellIdx_Integer] :=
  StringQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigTranslationBoxes]] ||
  StringQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagFigTranslationSrcBoxes]];

(* 原語図 ↔ 翻訳図の切替。showTrans: 現在翻訳図を表示中か。
   表示中の内容を相手側のタグに保存してから、もう一方の内容を書き込む。 *)
iDocToggleFigureTranslation[nb_NotebookObject, cellIdx_Integer, showTrans_] :=
  Module[{current, other},
    current = iDocReadCellContent[nb, cellIdx];
    If[TrueQ[showTrans],
      (* 翻訳図表示中 → 原語図へ。現在の翻訳図を保存 *)
      If[current =!= $Failed,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagFigTranslationBoxes,
          Compress[current]]];
      other = iDocGetCompressedTag[nb, cellIdx, $iDocTagFigTranslationSrcBoxes];
      If[other === $Failed,
        MessageDialog[iL["原語の図が見つかりません。", "Original figure not found."]];
        Return[$Failed]];
      iDocWriteCellContent[nb, cellIdx, other];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, False];
      NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocTranslatedCellOpts],
      (* 原語図表示中 → 翻訳図へ。現在の原語図を保存 *)
      If[current =!= $Failed,
        NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagFigTranslationSrcBoxes,
          Compress[current]]];
      other = iDocGetCompressedTag[nb, cellIdx, $iDocTagFigTranslationBoxes];
      If[other === $Failed,
        MessageDialog[iL["翻訳版の図が見つかりません。", "Translated figure not found."]];
        Return[$Failed]];
      iDocWriteCellContent[nb, cellIdx, other];
      NBAccess`NBCellSetTaggingRule[nb, cellIdx, $iDocTagShowTranslation, True];
      NBAccess`NBCellSetOptions[nb, cellIdx, Sequence @@ $iDocTranslationCellOpts]];
    NBAccess`NBSelectCell[nb, cellIdx];
    cellIdx
  ];

(* エクスポート用: 原語図を表示中のセルから翻訳版の図 (figTranslationBoxes) を PNG に書き出す。
   ラスターが取り出せなければ FrontEnd でラスタライズし、それも失敗すれば通常の画像出力に戻す。 *)
iDocExportTranslatedFigureImage[nb_NotebookObject, cellIdx_Integer, outDir_String,
    baseName_String] :=
  Module[{boxes, filePath, img},
    boxes = iDocGetCompressedTag[nb, cellIdx, $iDocTagFigTranslationBoxes];
    If[boxes === $Failed, Return[iDocExportCellImage[nb, cellIdx, outDir, baseName]]];
    filePath = FileNameJoin[{outDir, baseName <> ".png"}];
    If[FileExistsQ[filePath], Quiet[DeleteFile[filePath]]];
    img = iDocEmbeddedRasterImage[Cell[boxes, "Input"]];
    If[!ImageQ[img],
      img = Quiet[Check[Rasterize[Cell[boxes, "Input"], ImageResolution -> 300], $Failed]]];
    If[ImageQ[img], Quiet[Check[Export[filePath, img, "PNG"], $Failed]]];
    If[FileExistsQ[filePath], filePath,
      iDocExportCellImage[nb, cellIdx, outDir, baseName]]
  ];

(* 選択セルの清書を破棄し、元の手書き図に戻す。 *)
iDocDeleteCleanFigureSelected[] :=
  iDocEntryDeferred[iDocDeleteCleanFigureSelectedImpl[]];

iDocDeleteCleanFigureSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[ChoiceDialog[
        iL["選択セルの清書を破棄して手書きに戻しますか？",
           "Discard the clean-up and revert to the sketch?"],
        {iL["戻す", "Revert"] -> True, iL["キャンセル", "Cancel"] -> False},
        WindowTitle -> iL["確認", "Confirm"]],
      Do[
        Module[{mode, outline},
          NBAccess`NBInvalidateCellsCache[nb];
          mode = NBAccess`NBCellGetTaggingRule[nb, idx, $iDocTagMode];
          If[mode === "figClean" || mode === "figOutline",
            outline = iDocGetCompressedTag[nb, idx, $iDocTagFigOutline];
            (* 手書きを復元 (清書表示中の場合のみ書き換えが必要だが、
               figOutline でも同一内容なので安全に再書き込みする) *)
            If[outline =!= $Failed, iDocWriteCellContent[nb, idx, outline]];
            NBAccess`NBInvalidateCellsCache[nb];
            (* フレーム/タグをクリア *)
            NBAccess`NBCellSetOptions[nb, idx,
              CellFrame -> Inherited, CellFrameColor -> Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagMode, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigOutline, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigCleanBoxes, Inherited];
            NBAccess`NBCellSetTaggingRule[nb, idx, $iDocTagFigCleanCode, Inherited]]],
        {idx, Reverse[cellIdxs]}]]
  ];







(* ============================================================
   コア関数: 修正 (DocRefine) と 更新 (DocPolish)

   - 修正(Refine): 文法的・表現上の不自然さを最小限の修正で訂正。
                   元の意味・構成・文体・トーンを完全に保持する。
   - 更新(Polish): 内容（情報・主旨・意図）は保持しつつ、
                   文の構成や言い回しを必要に応じて大きく変更。

   どちらも:
   - Directive/Dictionary セルの指示を必ずプロンプトに含める。
   - 対象: paragraph, translated（翻訳表示中も含む）, 通常テキストセル。
   - 対象外: idea モード、compute モード、メタセル。
   - 翻訳付きセル（モード paragraph, 翻訳保存あり）は、
     本文修正後に翻訳も連鎖更新（DocExpandIdea のパラグラフ更新と同パターン）。
   - 翻訳表示中（mode = "translated", showTrans = True）の場合は
     翻訳テキストを直接修正し、$iDocTagTranslation も更新する。
   - セルアクセスは全て NBAccess 経由（プライバシー規約遵守）。
   ============================================================ *)

(* ---- プロンプト関数 ---- *)

iDocRefinePromptFn[text_String, context_String:""] :=
  context <>
  iL[
    "あなたは熟練した校正者です。以下のテキストを校正してください。\n" <>
    "ルール（優先度の高い順）:\n" <>
    "- 【最優先】Directives（指示）が提供されている場合は、その内容を厳守する。" <>
    "現在のテキストが Directives に違反している場合は必ず修正する。\n" <>
    "- Dictionary（辞書）が提供されている場合は、その用語対応を必ず使用する。\n" <>
    "- 文法的な誤り、表現上の不自然さ、誤字脱字を最小限の修正で訂正する。\n" <>
    "- 元の意味、内容、主張、構成、文体、トーンを完全に保持する。\n" <>
    "- Directives で指定されていない範囲では、必要最小限の変更のみ行う。\n" <>
    "- 修正の必要がない箇所はそのままにする。\n" <>
    "- 出力言語: 入力テキストと同じ言語\n" <>
    "- 前後の文脈を考慮するが、文書全体の流れに合うかは「修正」では判断材料に留める。\n" <>
    "- 【最重要】校正後のテキスト本文のみを出力すること。" <>
    "「Let me」「まず」「修正版:」等の前置き、思考過程、説明、メタコメントは絶対に含めない。" <>
    "出力の最初の文字から最後の文字まですべてが校正後のテキストでなければならない。\n" <>
    "- マークダウン記法は使わない。\n" <>
    "- リクエストを実行できない場合は、テキストではなく [ERROR]: に続けて理由を出力する。\n\n" <>
    "テキスト:\n" <> text,
    "You are a skilled editor. Proofread the following text.\n" <>
    "Rules (in priority order):\n" <>
    "- [HIGHEST PRIORITY] If Directives are provided, strictly follow them. " <>
    "If the current text violates the Directives, you MUST correct it.\n" <>
    "- If a Dictionary is provided, ALWAYS use the specified term mappings.\n" <>
    "- Correct grammatical errors, unnatural expressions, and typos with MINIMAL changes.\n" <>
    "- Preserve the original meaning, content, claims, structure, style, and tone exactly.\n" <>
    "- For aspects NOT specified by Directives, make only the necessary minimum changes.\n" <>
    "- Leave parts that need no correction unchanged.\n" <>
    "- Output language: same as input text\n" <>
    "- Consider surrounding context for reference, but do not restructure for document flow.\n" <>
    "- CRITICAL: Output ONLY the corrected text body. " <>
    "Do NOT include any preamble, thinking, meta-commentary, or labels " <>
    "such as 'Let me...', 'Here is the corrected version:', etc. " <>
    "The very first character of your output must be the start of the corrected text.\n" <>
    "- Do not use markdown formatting.\n" <>
    "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason.\n\n" <>
    "Text:\n" <> text
  ];

iDocPolishPromptFn[text_String, context_String:""] :=
  context <>
  iL[
    "あなたは熟練したライターです。以下のテキストをより完璧な形に磨き上げてください。\n" <>
    "ルール（優先度の高い順）:\n" <>
    "- 【最優先】Directives（指示）が提供されている場合は、その内容を厳守する。" <>
    "現在のテキストが Directives に違反している場合は必ず修正する。" <>
    "Directives が文体・トーン・話し方（例: ですます調、である調、敬語等）・" <>
    "表記規則を指定している場合は、現在の文体を破棄して Directives の指定に合わせる。\n" <>
    "- Dictionary（辞書）が提供されている場合は、その用語対応を必ず使用する。\n" <>
    "- 内容（情報・主旨・意図・主張）は完全に保持する。情報を追加したり削除したりしない。\n" <>
    "- 内容が正しい範囲では、文の構成、段落の組み立て、言い回し、表現は必要に応じて大きく変更してよい。\n" <>
    "- より明確で、読みやすく、プロフェッショナルな文章にする。\n" <>
    "- 冗長な箇所は簡潔にし、不明瞭な箇所は明確にし、論理の流れを整える。\n" <>
    "- 出力言語: 入力テキストと同じ言語\n" <>
    "- 前後の文脈を考慮して、文書全体の流れに合った文章にする。\n" <>
    "- 【最重要】磨き上げたテキスト本文のみを出力すること。" <>
    "「Let me」「まず」「改訂版:」等の前置き、思考過程、説明、メタコメントは絶対に含めない。" <>
    "出力の最初の文字から最後の文字まですべてが本文でなければならない。\n" <>
    "- マークダウン記法は使わない。\n" <>
    "- リクエストを実行できない場合は、テキストではなく [ERROR]: に続けて理由を出力する。\n\n" <>
    "テキスト:\n" <> text,
    "You are a skilled writer. Polish the following text into a more refined form.\n" <>
    "Rules (in priority order):\n" <>
    "- [HIGHEST PRIORITY] If Directives are provided, strictly follow them. " <>
    "If the current text violates the Directives, you MUST correct it. " <>
    "If Directives specify a style, tone, voice, register, or writing convention, " <>
    "DISCARD the current style and conform to the Directives.\n" <>
    "- If a Dictionary is provided, ALWAYS use the specified term mappings.\n" <>
    "- Preserve the content (information, main point, intent, claims) completely. " <>
    "Do not add or remove information.\n" <>
    "- Where the content is correct, feel free to substantially change " <>
    "sentence structure, paragraph organization, phrasing, and expression.\n" <>
    "- Make the text clearer, more readable, and more professional.\n" <>
    "- Streamline verbose passages, clarify unclear parts, improve logical flow.\n" <>
    "- Output language: same as input text\n" <>
    "- Consider the surrounding context to fit the overall document flow.\n" <>
    "- CRITICAL: Output ONLY the polished text body. " <>
    "Do NOT include any preamble, thinking, meta-commentary, or labels " <>
    "such as 'Let me...', 'Here is the polished version:', etc. " <>
    "The very first character of your output must be the start of the polished text.\n" <>
    "- Do not use markdown formatting.\n" <>
    "- If you cannot fulfill the request, output ONLY: [ERROR]: followed by the reason.\n\n" <>
    "Text:\n" <> text
  ];

(* ---- 共通実行ロジック ----
   修正と更新は対象テキストの取り扱いが共通なので、プロンプト関数だけを
   差し替える共通関数を実装する。modeName はステータス表示用ラベル。 *)

iDocRefineOrPolish[nb_NotebookObject, cellIdx_Integer,
    promptBuilder_, modeName_String, useFallback:(True|False)] :=
  Module[{mode, showTrans, currentText,
          directives, dictionary, context, prompt, privLevel, savedScroll,
          targetForTranslationUpdate},

    (* メタセルは対象外 *)
    If[iDocIsMetaCell[nb, cellIdx], Return[$Failed]];

    NBAccess`NBInvalidateCellsCache[nb];
    mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
    showTrans = TrueQ[NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagShowTranslation]];

    (* idea モード / compute モードは対象外
       - idea: アイデアメモであり、文法校正の対象として不適切
       - compute: コードのため文章校正と無関係 *)
    If[mode === "idea",
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["アイデアモードのセルは" <> modeName <> "の対象外です。",
           "Idea-mode cells are not subject to " <> modeName <> "."]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}];
      Return[$Failed]];
    If[mode === "compute",
      Quiet[CurrentValue[nb, WindowStatusArea] =
        iL["計算モードのセルは" <> modeName <> "の対象外です。",
           "Compute-mode cells are not subject to " <> modeName <> "."]];
      iDocOneShotAfter[With[{pNb = nb},
        Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}];
      Return[$Failed]];

    (* 自動スクロール無効化 *)
    savedScroll = Quiet[AbsoluteCurrentValue[nb, NotebookAutoScroll]];
    Quiet[SetOptions[nb, NotebookAutoScroll -> False]];

    (* 現在のセルテキスト（モードに関わらず表示中のもの） *)
    currentText = NBAccess`NBCellGetText[nb, cellIdx];
    If[!StringQ[currentText] || StringTrim[currentText] === "",
      Quiet[SetOptions[nb, NotebookAutoScroll -> savedScroll]];
      Return[$Failed]];

    (* コンテキスト収集: 指示・辞書を必ず含める *)
    directives = iDocCollectDirectives[nb];
    dictionary = iDocCollectDictionary[nb];
    context = directives <> dictionary <> iDocCollectContext[nb, cellIdx];
    prompt = promptBuilder[currentText, context];

    privLevel = NBAccess`NBCellPrivacyLevel[nb, cellIdx];

    (* 翻訳表示中(mode="translated", showTrans=True) の場合は翻訳を直接更新する。
       それ以外は本文を更新し、保存翻訳があれば連鎖更新する。 *)
    targetForTranslationUpdate = (mode === "translated") && showTrans;

    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[modeName <> "中...", modeName <> "..."]];
    iDocSetJobAnchorCell[nb, cellIdx];

    With[{nb2 = nb, ci = cellIdx, ss = savedScroll, fb = useFallback,
          mn = modeName, isTransUpdate = targetForTranslationUpdate},
      NBAccess`$NBLLMQueryFunc[prompt,
        Function[response,
          Module[{trimmed},
            NBAccess`NBInvalidateCellsCache[nb2];
            If[StringQ[response] && !StringStartsQ[response, "Error"] &&
               !StringStartsQ[response, "[ERROR]"],
              trimmed = StringTrim[response];
              (* セル本文を更新（編集追跡付き） *)
              iDocWriteAndTrack[nb2, ci, trimmed];

              If[isTransUpdate,
                (* 翻訳表示中だった場合: 保存翻訳も更新 *)
                NBAccess`NBCellSetTaggingRule[nb2, ci,
                  $iDocTagTranslation, trimmed];
                Quiet[CurrentValue[nb2, WindowStatusArea] =
                  iL[mn <> "完了", mn <> " complete"]];
                NBAccess`NBSelectCell[nb2, ci];
                Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                iDocOneShotAfter[With[{pNb = nb2},
                  Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
                (* それ以外: 本文更新後、翻訳保存があれば連鎖更新 *)
                Module[{trans, tl, oldTrans, idea2, ctx2, dict2, dir2},
                  trans = NBAccess`NBCellGetTaggingRule[nb2, ci, $iDocTagTranslation];
                  If[StringQ[trans] && StringTrim[trans] =!= "",
                    tl = iDocTranslationTargetForText[trimmed];
                    oldTrans = trans;
                    idea2 = NBAccess`NBCellGetTaggingRule[nb2, ci, $iDocTagAlternate];
                    If[!StringQ[idea2], idea2 = ""];
                    dir2 = iDocCollectDirectives[nb2];
                    dict2 = iDocCollectDictionary[nb2];
                    ctx2 = dir2 <> dict2 <> iDocCollectContext[nb2, ci];
                    NBAccess`$NBLLMQueryFunc[
                      iDocReTranslatePromptFn[trimmed, tl, oldTrans, idea2, ctx2],
                      Function[tResponse,
                        If[StringQ[tResponse] && !StringStartsQ[tResponse, "Error"] &&
                           !StringStartsQ[tResponse, "[ERROR]"],
                          NBAccess`NBCellSetTaggingRule[nb2, ci,
                            $iDocTagTranslation, StringTrim[tResponse]];
                          NBAccess`NBCellSetTaggingRule[nb2, ci,
                            $iDocTagTranslationSrc, trimmed]];
                        Quiet[CurrentValue[nb2, WindowStatusArea] =
                          iL[mn <> "完了", mn <> " complete"]];
                        NBAccess`NBSelectCell[nb2, ci];
                        Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                        iDocOneShotAfter[With[{pNb = nb2},
                          Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]],
                      nb2, PrivacyLevel -> NBAccess`NBCellPrivacyLevel[nb2, ci],
                      Fallback -> fb],
                    (* 翻訳なし: 完了 *)
                    Quiet[CurrentValue[nb2, WindowStatusArea] =
                      iL[mn <> "完了", mn <> " complete"]];
                    NBAccess`NBSelectCell[nb2, ci];
                    Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
                    iDocOneShotAfter[With[{pNb = nb2},
                      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]]],
              (* エラー *)
              Quiet[CurrentValue[nb2, WindowStatusArea] =
                iL[mn <> "エラー", mn <> " error"]];
              NBAccess`NBSelectCell[nb2, ci];
              Quiet[SetOptions[nb2, NotebookAutoScroll -> ss]];
              iDocOneShotAfter[With[{pNb = nb2},
                Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}]]]],
        nb, PrivacyLevel -> privLevel, Fallback -> useFallback]];

    (* 非同期呼び出し直後にセル選択を復元 *)
    NBAccess`NBSelectCell[nb, cellIdx];
  ];

DocRefine[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  iDocRefineOrPolish[nb, cellIdx,
    iDocRefinePromptFn,
    iL["修正", "Refine"],
    TrueQ[OptionValue[Fallback]]];

DocPolish[nb_NotebookObject, cellIdx_Integer, opts:OptionsPattern[]] :=
  iDocRefineOrPolish[nb, cellIdx,
    iDocPolishPromptFn,
    iL["更新", "Polish"],
    TrueQ[OptionValue[Fallback]]];

(* ---- パレット呼び出し ---- *)

iDocRefineSelected[] :=
  iDocEntryDeferred[iDocRefineSelectedImpl[]];

iDocRefineSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[Length[cellIdxs] === 1,
      Module[{idx = First[cellIdxs]},
        NBAccess`NBInvalidateCellsCache[nb];
        (* 図セルの「修正」= 現在の表示(清書図+手書きの追記)を再清書する *)
        If[iDocIsFigureCell[nb, idx],
          iDocCleanFigure[nb, idx, True],
          DocRefine[nb, idx, Fallback -> ClaudeCode`GetPaletteFallback[]]];
        NBAccess`NBSelectCell[nb, idx]],
      iDocRefineSelectedChain[nb, cellIdxs, 1, ClaudeCode`GetPaletteFallback[]]]
  ];

iDocRefineSelectedChain[nb_, idxs_, pos_, fb_] :=
  If[pos > Length[idxs],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[Length[idxs]] <> " セルを修正しました。",
         ToString[Length[idxs]] <> " cells refined."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["修正中: ", "Refining: "] <>
        ToString[pos] <> "/" <> ToString[Length[idxs]]];
    Module[{cellIdx = idxs[[pos]], mode},
      NBAccess`NBInvalidateCellsCache[nb];
      mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
      Which[
        (* 図セル: 同期で再清書してから次へ *)
        iDocIsFigureCell[nb, cellIdx],
          iDocCleanFigure[nb, cellIdx, True];
          iDocOneShotAfter[
            With[{pNb = nb, is = idxs, p = pos, f = fb},
              iDocRefineSelectedChain[pNb, is, p + 1, f]], {2}],
        iDocIsMetaCell[nb, cellIdx] || mode === "idea" || mode === "compute",
          iDocRefineSelectedChain[nb, idxs, pos + 1, fb],
        True,
          DocRefine[nb, cellIdx, Fallback -> fb];
          iDocOneShotAfter[
            With[{pNb = nb, is = idxs, p = pos, f = fb},
              iDocRefineSelectedChain[pNb, is, p + 1, f]], {2}]]]
  ];

iDocPolishSelected[] :=
  iDocEntryDeferred[iDocPolishSelectedImpl[]];

iDocPolishSelectedImpl[] :=
  Module[{nb, cellIdxs},
    {nb, cellIdxs} = iDocResolveTargetCells[];
    If[Length[cellIdxs] === 0,
      MessageDialog[iL["セルを選択してください。", "Please select a cell."]];
      Return[$Failed]];
    If[Length[cellIdxs] === 1,
      Module[{idx = First[cellIdxs]},
        NBAccess`NBInvalidateCellsCache[nb];
        (* 図セルの「更新」= 画像生成AI/ベクター強化で高品質化 *)
        If[iDocIsFigureCell[nb, idx],
          iDocPolishFigure[nb, idx],
          DocPolish[nb, idx, Fallback -> ClaudeCode`GetPaletteFallback[]]];
        NBAccess`NBSelectCell[nb, idx]],
      iDocPolishSelectedChain[nb, cellIdxs, 1, ClaudeCode`GetPaletteFallback[]]]
  ];

iDocPolishSelectedChain[nb_, idxs_, pos_, fb_] :=
  If[pos > Length[idxs],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL[ToString[Length[idxs]] <> " セルを更新しました。",
         ToString[Length[idxs]] <> " cells polished."]];
    iDocOneShotAfter[With[{pNb = nb},
      Quiet[CurrentValue[pNb, WindowStatusArea] = ""]], {3}],
    Quiet[CurrentValue[nb, WindowStatusArea] =
      iL["更新中: ", "Polishing: "] <>
        ToString[pos] <> "/" <> ToString[Length[idxs]]];
    Module[{cellIdx = idxs[[pos]], mode},
      NBAccess`NBInvalidateCellsCache[nb];
      mode = NBAccess`NBCellGetTaggingRule[nb, cellIdx, $iDocTagMode];
      Which[
        (* 図セル: 同期で高品質化してから次へ *)
        iDocIsFigureCell[nb, cellIdx],
          iDocPolishFigure[nb, cellIdx];
          iDocOneShotAfter[
            With[{pNb = nb, is = idxs, p = pos, f = fb},
              iDocPolishSelectedChain[pNb, is, p + 1, f]], {2}],
        iDocIsMetaCell[nb, cellIdx] || mode === "idea" || mode === "compute",
          iDocPolishSelectedChain[nb, idxs, pos + 1, fb],
        True,
          DocPolish[nb, cellIdx, Fallback -> fb];
          iDocOneShotAfter[
            With[{pNb = nb, is = idxs, p = pos, f = fb},
              iDocPolishSelectedChain[pNb, is, p + 1, f]], {2}]]]
  ];

End[];
EndPackage[];

(* ---- サブモジュール: 論文 PDF → ノートブック逆変換 (documentation_paper2nb.wl) ----
   毎回ロードする (ResoniteRealtime と同じ理由: サブモジュールだけ直したとき古い定義を残さない)。
   DocImportPaper / DocPaperAnalyzePage / DocPaperExtractComputations / DocPaperTeXToBoxes /
   DocPaperTextToTextData とパレット用 iDocImportPaperAction を定義する。 *)
Module[{dir = Quiet @ Check[DirectoryName[$InputFileName], ""], f},
  If[!StringQ[dir] || dir === "",
    dir = Quiet @ Check[ToString[Global`$packageDirectory], ""]];
  f = FileNameJoin[{dir, "documentation_paper2nb.wl"}];
  If[FileExistsQ[f],
    Block[{$CharacterEncoding = "UTF-8"}, Get[f]],
    Print["documentation: documentation_paper2nb.wl が見つからないためスキップ (", f, ")"]]];

(* パッケージロード時にパレットを自動表示 *)
Documentation`ShowDocPalette[];

(* パレットメニューに登録（claudecode.wl の AddToPalettesMenu と同じパターン） *)
Module[{itemList, dummyFunction, tempFunction, temp},
  SetAttributes[FrontEnd`AddMenuCommands, HoldRest];
  MathLink`CallFrontEnd[FrontEnd`ResetMenusPacket[{Automatic}]];
  itemList = {
    Item["Documentation",
      FrontEnd`KernelExecute[{EvaluatePacket[
        dummyFunction["Needs[\"Documentation`\"]; Documentation`ShowDocPalette[]"]]}],
      FrontEnd`MenuEvaluator -> Automatic]};
  temp = Function[x,
    tempFunction[{FrontEnd`AddMenuCommands["MenuListPalettesMenu",
      x]}]][itemList] /. dummyFunction -> ToExpression;
  temp /. tempFunction -> FrontEndExecute];