# パネルとステータスバー

[目次](index.md) · [English](../en/panels.md)

タイトルが `View` の左パネルには、上から順に、検索、コントロール、凡例、プロジェクトツリーがあります。タイトルが `Details` の右パネルには、2 つのタブがあります。ステータスバーは下端に沿って走ります。

## 検索

左パネルの上端にある入力欄は、入力するまでは、ヒント `search name or ID` を表示しています。検索の対象は、スナップショットのすべてのノードです。パッケージ、型、インターフェース、関数、メソッドが対象で、外部のものも含みます。

- 結果は最大 50 件で、次の順に並びます。名前が入力と等しいノード、次に名前が入力を含むノード、次に ID が入力を含むノードです。それぞれの中では、ID の順です。比較では、ASCII 文字の大文字と小文字は区別されず、それ以外の文字は厳密に比較されます。
- 結果には、ノードの種類と名前が `package basic` や `function Blank` のように表示されます。ホバーすると ID が見えます。リストは一度に 7 行を表示し、スクロールします。
- 結果をクリックすると、そのノードが選択され、カメラがそこに合います。プロジェクトツリーも、そのノードまで開きます。
- 何も一致しないときは、パネルに `no match` と表示されます。
- Escape キーは編集を終え、編集を始めたときの入力欄のテキストに戻します。Enter キーは編集を終え、テキストをそのまま残します。どちらも、ウィンドウは閉じません。

## 表示のコントロール

検索の下に、4 つのコントロールがあります。`edge kind`、`edges`、`hops` の選択肢にホバーすると、ツールチップが出ます。

| コントロール | 選択肢 | 内容 |
| --- | --- | --- |
| `view` | `2D`, `3D import layers` | 表示です。F2 キーでも切り替わります |
| `edge kind` | `imports`, `calls` | 描かれ、たどられるエッジです。パッケージ間のインポートか、宣言間の呼び出しで、呼び出しは表示されているボックスの間で足し合わされます |
| `edges` | `module`, `all`, `selection` | どの線を描くかです。`module` はモジュールのボックスの間のエッジを描き、`all` は外部パッケージを加え、`selection` は選択のエッジだけを描きます |
| `hops` | `1` から `5` | 選択の役割が何ステップ先まで届くかです |

ツールチップは、エッジの種類に従います。`imports` のとき、`module` は `imports edges between module packages`、`all` は `every imports edge, with the external packages`、`selection` は `only the imports edges of the selection` と表示します。`calls` のときは、それぞれ `calls between boxes of the module`、`every call, with the external packages`、`only the calls of the selection` と表示します。

## 凡例と操作

見出し `legend and controls` は、クリックするまで閉じています。開くと、ボックスの色（[ビューアのウィンドウ](viewer.md)と同じ名前）、選択とその隣の色、実線、破線、赤い十字が一覧され、続いて操作が一覧されます。操作は、F2 キー、ドラッグ、ホイール、クリック、ダブルクリック、ツリーの矢印です。

## プロジェクトツリー

ツリーは、左パネルの残りを占めます。その行は、ビューが表示しているボックスです。ディレクトリ、開いているディレクトリの下にはそのディレクトリとパッケージ、開いているパッケージの下にはその型、インターフェース、関数、開いている型やインターフェースの下にはそのメソッドが並びます。開始時には、すべてのディレクトリが開き、すべてのパッケージが閉じています。

- 行には、ディレクトリのラベルか、ノードの名前が表示されます。ホバーすると、ID か、ディレクトリのパスが見えます。行の色は、そのボックスの色を明るくしたものです。
- 行をクリックすると、そのボックスが選択され、カメラがそこに合います。
- 行の矢印をクリックすると、行が開閉します。これは、ボックスのダブルクリックとまったく同じく、ビューのボックスを展開または折りたたみます。
- ツリーはビューに追従します。ボックスをダブルクリックすると、その行が変わり、検索、詳細、ビューで行った選択は、その上の行を開いて、その行までスクロールします。

## `Selection` タブ

右パネルのタブ `Selection` は、選択されているものを説明します。何も選択されていないときは、`nothing selected` と表示し、パッケージかディレクトリをクリックするよう促します。

ノードについては、最初の行が事実です。

- `kind`（`package`、`type`、`function`、`method` など）、`name`、`ID`。
- `dir`。モジュールのパッケージの場合です。
- `external: not in the analyzed module`。外部のノードの場合です。
- `at`。宣言の名前の位置で、`file:line:col` の形です。位置を持つノードの場合です。
- ノードを含むものへのリンク。たとえば `in package calls`、`in directory .`、`in the external packages` です。クリックすると、そのボックスが選択され、カメラがそこに合います。

事実の下に、エッジがセクションに分かれて並びます。パッケージには `Imports` と `Imported by` があります。宣言には `Calls` と `Called by` があります。ほかのセクションは、エントリがあるときに表示され、どのタイトルにも `Imports (7)` のような数が付きます。タイトルは、選択がインポートまたは呼び出すものについてはオレンジ、選択をインポートまたは呼び出すものについてはシアンです。

エントリは、ほかの 1 つのボックスで、次の形です。

```text
<name>  established, <n> site(s)
<name>  established, interface method, <n> site(s)
(no target)  unresolved, <n> site(s)
```

- `established` は、解析がその呼び出し先を知っていることを意味します。`established, interface method` は、インターフェースのメソッドの呼び出しで、解析はそのコードを特定できません。紫で表示されます。`(no target)` は、関数値や、その場で書かれたインターフェースを介する呼び出しです。オレンジで表示されます。この 3 つは[結果の読み方](analysis.md)で説明します。
- 出現位置（サイト）とは、ソース内でそのエッジが現れる 1 か所です。エントリの矢印を開くと、出現位置が `file:line:col` の形で 1 行ずつ出ます。エントリ自体をクリックすると、反対側のボックスが選択され、カメラがそこに合います。ホバーすると、ID が見えます。
- エッジの下はメンバーです。パッケージの `Declarations`、型やインターフェースの `Methods`、ディレクトリの `Directories` と `Packages` です。それぞれの行は `function Blank` のような形で、クリックすると選択されます。

![パッケージ basic を選択し、Imports の最初のエントリを開いて出現位置を表示したところ](../images/details-sites.png)

図では、エントリ `embed` が開いていて、その 1 つの出現位置は `extras.go:4:4` です。検索の入力欄にはパッケージの ID が入っているので、コントロールの上のリストには、その ID を含むノードが表示されています。

選択したボックスが閉じていて、隠れたボックスを表しているときは、そのエッジの後に、さらに 3 つのセクションが続きます。そのボックスで終わる線と、その内側にある関係を示します。

- `<Kind> out (aggregated)` と `<Kind> in (aggregated)` は、そのボックスから出る線と入る線です。
- `<Kind> inside` は、ボックスの内側にあるものの間のエッジです。それらには線がありません。

`<Kind>` は `Imports` か `Calls` です。閉じたディレクトリには、この 2 つのエッジの種類のどちらにもこれらのセクションがあり、何かを含む閉じたパッケージ、型、インターフェースには、`calls` の種類にあります。エントリは、反対側のボックスの名前と、足し合わせたエッジと出現位置の数を示します。クラスは、ほかのエントリと同じく、`established, interface method` か `unresolved` になることがあります。

```text
<name>  established, <n> edge(s), <n> site(s)
```

これらのセクションのエントリを開くと、そのエントリが表すすべてのエッジの出現位置が出ます。各行は、エッジが現れる場所と、どの宣言を結ぶかを示します。

```text
<file>:<line>:<col>  <source> -> <target>
```

![3D で選択された閉じたディレクトリ。集約されたエントリを開いて出現位置を表示したところ](../images/aggregated-sites.png)

図では、2 つ目のサンプルモジュールのディレクトリ `.` が閉じていて、`calls` の種類で選択されています。そのセクション `Calls out (aggregated)` には、コードが呼び出す外部パッケージごと（`dep`、`fmt`、`io`、`strings`）のエントリと、呼び出し先のない呼び出しのエントリ `(no target)  unresolved, 6 edges, 11 sites` があります。エントリ `dep` が開いていて、その 1 つの出現位置は、`ExternalCalls` の中の `Hello` の呼び出しで、`calls.go:126:11` です。

## `Snapshot` タブ

タブ `Snapshot` は、解析が何であったか、何を見つけたかを示します。

- `analyzer` は、アナライザの名前とバージョンです。`status` は `complete`、またはオレンジの `incomplete (<n> errors)` です。
- `counts` は、ノード、パッケージ（外部のものの数付き）、型、インターフェース、関数、メソッド、imports エッジ、calls エッジ、そして診断 (diagnostic) とそのエラーと警告です。
- `context` は、アナライザが記録したビルド構成で、キーごとに 1 行です。Go アナライザは、`build_tags`、`cgo_enabled`、`downloads`、`go_version`、`goarch`、`goos`、`module` を記録します。
- `diagnostics (<n>)` は、診断ごとに 1 行で、重大度、位置、メッセージの順です。エラーは赤、警告は黄色です。行はパネルの端で切れ、メッセージを 1 行で表示します。ホバーすると、位置とメッセージ全体が見えます。

![サンプルモジュールの Snapshot タブ](../images/snapshot-tab.png)

図では、解析は完了しています。context には `goos: linux` と `goarch: amd64` が出ています。5 つの診断はすべて `excluded by the build configuration` という警告で、それぞれ除外されたファイルが付いています。

## ステータスバー

ステータスバーは、左から順に次の部分からなり、縦線で区切られています。

- 緑の `complete`、またはオレンジの `incomplete (<n> errors)`。
- 数。`<n> nodes, <p> packages (<x> external), <i> imports, <c> calls, <w> warnings` の形です。
- 表示、`view 2D` または `view 3D`。
- 選択。`nothing selected`、`selected <ID>`、`selected directory <label>` のどれかです。
- ポインタの下のボックス。あるときに、`pointer: <name> (<kind>) <ID>` の形で表示されます。

数がちょうど 1 のときは単数形になります。`incomplete (1 error)`、`1 node`、`1 package`、`1 import`、`1 call`、`1 warning` です。次は、[展開と折りたたみ](viewer.md)の図のステータスバーで、関数が選択され、ポインタがその上にあります。

```text
complete | 57 nodes, 8 packages (6 external), 7 imports, 29 calls, 0 warnings | view 2D | selected go:example.com/calls#Mixed | pointer: Mixed (function) go:example.com/calls#Mixed
```
