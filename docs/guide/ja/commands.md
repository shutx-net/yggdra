# コマンド

[目次](index.md) · [English](../en/commands.md)

yggdra のコマンドは 5 つです。`open`、`scan`、`view` が仕事をし、`help` と `version` はテキストを表示します。

## コマンド一覧

| コマンド | 内容 |
| --- | --- |
| `yggdra open <dir>` | `<dir>` を解析し、結果をビューアで開きます。`--output <file>` を指定しない限り、何も保存しません |
| `yggdra scan <dir> --output <file>` | `<dir>` を解析し、スナップショットをファイルに保存します。ウィンドウは開きません |
| `yggdra view <file>` | 保存したスナップショットを読み、検査してから、ビューアで開きます。アナライザは実行せず、ネットワークも要りません |
| `yggdra help` | すべてのフラグを含む使い方を表示し、終了ステータス 0 で終わります。`-h`、`--help`、`-help` も同じです |
| `yggdra version` | `yggdra 0.1.0` を表示し、終了ステータス 0 で終わります。`--version` と `-version` も同じです |

- `<dir>` は Go モジュール、またはその中のディレクトリです。アナライザは `<dir>` から上へ向かって `go.mod` を探すので、どちらを指定しても、モジュール全体が解析されます。
- 解析が未完了のときも、`scan` は終了ステータス 0 で終わります。そのスナップショットは正しいものだからです。サマリー行がそのことを伝えます（後述の「コマンドの出力」を参照）。
- `open` と `scan` には `go` コマンドが必要で、`open` と `view` にはデスクトップが必要です。`view` と `scan` は互いを必要としないので、ディスプレイのないマシンで `scan` し、デスクトップのあるマシンでファイルを `view` できます。両方に同じリリースを使ってください。

## アナライザのフラグ

`open` と `scan` は、`yggdra` と同じ場所にあるファイル `go-analyzer`、つまり Go アナライザを実行します。`--` の後ろに書いたものは、すべてそのままアナライザに渡されます。yggdra はこれらのフラグを一切解釈せず、`--` の後ろの単語が yggdra 自身のフラグに見えても、それはアナライザのものです。`view` はアナライザを実行せず、`--` を受け付けません。

```bash
yggdra open <dir> -- -goos linux -goarch amd64
yggdra scan <dir> --output graph.jsonl -- -goos linux -goarch amd64 -tags a,b
```

| フラグ | 意味 |
| --- | --- |
| `-goos <os>` | 解析するオペレーティングシステム。既定値は、そのマシン自身のものです |
| `-goarch <arch>` | 解析するアーキテクチャ。既定値は、そのマシン自身のものです |
| `-tags <list>` | 追加のビルドタグ (build tags)。コンマで区切ります |

- 1 回の実行で解析するのは、1 つのモジュールの 1 つのビルド構成 (build configuration) です。構成から外れるファイルはグラフに入りません（[結果の読み方](analysis.md)を参照）。別の構成を見たいときは、別のフラグでもう一度解析してください。
- 作ったマシンに左右されないスナップショットが欲しいときは、例のようにプラットフォームを指定してください。スナップショットは構成を記録していて、`Snapshot` タブがそれを表示します。
- タグは、英字、数字、`_`、`.` からなります。`-goos` と `-goarch` には、小文字の英字と数字を使い、その組み合わせは `go` コマンドが対応しているものでなければなりません。アナライザが拒否したフラグは、アナライザ自身の 1 行と `yggdra: the analyzer exited with status 2` を出して、実行を終わらせます。
- 解析は、あなたのマシンにあるものだけを使います。モジュールも Go ツールチェーンもダウンロードしないので、読めるのはモジュールキャッシュにある依存先だけです。`go.work` ファイルは無視し、C コンパイラは決して実行せず、`"C"` をインポートするファイルは除外します。
- アナライザをビルドした Go リリースを知りたいときは、`yggdra` のあるディレクトリで `go-analyzer -version` を実行してください。それが、アナライザが受け付ける最も新しいリリースです。

## yggdra のフラグ

| フラグ | コマンド | 意味 |
| --- | --- | --- |
| `--output <file>` | `scan`（必須）、`open` | スナップショットをファイルに保存し、既にあるファイルは置き換えます。書き込みに失敗したときは、古いファイルがそのまま残ります |
| `--view 2d` または `--view 3d` | `open`、`view` | 開始時の表示。既定値は `2d` です |
| `--select <ID>` | `open`、`view` | この ID を持つノードを選択し、そこへフレーミングします。どのノードにもない ID は、不正なコマンドラインです |
| `--timeout <seconds>` | `open`、`scan` | この秒数（整数、1 から 86400）が過ぎたらアナライザを止めます。既定値は 600 です |
| `--width <px>` と `--height <px>` | `open`、`view` | ウィンドウの大きさで、64 から 16384 ピクセルです。既定値は 1280 と 800 です。その後でウィンドウの大きさを変えられます |
| `--analyzer <path>` | `open`、`scan` | このアナライザを実行します。既定値は、`yggdra` ファイルのあるディレクトリの `go-analyzer` で、`yggdra` へのシンボリックリンクはたどります。`PATH` は決して探しません |

- フラグは `--flag value`、`--flag=value`、`-flag value` のどの形でも書けます。コマンドのディレクトリやファイルは、フラグ名のない 1 つの引数です。
- そのコマンドが取らないフラグは、名前を挙げて拒否されます。たとえば `view` に `--timeout` を付けた場合です。
- `yggdra help` は、スクリプト実行のフラグも一覧します。スクリプト実行は、ユーザーなしでビューアを動かすもので、プログラムのテストに使われます。

## コマンドの出力

`open` と `scan` は、ターミナルの標準エラー出力に 1 行ずつ書きます。次は、サンプルモジュールの `scan` です。

```text
yggdra: analyzing fixtures/go/basic
yggdra: 46 nodes, 19 edges, 0 errors, 5 warnings
yggdra: wrote <the absolute path of the file>
```

- `yggdra: analyzing <dir>` が最初に出て、ディレクトリは入力したとおりに表示されます。
- 続いて、アナライザが自分の標準エラー出力に書いたものが出ます。たとえば `go-analyzer: no go.mod found in <dir> or any parent directory` です。制御文字と、正しい UTF-8 ではないバイトは、`?` で表示されます。
- サマリー行は、ノード (node)（パッケージ、型、インターフェース、関数、メソッドで、外部のものも含みます）、エッジ (edge)（インポートと呼び出しの合計）、エラー、警告の数を数えます。数がちょうど 1 のときは、`1 edge` のように単数形になります。
- エラーがあると、サマリー行は `; the analysis is incomplete` で終わります。たとえば `yggdra: 16 nodes, 3 edges, 21 errors, 1 warning; the analysis is incomplete` です。その意味は[結果の読み方](analysis.md)で説明します。
- `yggdra: wrote <file>` は、保存したファイルを絶対パスで示します。

ウィンドウが開くと、さらに行が出ます。ウィンドウを開くライブラリ raylib は、`INFO:` で始まる行を標準出力に出し、yggdra は `imgui: 1.93.0 layout check passed` を足します。ウィンドウを閉じるときには、`yggdra: frames=<n> mean_frame_ms=<x>` と `imgui: textures created=<n> updates=<n> destroyed=<n>` も足します。Wayland では、raylib が `WARNING: GLFW: Error: 65548 Description: Wayland: The platform does not provide the window position` も出しますが、害はありません。これらの行は診断のためのもので、無視してかまいません。

## 終了ステータス

| ステータス | 意味 |
| --- | --- |
| 0 | 成功です。閉じるボタンでウィンドウを閉じた場合も成功です |
| 1 | 実行が失敗しました。スナップショットを読めない、または不正である、解析に失敗した、出力ファイルに書き込めない、ウィンドウを作れない、のいずれかです |
| 2 | コマンドラインが間違っています。yggdra は、何が間違っているかを 1 行で表示し、続けて使い方を表示します |

プログラムをテストするスクリプト実行には、さらに 2 つのステータスがあります。スクリプトの検査が失敗したときの 3 と、実行が制限時間を超えたときの 4 です。

## うまくいかないとき

| 表示 | 意味と対処 |
| --- | --- |
| `yggdra: the analyzer <path> does not exist; build it into bin/ next to yggdra, or pass --analyzer <path>` （`is not a file` と `is not executable` もあります） | `yggdra` がアナライザを見つけられませんでした。`yggdra` と `go-analyzer` を 1 つのディレクトリに置いてください。`yggdra` へのシンボリックリンクでも動きます。アナライザは実体のファイルの隣から探されるからです |
| `go-analyzer: no go.mod found in <dir> or any parent directory`、続いて `yggdra: the analyzer exited with status 1` | `<dir>` は Go モジュールの中にありません。モジュールのディレクトリか、その中のディレクトリを指定してください |
| `go-analyzer: no go command found on PATH` | `go` コマンドを `PATH` に入れてください。`open` と `scan` には必要で、`view` には要りません |
| `go-analyzer: the go command reports <version>, a newer Go release than <version>, which built the analyzer; the analyzer's type checker may not read code written for that release; put a go command of Go 1.27 or older first on PATH` | あなたの `go` コマンドは、アナライザをビルドした Go リリースより新しいものです。Go 1.27 以前の `go` コマンドを、`PATH` の先頭に置いてください |
| `yggdra: the analyzer did not finish within <n> seconds and was stopped` | 解析が `--timeout` より長くかかりました。指定しない場合の `--timeout` は 600 秒です。もっと大きな値を指定してください |
| `yggdra: <file>:<line>: <rule>: <message>`（`unsupported-version` のような規則名が入ります） | `view` が、このリリースで読めるスナップショットではないファイルを見つけました。リリースが読めるのは、自分で書いたスナップショットです。`scan` でスナップショットを作り直してください |
| `yggdra: cannot read <file>: file does not exist` | `view` に指定したファイルがありません |
| `yggdra: the window could not be created` | ウィンドウが開きませんでした。理由は、その前に出た raylib の行に書かれています。デスクトップがないか、ライブラリが足りないのかもしれません。README の [What It Needs](https://github.com/shutx-net/yggdra/blob/main/README.md#what-it-needs)（英語）に一覧があります。`scan` にウィンドウは要りません |
| `yggdra: ...; the analysis is incomplete` | 失敗ではありません。スナップショットは作られ、エラーの診断 (diagnostic) とともに表示されます。モジュールキャッシュにない依存先は、このようになります。[完了と未完了](analysis.md)を参照してください |
| `yggdra: cannot write <file>: <reason>` | `--output` に書き込めませんでした。たとえば、そのディレクトリがない場合です |

不正なコマンドラインは、`yggdra:` と理由、続いて使い方を表示し、終了ステータス 2 で終わります。例は、`yggdra: scan needs --output <file>: yggdra scan <dir> --output <file>`、`yggdra: <dir>: no such directory`、`yggdra: --select: no node has the ID "<ID>"` です。
