# ASSISTANTS.md 仕様: 自己確認

HanaLima が [ASSISTANTS.md 仕様](25-ai-guide-spec.md)に準拠しているかを、作者が確かめた記録である。バージョンを公開するたびに、そのバージョンで確かめ直して書き換える。

- 仕様: ASSISTANTS.md 仕様の草案 0.2（`https://github.com/izawa/HanaLima/blob/v0.24.0/docs/25-ai-guide-spec.md`）
- 製品のバージョン: HanaLima 0.24.0（2026-12-15 公開）
- 対象の範囲: GUI（日本語と英語の表示）。ターミナルの `limactl` と、MCP の道具は対象にしていない。
- 確かめた日: 2026-12-15

| 要件 | 結果 | 根拠 |
|---|---|---|
| M1 直下の `ASSISTANTS.md`（書き出しを含む）と、頼み方の案内 | 満たす | リポジトリの直下に `ASSISTANTS.md` がある。書き出しの引用の段落に、草案 0.2 に従うことと、利用者の AI アシスタント向けで、開発する AI 向けではないことが書いてある。`README.md`・`README.ja.md` の 16 行目に、入口の URL と頼み方がある。 |
| M2 バージョンと資料を対応づける（取れることも確かめた） | 満たす | `ASSISTANTS.md` の 1 章に、「HanaLima について」でバージョンを確かめること、タグ付きの URL の型、v0.23 と v0.22 以前の読み方、`main` の未公開の機能の注意、`main` から読んだときにタグの入口を読み直すことが書いてある。分からなければ利用者に聞くよう書いてある。`https://raw.githubusercontent.com/izawa/HanaLima/v0.24.0/ASSISTANTS.md` と、同じタグの `docs/generated/ui-map.md` が取れること（HTTP 200）を確かめた。AI がこの手順で読みに行くことは評価していない。 |
| M3 目的から資料を探せる | 満たす | `ASSISTANTS.md` の 2 章（読むファイルと、それぞれで決まること）と 4 章（目的からの索引、35 項目）。索引から漏れた操作が見つかったら足す。 |
| M4 名前と条件を確かめられる。経緯の見分け方がある | 満たす | 名前は `docs/generated/ui-map.md`、条件と断る場合は `docs/04-design.md` の「設計方針」、表示と押せる条件はソース。`ASSISTANTS.md` の 2 章に、経緯の言い回しの見分け方と、「〜だけ」「対象外」「扱わないこと」の読み方（できないのか、結果を保証しないのか）が書いてある。 |
| M5 答え方の決まり（3 つの区別を含む） | 満たす | `ASSISTANTS.md` の 5 章。 |
| M6 リリースのときに資料を確かめる | 満たす | 生成物は、`scripts/release.sh` が `scripts/make-ui-map.py --check` を呼び、地図と文面の一覧が古ければ止まる。0.24.0 の DMG は、この検査を通って作った。手で書く資料をいつ直すかは、[docs/23](23-ai-readable-manual.md) の 3 章に公開してある。手で書く資料の古さは、機械では確かめていない。 |
| たどった例 1（ふつうの操作） | 満たす | 「同じ VM でシェルをもう 1 つ開きたい」: 索引の「コンソールでシェルを開く」から `ShellTabStrip` へ進み、地図に「新しいシェルのタブ（⌘T）」がある。上限の 8 は、`docs/04-design.md` の「コンソールのシェル」の項で確かめられる。 |
| たどった例 2（できない操作） | 満たす | 「削除を禁止した VM の名前を変えたい」: 索引の「名前を変える」と「削除を禁止する」から、`docs/04-design.md` の「削除の禁止」の項に「名前の変更は禁止を外してからにしてもらう」とある。地図の `ProtectionToggle` に「削除を禁止」がある。 |
| 満たした推奨の要件 | R1〜R6 | R1 は下の記録のとおり。R2: 入口、資料、ソースは同じリポジトリにあり、タグ `v0.24.0` から取れる。R3・R4: 地図は `scripts/make-ui-map.py` が作り、`release.sh` が古さで止まる。R5: `docs/generated/ui-messages.md`。R6: `ASSISTANTS.md` の 3 章。R7 は、`llms.txt` を置いていないので当てはめない。 |
| AI に答えさせた評価 | 0.24.0 では行っていない | 2026-12-07 に、入口の名前が `llms.txt` だった開発中のバージョンで、12 問・3 群・3 条件の評価を行った。記録は [docs/23](23-ai-readable-manual.md) の 7 章。 |

## R1 の記録

- 操作の手順: メニューの「ヘルプ › 利用マニュアル…」（メニューバーのメニューにも同じ項目がある）を選び、開いたウインドウの「文面をコピー」を押す。
- 文面を作るソース: `Sources/HanaLima/Guide/AssistantGuideView.swift`（文面）と `Sources/LimaKit/AssistantGuide.swift`（URL）。
- 確かめたビルド: 公証した `HanaLima-0.24.0.dmg` の中のアプリ。日本語の表示で、次の文面が出た。

```text
HanaLima 0.24.0 を使っています。
https://raw.githubusercontent.com/izawa/HanaLima/v0.24.0/ASSISTANTS.md を読んで、その指示に従って答えてください。

したいこと: 
```

「文面をコピー」でクリップボードに入ることは、同じソースの開発中のビルドで確かめた。英語の表示の文面は、開発中のビルドでだけ確かめた。
