# Documentation` API Reference

`Documentation`` パッケージ。アウトラインプロセッサ拡張：アイデア → パラグラフ展開システム。
依存: [NBAccess`](https://github.com/transreal/NBAccess), [ClaudeCode`](https://github.com/transreal/claudecode)
サブモジュール: [documentation_paper2nb`](https://github.com/transreal/documentation_paper2nb)（論文 PDF → ノートブック逆変換、documentation.wl 末尾で自動 `Get`）
ロード: `Block[{$CharacterEncoding = "UTF-8"}, Get["documentation.wl"]]`

## セル展開・切替

### DocExpandIdea[nb, cellIdx, opts]
指定セルのアイデアテキストを LLM でパラグラフに展開する。既にパラグラフ表示中なら現在のパラグラフを尊重しつつインプレース更新する。元のアイデアは TaggingRules に保存される。Bibliography セルがあれば引用候補コンテキストも自動収集してプロンプトに含める。Note/Dictionary/Directive セルは対象外。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)
例: `DocExpandIdea[EvaluationNotebook[], 3]`

### DocToggleView[nb, cellIdx] → String | $Failed
セルの表示モードを循環切替する。モード別動作: 通常セルはアイデア ↔ パラグラフ（→ 翻訳があれば翻訳へ）、mode="translated" セルは元テキスト ↔ 翻訳、mode="compute"/"computePrompt" セルはコード ↔ プロンプト、mode="figClean"/"figOutline" セルは手書き ↔ 清書済み図（`iDocToggleFigureClean` に委譲）。図の翻訳セル（mode="translated" で TaggingRules に figTranslationBoxes/figTranslationSrcBoxes を持つ）は原語図 ↔ 翻訳図を切り替える（`iDocToggleFigureTranslation` に委譲、テキスト編集検出は経由しない）。現在表示中の内容（編集済みでも）を保存してから切り替える。編集済みの場合（figClean/compute/図翻訳を除く）は他レイヤーをバックグラウンドで LLM 同期する（`iDocPostToggleSync`、切替前後の状態パターン別に4ケースで分岐: パラグラフ編集→翻訳更新、アイデア編集→パラグラフ再生成、翻訳表示中編集→元パラグラフ逆更新、translated セル元テキスト編集→翻訳更新）。Note/Dictionary/Directive セルは対象外。
例: `DocToggleView[EvaluationNotebook[], 5]`

### DocSplitCell[nb, cellIdx]
カーソル位置でセルを前半・後半に分割する。パラグラフ/翻訳表示中は表示テキストと保存データを対応位置で分割し、プロンプトがあれば LLM で前半・後半用に再生成する。普通のセルはテキストを単純に分割する。

### DocMergeCells[nb, cellIdxs]
複数セルを単一セルに合併する。テキスト・プロンプト・翻訳をそれぞれ結合し最初のセルに統合する。モード・スタイルは最初のセルを維持する。

## テキスト品質向上

### DocRefine[nb, cellIdx, opts]
選択セルのテキストを LLM で校正する。文法的・表現上の不自然さを最小限の修正で訂正し、元の意味・構成・文体・トーンを完全に保持する。Directive/Dictionary セルの指示は厳守する。翻訳付きセルの場合は翻訳も連鎖更新する。対象外: idea モード、compute モード、メタセル。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)
例: `DocRefine[EvaluationNotebook[], 3]`

### DocPolish[nb, cellIdx, opts]
選択セルのテキストを LLM でより完璧に書き直す。内容（情報・主旨・意図）は保持しつつ文の構成や言い回しを必要に応じて大きく変更する。Directive/Dictionary セルの指示は厳守する。翻訳付きセルの場合は翻訳も連鎖更新する。対象外: idea モード、compute モード、メタセル。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)
例: `DocPolish[EvaluationNotebook[], 3]`

## 翻訳・同期

### DocTranslate[nb, cellIdx, opts]
セルのテキストを翻訳する。翻訳結果は TaggingRules に保持し DocToggleView で切替可能。パラグラフモードと普通のセル（モード未設定）が対象。アイデアモード・翻訳表示中は対象外。普通のセルは言語を自動検出し、テキストが基準言語なら $DocTranslationLanguage へ、それ以外なら基準言語へ翻訳する。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)

### DocSync[nb, cellIdx, opts]
現在の指示(Directive)・辞書(Dictionary)の変更を単一セルに反映する。idea モードならパラグラフを再生成（翻訳があれば連鎖更新）。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)

### DocSyncAll[nb, opts]
ノートブック内の全 paragraph/idea セルを現在の指示・辞書・プロンプトに従って一括再生成する（コールバックチェーン方式で逐次実行、フロントエンドをブロックしない）。翻訳があれば連鎖的に翻訳も更新する。指示/辞書セルの最終更新時刻より後に編集されたセルはスキップ（高速化）。確認ダイアログを表示後、非同期でフロントエンドをブロックせず処理する。
Options: Fallback -> False (True でフォールバック LLM を使用)

## 計算モード

### DocCompute[nb, cellIdx, opts]
セルのテキスト（自然言語の計算依頼）を LLM で Wolfram Language コードに変換し、Input セル（compute モード）として書き込む。元のプロンプトは TaggingRules に保存され、DocToggleView でコード ↔ プロンプト表示を切替できる。既に compute モード（コード表示中）のセルには適用不可（先に DocToggleView でプロンプト表示に戻す必要がある）。対象外: メタセル。
→ $Failed（失敗時）
Options: Fallback -> False (True でフォールバック LLM を使用)

## セル挿入

### DocInsertNote[nb]
現在のカーソル位置に Note スタイルのセルを挿入する。ノートブックにスタイル "Note" が定義済みならそれを使用し、なければカスタム定義の Note セルを挿入する（薄い黄色背景）。

### DocInsertDictionary[nb]
現在のカーソル位置に Dictionary スタイルのセルを挿入する。翻訳時に LLM が遵守する用語対応を指定する（薄い青緑背景）。
形式: `{{<<Japanese>>, <<English>>, <<Context>>}, {"用語1", "term1", "文脈"}, ...}`（1行目はヘッダー、2行目以降が Context における用語対応）

### DocInsertDirective[nb]
現在のカーソル位置に Directive スタイルのセルを挿入する。展開・翻訳・同期の実行時に LLM が順守すべき指示を記載する（薄い赤紫背景）。複数の Directive セルを配置可能。

### DocInsertBibliography[nb]
現在のカーソル位置に Bibliography スタイルのセルを挿入する。参考文献リストを管理する（薄い灰青背景）。
形式: `{{<<Key>>, <<Author>>, <<Year>>, <<Title>>}, {"key", "author", "year", "title"}, ...}`
本文中で `<<cite:key>>` と記述するとエクスポート時に自動変換される。

## メタデータ編集

### DocEditFigureMeta[nb, cellIdx]
画像セルの図メタデータを編集するダイアログを表示する。ラベル（参照用キー）とキャプションを設定する。本文中で `<<fig:label>>` と記述するとエクスポート時に自動変換される。図セルの TaggingRules `documentation/figFullPage -> True` を設定すると LaTeX エクスポート時に独立ページ（`[p]`）の全ページ図になる（付録の図一覧など向け）。図の翻訳セルでは TaggingRules `documentation/figCaptionTranslation` に翻訳先言語のキャプションを保持し、エクスポート時に LLM 翻訳の代わりに使われる。

### DocEditRefSources[nb, cellIdx]
セルの依存資料を編集する。アタッチされた PDF のうちそのセルの内容生成に使われた資料と参照ページ番号を設定する。LaTeX+Math エクスポート時に該当ページのみを LLM に送付してトークン消費を削減する。

### DocAutoInsertCitations[nb]
ノートブック内の全セルに自動引用を挿入する。依存資料（refSources）から文献リストを構築し LLM が本文中の適切な位置に `<<cite:key>>` マーカーを挿入する。Bibliography セルが存在しなければ末尾に自動生成する。非同期チェーン実行でフロントエンドをブロックしない。

## エクスポート

### DocExportMarkdown[nb, opts]
ノートブックを Markdown 形式でエクスポートする。出力先: `NotebookDirectory[]/<ノートブック名>_md/`。Note/Dictionary/Directive/Bibliography セルは出力から除外される。画像はラスター→PNG、ベクター/計算結果→PDF で保存。`<<fig:label>>` と `<<cite:key>>` は自動変換される。Input セルはコードブロック、数式は TeX に変換される。
Options: "MathFormat" -> False (True で LLM による数式自動フォーマット)

### DocExportLaTeX[nb, opts]
ノートブックを LaTeX 形式でエクスポートする。出力先: `NotebookDirectory[]/<ノートブック名>_LaTeX/`。Note/Dictionary/Directive/Bibliography セルは出力から除外される。画像はラスター→PNG、ベクター/計算結果→PDF で保存。`<<fig:label>>` は `\ref{fig:label}` に、`<<cite:key>>` は `\cite{key}` に変換される。本文中の Unicode 数学記号（添字・ギリシャ文字・∈ → × ⌈ 等）は決定的に LaTeX 数式へ変換し、`_ ^ # % &` 等はエスケープする（LLM 不使用）。`\cite`/`\ref` のキーは ASCII に正規化される。プリアンブルは pLaTeX/upLaTeX（jsarticle+dvipdfmx, Overleaf の和文設定）と pdfLaTeX（CJKutf8）の両方で通るよう `iftex` で自動切替する。図は `[!htbp]` + 高さ制限で参照位置付近に配置。図セルの TaggingRules `documentation/figFullPage -> True` で独立ページ（`[p]`）の全ページ図にできる（付録の一覧図など）。
Options: "MathFormat" -> False (True で LLM による数式自動フォーマットを追加で行う)

### DocExportWord[nb, opts]
ノートブックを Word (.docx) 形式でエクスポートする。内部で DocExportMarkdown を実行し Pandoc で .docx に変換する。Pandoc がインストールされている必要がある。出力先: `NotebookDirectory[]/<ノートブック名>_md/<ノートブック名>.docx`
Options: "ReferenceDoc" -> None (テンプレート .docx ファイルのパス), "MathFormat" -> False (True で LLM による数式自動フォーマット)

エクスポート 3 種 (Markdown / LaTeX / Word) 共通の LLM 呼び出し: 数式セルなどで Box 式が変換し切れずに残ったときはセル画像から LaTeX に変換し (`"MathFormat"` の値によらない)、`"MathFormat" -> True` では本文行の数式整形も行う。翻訳表示中のノートブックでは文献題名と図キャプションの翻訳も行う。使うモデルは claudecode パレットで選んだモデル (`ClaudeCode`$ClaudeModel`) で、PrivacyLevel が 0.5 を超えるセルは `ClaudeCode`$ClaudePrivateModel` だけに送る (未設定なら送らない)。画像を渡せないモデル (zai / kimi / Codex) にはセル画像の代わりにセルの Box 式を文字で渡す。失敗しても別のモデルへは切り替えず、元のテキストのまま出力し、失敗した件数と理由を完了時のステータス表示に出す。

## 論文インポート（PDF → ノートブック逆変換）

`documentation_paper2nb.wl` サブモジュール（documentation.wl 末尾で自動ロード）。順変換（LaTeX/Word/Markdown エクスポート）の逆向きで、論文 PDF を documentation 規約のノートブックへ変換する。第一部で見出し・段落（翻訳 + 原文保持、mode="translated"）・インライン数式（LaTeX → TraditionalForm）・別行立て数式（DisplayFormula、失敗時はページ画像切り出し）・図表（画像切り出し + キャプション）・参考文献を復元し、第二部で論文中の計算・アルゴリズムを Wolfram Language 定義（未評価の Input セル + 実行例）に再構成する。LLM 呼び出しは `ClaudeCode`ClaudeQueryBg`（同期・FE操作なし）を使用。非公開原稿はローカル LLM プロバイダを選ぶこと（生成ノートブックの CloudPublishable 宣言は既定では付与しない）。

### DocImportPaper[pdfPath, opts] → NotebookObject | String (path) | $Failed
論文 PDF を documentation 規約のノートブックへ逆変換する（上記参照）。既定では PDF と同じフォルダに `<名前>.nb` を保存し、開いた NotebookObject を返す（ヘッドレスならパス、両方失敗すれば未保存の Notebook 式）。
Options: "TargetLanguage" -> Automatic ($Language), "Translate" -> True, "Reconstruct" -> True (第二部の計算再構成を実行), "Pages" -> All (All | {1,2,...} | Span), "ImageResolution" -> 150, "MathMode" -> "Auto" ("Auto": LaTeX→ボックス失敗時に画像 / "Image": 別行立ては常に画像 / "Text": 画像化しない), "Vision" -> Automatic (ページ画像もLLMへ渡す。失敗時はテキストのみで再試行), "VisionTimeout" -> Automatic (画像付き試行の打ち切り秒数。ローカルLLM 1500秒、他 600秒), "OutputPath" -> Automatic, "Open" -> True, "Save" -> True, "CloudPublishable" -> None (None | True | False, SourceVault 宣言), "Directive" -> Automatic (翻訳指示、Directiveセルにも書かれる), "Dictionary" -> {} ({原語,訳語,文脈} のリスト), "HeadingStyles" -> Automatic ({"Section","Subsection","Subsubsection","Subsubsubsection"}), "Verbose" -> True, Fallback -> False (課金API許可), Model -> Automatic, Timeout -> Automatic
例: `DocImportPaper["C:/papers/original.pdf"]`
`DocImportPaper[pdf, "Pages" -> 1 ;; 3, "Reconstruct" -> False]`

### DocPaperAnalyzePage[pdfPath, page, opts] → List | $Failed
PDF の 1 ページを LLM で構造解析し、読み順に並んだブロック（`<|"type","text","latex","label","ids","translation","Page","Region",...|>`）のリストを返す。DocImportPaper が内部で使う段階処理を単独で試すためのもの。
Options: "TargetLanguage" -> Automatic, "Translate" -> True, "ImageResolution" -> 150, "Vision" -> Automatic, "Directive" -> Automatic, "Dictionary" -> {}, "Verbose" -> True, "VisionTimeout" -> Automatic, Fallback -> False, Model -> Automatic, Timeout -> Automatic

### DocPaperExtractComputations[pdfPath, opts] / DocPaperExtractComputations[pdfPath, blocks, opts] → Association | $Failed
論文全文から再現可能な計算を抽出し `<|"summary" -> 要約, "units" -> {<|"title","description","code","example","syntaxOK"|>, ...}, "notes" -> 注意点|>` を返す。blocks を渡すと DocPaperAnalyzePage の全ページ連結結果を本文として使う。
Options: "TargetLanguage" -> Automatic, "Pages" -> All, "Verbose" -> True, Fallback -> False, Model -> Automatic, Timeout -> Automatic

### DocPaperTeXToBoxes[latex] → BoxData | $Failed
LaTeX 数式文字列を TraditionalForm のボックス式に変換する。内蔵の簡易 LaTeX パーサ（添字・分数・根号・行列環境・ギリシャ文字・演算子記号）を優先し、失敗時は `ToExpression[..., TeXForm] → ToBoxes` にフォールバックする。両方失敗なら $Failed。
例: `Cell[BoxData[FormBox[DocPaperTeXToBoxes["\\frac{a}{b}"], TraditionalForm]], "DisplayFormula"]`

### DocPaperTextToTextData[text] → TextData | String
`$...$` / `\(...\)` を含む文字列を、インライン数式セルを埋め込んだ TextData に変換する。数式が無ければ文字列をそのまま返す。Text セルの内容としてそのまま使える。

### $DocPaperLastAnalysis
型: Association, 初期値: なし（実行後に設定）
直近の DocImportPaper / DocPaperAnalyzePage / DocPaperExtractComputations の中間結果（`<|"PDF","Pages","Blocks","Computations","Cells"|>`）。デバッグと再利用のために保持する。

## パレット

### ShowDocPalette[] → NotebookObject
ドキュメント作成用パレットを表示する。展開・トグル・校正・更新・翻訳・分割・合併・エクスポート等のボタンを提供する（Method -> "Queued" で評価、フロントエンド競合を回避）。

## 変数

### $DocTranslationLanguage
型: String, 初期値: $Language が英語以外なら "English"、英語なら "Japanese"
翻訳先の言語名。ユーザーが任意の言語名に変更可能。
例: `$DocTranslationLanguage = "French"`