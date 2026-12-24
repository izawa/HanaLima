# 終了したアプリが「バックグラウンドで実行中」と Dock に残る条件を調べる

macOS 27 は、終了したアプリの処理がまだ残っていると、そのアプリを Dock に「バックグラウンドで実行中」と示します。Apple が公開している機能です（[利用者向け](https://support.apple.com/ja-jp/125671)、[開発者向け](https://developer.apple.com/documentation/appkit/managing-ongoing-background-processes-in-your-mac)）。

HanaLima は仮想ネットワークのヘルパーを `launchctl bootstrap` で launchd に登録します。ヘルパーのプロセスが 1 つも無くても、登録があるだけで HanaLima が Dock に残りました（2026-12-23、macOS 27.3.1）。Apple の文書には、残る条件は「終了しなかったバックグラウンドの処理」とあり、動いていない登録には触れていません。このプログラムは、これが macOS の不具合か、決められた動作か、HanaLima の作り方の問題かを見分けるためのものです。

## 使い方

```sh
./run.sh            # 通知の出ない 5 件（約 15 秒）。Dock に試験用のアイコンが出る
./run.sh --all      # 下の表の 10 件すべて。バックグラウンド項目を足すので、macOS の通知が出る
./run.sh --hold     # 片付ける前に止まる。Dock を目で確かめるときに使う
./run.sh --quiet    # Dock にアイコンを出さず、LaunchServices の記録だけを見る
./run.sh --build    # bin/probe だけを作る
CASES="none mre smrelay" ./run.sh --quiet   # 件を選んで試す
```

Apple シリコンの Mac と macOS 13 以降が要ります。`swiftc` の無い Mac では、別の Mac で `--build` してから、このフォルダごと写します。登録、アプリ、ソケットには実行ごとに違う名前を付け、終わると自分が作ったものだけを消します。HanaLima のネットワークには触りません。

## 試す 10 件

| case | アプリが残すもの | 何を確かめるか |
|---|---|---|
| `none` | 何も残さない | 残らないことの確認 |
| `child` | 動いているプロセス（`sleep`） | Apple の文書どおりに残ることの確認 |
| `running` | launchd の登録と、動いているプロセス | 同上（launchd 経由） |
| `idle` | launchd の登録だけ。一度も動かない | プロセスが無くても残るか |
| `socket` | ソケットを持つ登録（HanaLima と同じ形） | HanaLima と同じ形で残るか |
| `managed` | `socket` と同じで、plist を `~/Library/LaunchAgents` に置く | HanaLima と同じ置き場所で変わるか |
| `mapp` | `managed` と同じで、plist をアプリ自身が書く | HanaLima がネットワークを作るときの手順 |
| `mre` | `managed` と同じで、登録し、外し、もう一度登録する | HanaLima がヘルパーを入れ替えるときの手順 |
| `smappservice` | Apple が勧める `SMAppService` で登録 | 勧められた API なら残らないか |
| `smrelay` | `SMAppService` で登録した固定のエージェント（登録係）が、`~/Library/LaunchAgents` の plist を登録する | 名前の決まっていない登録でも、残さずに済むか |

結果の列は、`process` が残したプロセス、`runs` が launchd が起動した回数、`kept` が LaunchServices の記録に `exited-with-subordinates` があるか、`byjob` がその理由に登録が挙がっているか、`kept after removal` が片付けたあとも残っているかです。

## 結果の読み方

1. `made` が `ok` か `pid` で始まらない行は、残すことに失敗しているので判断に使いません。`smappservice` は `ok status 1`（有効）のときだけ使います。`status 2` は、システム設定での許可待ちです。
2. macOS 27 では、`none` が no で `child` が yes なら、機能は文書どおりに動いています。どちらかが違えば、ほかの行からは判断しません。
3. `idle` が yes なら、動いているプロセスが無いのに「実行中」と示しています。文書の説明と合わないので、Apple に報告する材料になります。
4. `smappservice` が no で `socket` か `managed` が yes なら、登録の方法で避けられます。HanaLima の側で直せる問題です。
5. `smappservice` も yes なら、勧められた API でも起きます。HanaLima の作り方だけの問題ではありません。
6. 古い macOS と、`idle` の行を比べます。26 で `child` も no なら、この機能がまだ無いバージョンです。27.0 から `child` も `idle` も yes なら、機能の最初からの動作です。27.0 で `child` が yes、`idle` が no で、27.3.1 でどちらも yes なら、途中で変わっています。

このプログラムだけでは、Apple がそう決めたのかどうかは分かりません。`idle` の扱いは、Apple に尋ねて初めて決まります。`kept` は内部の記録で、Dock の表示そのものではないので、`--hold` で目でも確かめます。

## 結果

macOS 27.3.1（26C91）、2026-12-23 と 24 日。「残った回数／試した回数」。

| case | `--quiet` | Dock に出すアプリ |
|---|---|---|
| `none` | 0／13 | 0／7 |
| `child`、`running`、`socket` | 1／1 | 1／1 |
| `idle` | 1／1 | 2／2 |
| `managed` | 6／6 | 0／5 |
| `mapp` | 10／10 | 4／4 |
| `mre` | 10／10 | 1／3 |
| `smappservice` | 0／7 | 0／4 |
| `smrelay` | 0／7 | 0／2 |

どの行も、残したものを片付けると記録から消えました。

- 動いているプロセスが無くても、登録があるだけで残ります（`idle`）。
- `SMAppService` で登録すると残りません。登録係を挟む方法（`smrelay`）でも残りません。Apple が勧める方法を使えば避けられるので、macOS の不具合だけの問題ではありません。
- Dock に出すアプリでは、`~/Library/LaunchAgents` の plist を登録しても残らないことがあります。残るかどうかを分ける条件は分かっていません。判定には、結果がそろう `--quiet` を使います。
- 古い macOS では試していません。
