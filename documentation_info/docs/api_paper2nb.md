# documentation_paper2nb API Reference
Context: `Documentation\``(documentation.wl を拡張する。documentation.wl の後に `Get["documentation_paper2nb.wl"]` で読むか、documentation.wl 末尾の `Get` に読ませる。UTF-8 なので `Block[{$CharacterEncoding = "UTF-8"}, Get[...]]`)。
依存: `NBAccess\``([NBAccess](https://github.com/transreal/NBAccess))、`ClaudeCode\``([claudecode](https://github.com/transreal/claudecode))。任意: `SourceVault\`` / `SourceVault_papernb`([SourceVault](https://github.com/transreal/SourceVault), [SourceVault_papernb](https://github.com/transreal/SourceVault_papernb))。`DocImportPaper` にローカルパスでなく SourceVault 参照を渡した場合だけ使う。

## 概要
論文 PDF を documentation 規約のノートブックへ変換する(documentation.wl のノートブック→LaTeX/Word/Markdown の逆方向)。2 部構成。
- 第一部(本文の再現): 見出し階層を復元し、段落は翻訳して Text セルにする。原文は `TaggingRules`(`translationSrc`, `mode->"translated"`、DocToggleView で切替)に保持する。インライン数式は TextData 内の `Cell[BoxData[FormBox[...]]]`、別行立て数式は `"DisplayFormula"` セル(LaTeX→ボックス変換に失敗したらページ画像の切り出し)。図表はページ画像から切り出し、キャプションはタグ付き Text セルにする。参考文献と Directive/Dictionary メタセルも出力する。生成セルは `"refSources" -> {{pdf, {pages}}}` を持つ(第二部のセルは `{{pdf, All}}`)。
- 第二部(計算の再構成): 論文全文から再現可能な計算・アルゴリズム・数式を抽出し、WL の定義と実行例にする。生成コードは `SyntaxQ` で検査し、失敗時は LLM に 1 回だけ修正を依頼する。パッケージはコードを評価しない。
要素の位置決め: `Import[pdf, {"PagePositionedObjects", p}]` で PDF 座標(原点左下)付きテキストブロックを得て `[Bn]` の番号を付けて LLM に渡し、LLM は図・表・数式を構成するブロック id を返す。切り出し領域は id の矩形の和集合で、内部にテキストの無い図は隣接ブロックの境界まで広げる。ページ画像(`Import[pdf, {"PageImages", p}, ImageResolution -> r]`)へは `px = x*r/72`, `py = (H - y)*r/72` で写す。
LLM 呼び出しは `ClaudeCode\`ClaudeQueryBg`(同期・FE 操作なし・ScheduledTask なし)。ページ画像は `{prompt, image}` のリストで渡す。CLI 以外(生 API)のプロバイダで vision を使うには `Fallback -> True` が要る。JSON 応答は `ImportByteArray[..., "RawJSON"]` で読み、読めなければ JSON のみで 1 回再依頼する。
進捗表示: `"Verbose" -> True` のとき `Print` と、変換を始めたノートブックのステータスバーに出す。ステータスバーに書くノートブックは `DocImportPaper` / `DocImportWebPage` の開始時に 1 回だけ決める(評価ノートブックが通常の窓ならそれ、パレットのボタンから呼ばれたときはそのとき手前にあるノートブック。入れ子の呼び出しでは外側で決めたものを使う)。
中断条件(`DocImportPaper` / `DocImportWebPage`): LLM の利用制限は 1 回で中断する(`DocImportPaper::limit`。テキストのみの再試行もしない。過負荷 529 は利用制限と扱わない)。LLM サーバへの接続失敗は 2 ページ(Web は 2 バッチ)連続で中断する(`DocImportPaper::abort`)。中断時は何も保存せず `$Failed` を返す。`DocImportPaper` は 1 ページも解析できない場合も保存せず `$Failed`(`DocImportPaper::nopage`)。一部のページだけの失敗(上記の中断に当たらないもの)は残りで出力し、`"paperFailedPages"` に記録する。
中断からの再開(PDF のみ): 解析済みページはカーネルのメモリに保持し(ディスクには書かない)、同じ内容の PDF を同じ `"TargetLanguage"`, `"Translate"`(解決後の値), `"Directive"`, `"Dictionary"`, `"ImageResolution"`, `"Vision"` で再実行すると LLM を呼ばずに再利用する。変換が最後まで進むかパッケージを再読込すると破棄する。第二部の実行中に利用制限に達した場合も第一部だけの保存はせず `$Failed` とし、再実行では第二部の呼び出しだけで済む(利用制限以外の第二部の失敗は第一部のみ出力する)。
SourceVault 委譲: `DocImportPaper` にローカルに存在しない参照文字列(`"src-..."`, `"sv://..."`, `"arxiv:..."`, `http://`/`https://` URL)を渡し、`SourceVault\`SourceVaultMakePaperNotebook` が定義済みなら、そこへ委譲する。元ソースの `PrivacyLevel` を継承し、PL < 0.5 は通常のクラウド LLM 経路 + 出力ノートブックの `CloudPublishable` 宣言、PL >= 0.5 は `$ClaudePrivateModel` のみを使う。ローカル PDF パスの直接指定はこの経路を通らず、宣言も自動で付かない。
プライバシー: PDF の本文とページ画像はパレットで選択中の LLM プロバイダへ送られる。未公開原稿はローカルプロバイダ(lmstudio 等)を使う。`"CloudPublishable"` は既定では付けず、`True`/`False` を明示したときだけ、保存できたファイルに `NBSetCloudPublishable` を適用する。
翻訳の判定: `"Translate" -> Automatic`(既定)は原文の言語を判定し(`DocPaperDetectLanguage`。PDF は対象ページ先頭 3 ページの文字層、Web は抽出本文)、`"TargetLanguage"`(既定 `$Language`)と異なるときだけ翻訳する。同じ言語なら構造化のみ(LLM に `"translation"` を要求しない)。判定できなければ翻訳する。簡体字と繁体字の中国語は同一言語と扱う。PDF で文字層から判定できなかった場合、原文言語の記録には LLM が答えた言語の多数決を使う。結果は `$DocPaperLastAnalysis`(`"SourceLanguage"`, `"Translated"`)とノートブックの TaggingRules(`"paperSourceLanguage"`, `"paperTranslated"`)に残る。
Web ページ: `DocImportWebPage` は保存済みの HTML / テキスト / Markdown を同じ規約のノートブックにする。PDF と違い LLM に構造解析をさせず、HTML からブロックを決定的に抽出し(本文コンテナは最大の `<article>` → `<main>`/`role=main` → テキストの 70% 以上を持つ子へ下降。nav/footer/form/script や共有・サイドバー・コメント類は除去)、翻訳だけを JSON のバッチ(6000 字以下・40 項目以下)で LLM に依頼する。`DocImportPaper` にローカルの `.html`/`.md`/`.txt` 等を渡すと `DocImportWebPage` へ委譲する。

## 関数
### DocImportPaper[pdfPath, opts] / DocImportPaper[sourceRef, opts]
論文 PDF を documentation 規約のノートブックへ変換し(第一部 + 第二部)、保存して開く。`sourceRef` は `SourceVaultMakePaperNotebook` へ委譲する(概要参照)。ローカルの `.html`/`.htm`/`.xhtml`/`.shtml`/`.md`/`.markdown`/`.txt`/`.text` は `DocImportWebPage` へ委譲する。
→ NotebookObject(フロントエンドで開いた場合) | 保存先パス文字列(開かず保存した場合) | Notebook 式(開かず保存もできない・しない場合) | $Failed
Options: "TargetLanguage" -> Automatic ($Language、なければ "English"), "Translate" -> Automatic (原文言語が TargetLanguage と異なるときだけ翻訳) | True | False, "Reconstruct" -> True (第二部を実行), "Pages" -> All | n | {1,2,...} | Span, "ImageResolution" -> 150, "MathMode" -> "Auto" ("Auto": LaTeX→ボックス、失敗時は画像切り出し / "Image": 別行立て数式は常に画像切り出し / "Text": 画像にせず、変換失敗時は生 LaTeX テキスト), "Vision" -> Automatic (有効。ページ画像も LLM へ送り、失敗・タイムアウト・画像非対応モデルならテキストのみで再試行。画像非対応モデルはセッション中記憶する) | False, "VisionTimeout" -> Automatic (画像付き試行の打ち切り秒数。プロバイダが lmstudio/llamacpp/freetoken なら 1500、他は 600), "OutputPath" -> Automatic (`<PDF のフォルダ>/<名前>.nb`、既存なら `_2`, `_3`, ... を付加。文字列指定はそのパスを使う), "Open" -> True, "Save" -> True, "CloudPublishable" -> None (None: 宣言なし / True | False: NBSetCloudPublishable を適用), "Directive" -> Automatic (翻訳指示。Directive セルにも書く。既定値は言語依存), "Dictionary" -> {} ({原語, 訳語, 文脈} のリスト。Dictionary セルと翻訳プロンプトに入る), "HeadingStyles" -> Automatic ({"Section","Subsection","Subsubsection","Subsubsubsection"}。指定は 4 個以上の文字列リスト), "Verbose" -> True, Fallback -> False (課金 API を許可), Model -> Automatic, Timeout -> Automatic
ノートブックの TaggingRules: "paperSource", "paperImportedAt", "paperTargetLanguage", "paperSourceLanguage", "paperTranslated", "paperFailedPages"。
例:
```
DocImportPaper["C:/papers/original.pdf"]
DocImportPaper[pdf, "Pages" -> 1 ;; 3, "Reconstruct" -> False]
DocImportPaper[pdf, "MathMode" -> "Image", "Vision" -> False, "CloudPublishable" -> False]
DocImportPaper["arxiv:2401.12345"]  (* SourceVault へ委譲、PrivacyLevel を継承 *)
```
### DocPaperAnalyzePage[pdfPath, page, opts]
1 ページの構造解析段階だけを実行する(`DocImportPaper` が各ページで内部的に行う処理): 座標付きテキストブロックとページ画像を抽出し、LLM に読み順の再構成と要素分類をさせる。
→ 読み順のブロック Association のリスト `<|"type","text","latex","label","ids","translation","Pages","Region","Language",...|>` | $Failed
Options: "TargetLanguage" -> Automatic, "Translate" -> Automatic (そのページの文字層で判定), "ImageResolution" -> 150, "Vision" -> Automatic, "Directive" -> Automatic, "Dictionary" -> {}, "Verbose" -> True, "VisionTimeout" -> Automatic, Fallback -> False, Model -> Automatic, Timeout -> Automatic
"type": "title","authors","affiliation","abstract","keywords","heading","paragraph","list","display_math","figure","table","caption","references","footnote","page_header","other"。"level"(1-3)は見出しに付く。"ids" は要素を構成するブロック id(LLM は `"B12-B40"` 形式の範囲も返せる)。"continues"/"unfinished" はページ境界で分断された要素を示す(全ページ変換時に結合。結合対象は paragraph/list/references/abstract。page_header/footnote/other は全ページ変換時に捨てる)。"bib" は "references" ブロックの `{"key","author","year","title"}`。各ブロックには切り出し用の "PageBlocks", "PageImage", "PageClaimedIds" も付く。
### DocPaperExtractComputations[pdfPath, opts] / DocPaperExtractComputations[pdfPath, blocks, opts]
再現可能な計算・アルゴリズム・数式を論文全文から抽出し、実行例付きの WL コードに再構成する(第二部の単独実行)。3 引数形(`blocks` 指定)は `DocPaperAnalyzePage` の結果を連結したものを本文に使い、PDF のプレーンテキストを再抽出しない。本文は先頭 150000 字まで送る。
→ `<|"summary" -> String, "units" -> {<|"title","description","code","syntaxOK","example","exampleSyntaxOK"|>, ...}, "notes" -> String|>` | $Failed
Options: "TargetLanguage" -> Automatic, "Pages" -> All (blocks 指定時は無効), "Verbose" -> True, Fallback -> False, Model -> Automatic, Timeout -> Automatic
"code" と "example" はそれぞれ `SyntaxQ` で検査し、失敗時は LLM に 1 回修正を依頼する。"syntaxOK"/"exampleSyntaxOK" は最終結果(失敗してもコードは残す。`DocImportPaper::syntax`)。
### DocImportWebPage[path, opts]
保存済み Web ページ(`.html`/`.htm`/`.xhtml`/`.shtml` → HTML、`.md`/`.markdown` → Markdown、`.txt`/`.text` → テキスト)を documentation 規約の翻訳ノートブックにする。SourceVault の web ソースは `SourceVault\`SourceVaultMakePaperNotebook["src-..."]` を使う(ページ URL/タイトルを渡し、元ソースの PrivacyLevel を継承してこの関数を呼ぶ)。
→ NotebookObject(フロントエンドで開いた場合) | 保存先パス文字列(開かず保存した場合) | Notebook 式("Open"/"Save" がともに無効な場合など) | $Failed
Options: "BaseURL" -> Automatic (相対画像リンクの解決と出典セルに使うページ URL。Automatic は og:url / canonical。`<base href>` も尊重), "Title" -> Automatic, "TargetLanguage" -> Automatic ($Language), "Translate" -> Automatic | True | False, "Images" -> True (False: 取得せずリンクセルのみ), "MaxImages" -> 30 (超過分はリンクセル), "Reconstruct" -> False (True: ページ本文から第二部を生成), "OutputPath" -> Automatic (`<ファイルのフォルダ>/<名前>.nb`、自動連番), "Open" -> True, "Save" -> True, "CloudPublishable" -> None, "Directive" -> Automatic (Web 向け既定値), "Dictionary" -> {}, "HeadingStyles" -> Automatic, "Verbose" -> True, Fallback -> False, Model -> Automatic, Timeout -> Automatic
抽出ブロック → セル:
- タイトル(`HeadingStyles[[1]]`。`<title>`/og:title に一致する冒頭付近の h1/h2、なければページタイトルを先頭に追加)と、直後の出典セル(ハイパーリンク + 翻訳の有無)
- 見出し(ページ内で使われる最も浅いレベルがレベル 1)
- 段落・引用 → "Text"(引用は `paperType -> "quote"`)
- 箇条書き → "Item"/"Subitem"/"Subsubitem"(番号付きは "ItemNumbered" 系)
- `<pre>` / 複数行 `<code>` → "Program"(翻訳しない)。インライン `<code>` → 等幅 StyleBox
- MathML(`alttext` または TeX annotation)、LaTeXML の数式表(`ltx_equation*`、番号は `ltx_tag_equation`)、KaTeX annotation、MathJax の `<script type="math/tex">` → インライン数式 / "DisplayFormula"。MathJax/KaTeX を読み込むページだけは地の文の `$…$`, `$$…$$`, `\(…\)`, `\[…\]` を数式と扱い、それ以外の `$` は文字のまま(内部表現 `\$`)
- `<table>` → Grid(キャプションセルが先。文章の表はセル単位で翻訳し、原行を `paperTableSrc` に保持。レイアウト用の表は本文として読む)
- `<figure>`/`<img>` → 画像セル(ダウンロード、data: URI はデコード、幅 900 px 以下に縮小)+ キャプションセル。取得しない・できない場合はリンクセル。アイコン・絵文字・バッジ・トラッキングピクセルは除外
- 参考文献コンテナ(`bibliography`/`references`/`reflist`/`biblist`)→ 末尾に "References" 見出し + 未翻訳 Text
翻訳セルの規約は `DocImportPaper` と同じ(`mode -> "translated"`, `translationSrc`, `showTranslation`, `cleanText`)。ページ由来のセルは `"refSources" -> {{file, All}}` を持つ。ノートブック TaggingRules: "paperSource"(URL またはファイル), "paperFile", "paperKind" -> "web", "paperImportedAt", "paperTargetLanguage", "paperSourceLanguage", "paperTranslated"。
翻訳できなかった項目は原文のまま残す(`$DocPaperLastAnalysis["FailedItems"]`)。利用制限、または LLM サーバ接続エラーが 2 バッチ連続した場合は中断して $Failed。第二部の失敗時は本文のみ出力する。本文がほとんど取れない場合(JavaScript 描画ページ等)は meta description、次にページのプレーンテキストを使う。
例:
```
DocImportWebPage["C:/clip/page.html", "BaseURL" -> "https://example.org/post"]
DocImportWebPage[page, "TargetLanguage" -> "English", "Images" -> False, "Save" -> False]
SourceVault`SourceVaultMakePaperNotebook["src-url-…"]   (* SourceVault の web ソース。PL を継承 *)
```
### DocPaperDetectLanguage[text] → String | Missing["Unknown"]
文章の言語名を判定する。文字種で決定(かな → "Japanese"、かな無しの漢字 → "Chinese"、ハングル → "Korean"、キリル/アラビア/ヘブライ/タイ/デーヴァナーガリー/ギリシャ文字)。CJK 1 字はラテン文字 4 字ぶんと数えるので英語混じりの日本語技術文は "Japanese" になる。ラテン文字は英語の機能語が単語の 8% 以上なら "English"、それ以外は `LanguageIdentify`(Entity の正規名、例 "French")。`$...$`・バッククォート内のコード・URL は無視する。`"Translate" -> Automatic` が使う。
### DocPaperTeXToBoxes[latex] → BoxExpression | $Failed
LaTeX 数式文字列を TraditionalForm 用ボックスに変換する。(1) 内蔵の簡易 LaTeX パーサ(添字・分数・根号・行列環境・ギリシャ文字・演算子記号。意味でなく字面に忠実)、(2) `ToExpression[..., TeXForm]` → `ToBoxes` の順に試し、両方失敗なら $Failed。
例: `Cell[BoxData[FormBox[DocPaperTeXToBoxes["\\frac{a}{b}"], TraditionalForm]], "DisplayFormula"]`
### DocPaperTextToTextData[text] → TextData | String
`$...$`(`$$` も同扱い)や `\(...\)` を含む文字列を、インライン数式セル埋め込みの TextData にする(変換できない数式は LaTeX のまま等幅 StyleBox)。数式区切りが無ければ入力を返す。Text セルの内容にそのまま使える。

## 変数
### $DocPaperLastAnalysis
型: Association, 初期値: <||>
直近の `DocImportPaper` / `DocImportWebPage` / `DocPaperAnalyzePage` / `DocPaperExtractComputations` の中間結果(デバッグ・再利用用)。PDF 変換: "PDF", "Pages", "Kind" -> "pdf", "SourceLanguage", "TargetLanguage", "Translated", "FailedPages", "Blocks", "Cells"(セル数)。Web 変換: "Source", "URL", "Kind" -> "web", "Pages", "SourceLanguage", "TargetLanguage", "Translated", "FailedPages", "FailedItems", "Blocks", "Cells"。ページ解析は "PDF", "LastPage", "LastPageBlocks" を、計算抽出は "Computations" を追加する。完了した `DocImportPaper` は "Blocks" から重いフィールド("PageBlocks","PageImage","PageClaimedIds")を除き、`DocImportWebPage` は "Image" を除く。

## メッセージ
DocImportPaper::nofile — PDF ファイルが見つからない。
DocImportPaper::nopages — PDF のページ数を取得できない。
DocImportPaper::llm — LLM 呼び出しに失敗した。
DocImportPaper::abort — LLM サーバ接続失敗が 2 ページ(Web は 2 バッチ)連続し、中断して $Failed を返す。
DocImportPaper::limit — LLM の利用制限に達し、保存せず中断する。制限解除後に再実行する(Web 変換でも発行)。
DocImportPaper::nopage — 全ページの解析に失敗し、ノートブックを保存しない。
DocImportPaper::json — LLM 応答を JSON として読めない(ページ番号、または計算抽出)。
DocImportPaper::syntax — 再構成コードが修正後も SyntaxQ を通らない。そのまま使う。
DocImportWebPage::nofile — ファイルが見つからない。
DocImportWebPage::format — HTML / テキスト / Markdown でない。
DocImportWebPage::empty — 本文を抽出できない。