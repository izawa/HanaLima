# 開発ログ（2026-10-09）

HanaLima の最初の 1 日の経緯を時系列でまとめる。決定事項、実験、その結果を記録する。設計の要点は [04](04-design.md)、ネットワーク調査の詳細は [02](02-networking-investigation.md) を参照。

## 1. 調査と方針決定
- Lima 用の既存 GUI を調べた（lima-gui［Qt］、Limac［メニューバー］、xbar プラグイン、Podman Desktop 拡張）。VM の作成、リソース割り当て、仮想ネットワーク構築まで GUI でできるものは無かった → [01](01-research-and-architecture.md)。
- アーキテクチャは「SwiftUI ネイティブアプリ＋`limactl` CLI ラッパー」に決めた（Lima の Go コードはリンクしない）。
- 工数は、フルタイム 1 人で 3.5〜5 か月と見積もった（配布を除く）。
- ユーザーの決定: **macOS 26 以上のみ対応**。Lima 2.2.1 は Homebrew で導入。

## 2. MVP（`27ad64d`）
- LimaKit（ProcessRunner／LimaClient／各モデル）と SwiftUI アプリ（サイドバー、概要・コンソール・設定・ログの各タブ、作成シート）を作った。
- Lima v2.2.1 のソースから、`list --format json`（NDJSON）と `watch --json` のイベント形式を確認した。
- 実験と対処:
  - SwiftTerm 1.12 以降は Metal シェーダが必要で、最初は 1.11.2 に固定した。ユーザーが Metal Toolchain を入れたあと、1.20.x に上げた（1.99 は 2.0 のプレビュー版なので避けた）。
  - `--tty=false` ではイメージのダウンロード進捗が一切出ず、止まったように見えた（ユーザーがテストを中断した）。→ `DownloadMonitor` が Lima のキャッシュにある `data.tmp.*` のサイズと Content-Length から進捗を推定する。
  - テストを強制終了すると `limactl watch` が残った。→ アプリ終了時に止め、起動時に孤児プロセスを片付ける。
  - `sh` の孫プロセスがパイプを掴んだままだと、ストリームが終わらなかった。→ プロセス終了後のパイプ読み取り待ちを最大 1 秒にした。
  - 画面収録の権限が無い。→ Debug 用のスナップショット機能（アプリ内で描画して PNG に保存）を作った。
- アプリ名を LimaGUI から **HanaLima** に変更し、バンドル ID を `org.izawa.HanaLima` にした。フォルダ名もユーザーが変更した。

## 3. 設定編集とディスク（`5a11fb7`）
- `InstanceConfig`: 生の lima.yaml を Yams で読み、`limactl edit --set` 用の差分式を作る。実効設定をそのまま書き戻すと `~` が絶対パスになり、既定値も埋め込まれてしまうため、この方式にした。
- YAML 全体の保存: `limactl edit` はターミナル以外から全文を受け取る方法がないので、`VISUAL` をコピー用スクリプトにした。不正な YAML は拒否され、元のファイルはそのまま残る。
- `limactl edit` の失敗時に `lima.REJECTED.yaml` がカレントディレクトリに出るので、子プロセスは専用の一時ディレクトリで実行する。
- `limactl disk` の作成、サイズ変更、削除、接続を実装した。VZ では Lima が qcow2 を raw に自動変換する。

## 4. コンソールの接続待ち（`04a3325`）
- ユーザーから報告: 起動直後のコンソールで `Connection refused`、続いて `Connection reset by peer` が出た。
- 原因: `limactl list` は VM が起動した時点で Running を返すが、SSH が使えるのは約 1 分後。
- 対処: `watch` の `running` イベント（ホストエージェントが全要件を満たしたあとに送られる）を準備完了の合図にした。すぐ失敗した場合は自動で再試行する。SwiftTerm が返す終了コードは waitpid の生の値（65280 → 255）なので、変換して表示する。

## 5. ネットワーク調査（`3d8227b`）
- 試作: macOS 26 の `vmnet_network_create` と `vmnet_interface_start_with_network` は、`com.apple.security.virtualization` 付きの ad-hoc 署名であれば root なしで動く。
- Lima の VZ と QEMU は `networks: - socket:` で QEMU stream 形式のソケットに接続する。これを vmnet に中継すると、改造していない Lima でも DHCP、ホストとの通信、NAT、VM 同士の通信ができた。

## 6. 仮想ネットワーク（`020f3c2`）
- `hanalima-netd` と LaunchAgent（ソケットアクティベーション。`launch_activate_socket` は dlsym 経由で呼ぶ）を作った。アプリを閉じても、CLI から起動した VM でもネットワークが使える。
- 仮想ネットワークエディタ、VM の NIC 選択、作成時の NIC 選択を作った。
- ユーザーの確認: Mac から VM の lima0 へ ping が通った。

## 7. ブリッジと固定 IP（`a0fd62a` 〜 `f1d252d`）
- socket_vmnet のセットアップ画面: 公式リリースを取得し、SHA-256 を検証する。管理者認証は osascript で 1 回だけ。`limactl sudoers` の出力は visudo で検査してから配置する。
  - バグ: sudoers を 0440（root:wheel）で置いたため、admin だが wheel ではないユーザーには `--check` が読めなかった。→ 0444 にした。
- DHCP 予約: vmnet の予約が効かなかった。bootpd は DUID ベースのクライアント識別子でクライアントを識別するためで、ゲストの dhcpcd を `clientid` にすると .50 が割り当てられることを確認した。→ netd が、予約のある MAC からの要求に限りオプション 61 を除去する（`DHCPClientIDFilter`）。
- ユーザーが固定 IP 192.168.200.10 への ping を確認した。
- 2 回目の起動で予約が効かず .5 になった。→ 原因はフォーラム 847642 の不具合（アイドルになったネットワークは予約を失う）。→ netd を「最初の接続時に作成し、最後の切断で解放する」方式にした（`f00392c`、`355ed29`）。E2E で 2 回目も .50 になることを確認した。
- ブリッジ: 最初は `vmenet0` が DOWN のままで DHCP が届かなかった（tcpdump にも何も出なかった）。Mac を再起動すると、LAN の DHCP から 192.168.100.13 が取れた。
- **衝突の発見:** HanaLima のネットワークとブリッジを同時に使うと、`bridge100` の取り合いが起きた。片方が壊れ、Mac 本体の IPv4 も消えた（再起動で回復）。→ 同時使用を拒否する `NetworkConflict` を入れた（`355ed29`）。ユーザーが起動拒否の表示を確認した。
- サブネット作成の一時的な 1001 に対し、再試行を 60 秒にした（`f1d252d`）。

## 8. Apple への報告（`3f3c0ab` 〜 `b38d65f`）
- Lima を使わない再現ツール（`Prototypes/vmnet-bridge100-repro`）を作った。ユーザーの端末で手順を実行した。
  - 新規に作ったものどうしは、どちらの順でも共存した（`bridge100` と `bridge101`）。
  - **インターフェースを止めた vmnet_network を再利用したとき**だけ、`bridge100` を奪い、`en0` を外し、IPv4 が消えた。`sudo ipconfig set en0 DHCP` で回復した。
- その場で sysdiagnose を取得した。ユーザーが Apple Developer に無料登録し、Feedback Assistant（Developer Technologies & SDKs → macOS → Virtualization Framework）から **FB25122122** を送信した。
- 反省: Claude が確認なしに en0 のブリッジ実験を走らせてしまった（影響は無かった）。また、テストで SIGINT による即時終了を使ったため、サブネットを使えなくしてしまった。→ en0 に関わる実験は事前に確認すること、vmnet の実験は使い捨てのサブネットで行い正しく終了させることを決めた。

## 9. netd の終了処理（`e105f0c`）
- 判明: netd のシグナルハンドラが main actor 扱いになり、SIGTERM のたびに SIGTRAP で落ちていた。インターフェースを止めずに終了するため、サブネットが再起動まで使えなくなっていた（今日あちこちのサブネットが使えなくなったのは、主にこれが原因）。
- 対処: ハンドラを `@Sendable` にし、`Terminator.shutdownAndExit` ですべてのインターフェースを止め、ネットワークを解放してから終了する。インターフェースの停止は 1 回だけ実行する。E2E の `DaemonTerminationTests` を追加した。

## 10. 同時使用禁止の見直し（`feature/relax-network-conflict`）
- ユーザーの承認を得て、実機の VM で 6 パターン（起動・再起動の順序の組み合わせ、1 台の VM に両方の NIC）を検証した。すべて正常で、ホストの IPv4 も維持された（詳細は [02](02-networking-investigation.md) の末尾）。
- 起動の拒否を、確認ダイアログ（「このまま起動」/「キャンセル」）に変えた。設定画面の赤い警告も、オレンジの注意表示に変えた。
- バグ: 確認ダイアログが表示されなかった。同じビューに `.alert` を 2 つ付けると、片方しか効かないため。→ 内側のビューに移した。
- バグ（Claude の操作ミス）: デバッグ用の起動フックがネットワーク定義の読み込みより前に動いたため、確認なしで `hanalima-dev` を起動してしまった。→ フックを読み込みの後に移した。
- 判明: その起動では、socket_vmnet の起動と重なった demo のネットワーク作成が 1001 で 60 秒以上失敗した。netd は 60 秒で諦め、しかも `fail()` でプロセスごと終了していた。→ 作成の失敗ではプロセスを終了せず、VM が接続している間は再試行し続けるように変えた（別プロセスにサブネットを握らせた状態で、解放後 2 秒以内に接続できることを確認）。
- 判明: テストで使えなくなっていた 192.168.240.0/24 が、数時間後には再起動なしで使えるようになっていた。

## 11. メニューバーと自動起動（2026-10-09）
- メニューバー（`MenuBarExtra`）、設定画面、VM ごとのログイン時の自動起動（`limactl autostart`）を追加した。Lima 2.2.1 の自動起動は `~/Library/LaunchAgents/io.lima-vm.autostart.<名前>.plist` の有無で判定され、登録した VM の起動・停止は Lima が launchd 経由で行う。`--keep-alive` は無く、`--condition=boot` は sudo が必要なので扱わない。

## 12. root 不要のブリッジ（2026-10-09）
- 従来 API のブリッジが、entitlement 付きの署名なら root なしで動くことを実機で確かめ、netd の「ブリッジ」ネットワークとして組み込んだ（詳細は [02](02-networking-investigation.md)）。
- アプリでの確認中に 2 つの問題を見つけて直した: ネットワーク作成とブリッジ開始の競合で 1001 が続く件（ファイルロックで直列化）、ヘルパーの上書きで LaunchAgent が起動できなくなる件（バージョンごとに別名で配置）。

## 13. 公開（2026-10-10）
- MIT License で https://github.com/izawa/HanaLima として公開した。公開用の履歴は 1 件のコミットから始めた。
- `gh-pages` ブランチにティザーサイト（https://izawa.github.io/HanaLima/）を作った。
- ユーザーの方針で、他社の製品名は使わず、「GUI でかんたんに」のように実現していることで表現する。

## 14. v0.4（2026-10-10）
- スナップショット（QEMU、停止中のみ）、画面のサムネイル（VZ、画面ありのみ）、ログビューア（ホストエージェント、シリアル）、プロビジョニングの編集を追加した。Lima 2.2.1 の実際の挙動と、それに合わせた判断は [04](04-design.md) の「v0.4 の機能」。
- 判明した不具合: ウィンドウを閉じたまま終了すると、次の起動でメイン画面が開かず、メニューバーも「確認しています…」のままだった（ウィンドウの復元が原因）。メニューバーのアイコンから開くように直した。

## 15. ディスクを外付けに置く調査（2026-10-11）
- 一時的な VM の大きなファイルを外付けドライブに置けるかを調べた。VM のフォルダごとシンボリックリンクにすると `limactl list` に出なくなるので使えない。ディスクのファイル `disk` だけをリンクにすれば、VZ・QEMU とも動く（移すときは `rsync --sparse`）。詳細は [05](05-external-disk-investigation.md)。HanaLima の機能にするかは未定。

## 16. Wi-Fi のブリッジ（2026-10-11）
- 有線 en0 をつないだまま、Wi-Fi（en1）にブリッジする E2E を実行した。VM は LAN の DHCP からアドレスを取得し、ルーターへの ping も通った（3〜13 ms。電波を経由している）。ブリッジの E2E に、ルーターへの ping を足した。詳細は [02](02-networking-investigation.md)。

## 17. socket_vmnet のセットアップ画面をやめた（2026-10-12）
- 「socket_vmnet ならできて、HanaLima のネットワークではできないこと」を洗い出した。機能面ではなく、残るのは Lima 標準との互換（HanaLima なしでも動く `lima.yaml`、Lima の手順との一致）だけだった。導入（root、sudoers）は Lima の手順に任せ、セットアップ画面を削除した。既存の `lima:*` NIC は引き続き表示・起動・編集でき、未導入のときは追加の選択肢に出さない。

## 18. ディスクを外付けに置く機能（2026-10-12）
- 05 の調査をもとに、VM のディスクだけを別のドライブへ移す機能を実装した（設定タブの「ディスクの保存場所」、作成画面の保存場所、使用量の「外部」表示、ドライブが外れたときの警告と起動の停止、削除時の後片付け）。設計は [04](04-design.md)。
- E2E（`ExternalDiskEndToEndTests`）で 2 つの不具合が見つかった: 1 つのファイルを渡すと使用量が 0 になる、外付けのボリュームでは「重要な用途の空き容量」が返らず空きが 0 と判定される。どちらも直した。

- 実機の確認で 3 点を直した: ドライブを抜き差ししても表示が古いまま残る（場所をモデルの状態にし、マウントの通知で更新）、内蔵へ戻すとディスクが約 2 倍に膨らむ（`rsync --sparse` から `copyfile` の `COPYFILE_DATA_SPARSE` へ。末尾の穴は `truncate` で補う）、選んだフォルダが `HanaLimaDisks` だと `HanaLimaDisks/HanaLima Disks/…` と二重になる。

## 19. 作成時にホームの共有を外す（2026-10-12）
- macOS のゲストで AI のコーディングエージェントを隔離して動かす使い方を検討した。Lima の既定ではホームが読み取り専用でマウントされ、ゲストから Mac の認証情報が読めるため、作成画面に「ホームフォルダを共有」の切り替えを足した（オフで `--mount-none`）。`limactl create --mount-none` で `lima.yaml` の `mounts` が `null` になることを確かめた。
- 隔離の限界: ゲストはインターネットに出られるので、ゲストに渡した認証情報（トークン、API キー）でできることは防げない。渡す権限を絞る。

## 20. `limactl clone` と外付けのディスク（2026-10-12）
- VM の複製機能の検討で `limactl clone` を試した。APFS のクローンで一瞬に複製し（10 GB・実使用 267 MB の VM が 25 ミリ秒、空き容量はほぼ不変）、ホスト名、MAC アドレス、VZ のマシン識別子、SSH のポートとホスト鍵は新しくなる。dhcpcd の DUID はゲストのファイルなので元と同じ。
- ディスクを外付けに移した VM を clone すると、シンボリックリンクがそのまま写り、2 台が同じディスクを指した。HanaLima で複製側を削除すると、目印があるかしか見ていなかったので、元の VM のディスクまで消える不具合だった。目印の `instanceDir` と照合し、共有している VM は起動を止め、APFS のクローンで独立させられるようにした（E2E で実際の clone を確認）。

## 21. VM の複製と VZ のスナップショット（2026-10-12）
- 複製: `limactl clone` に HanaLima の後処理（手で指定した MAC を消す、ログを空に、外付けのディスクをクローン、記録）を足した。VM ごとの記録 `hanalima-vm.json` に親の ID を持たせ、CLI の clone・rename も見分ける。E2E で、手で指定した MAC が消え、ホスト名が新しく、データが同じで、コピーへの書き込みが元に及ばないことを確かめた。
- VZ のスナップショット: ディスクと `vz-efi` を APFS のクローンで保存する。最初は VM のフォルダの中に置いたが、サブフォルダがあると `limactl clone` が permission denied で失敗した（E2E で発見）。`~/.lima/_hanalima-snapshots/<VM の ID>/` に移した。E2E で、保存 5 秒未満、戻して起動すると元のデータ、スナップショットからの複製は保存時点のデータ、元の VM は今のデータ、を確かめた。
- 実機の確認で 2 点直した: メモが VM の切り替えで消える（入力ごとに保存）、スナップショットタブの説明文がボタンの横で折り返し、ウインドウの最小の高さが極端に大きくなる（説明文を別の行に）。

## 22. 複製と DHCP の識別子（2026-10-12）
- 懸念: `limactl clone` の複製はゲストの DUID（Alpine の `/var/lib/dhcpcd/duid` など）を引き継ぐ。bootpd はクライアント識別子（オプション 61）で相手を識別するので、予約なしの複製元と複製が同じ IP を受け取るおそれがあった。対策の案は、netd がすべての VM の要求からオプション 61 を外すこと。
- 確認: 複製元と複製を同じ HanaLima ネットワーク（10.252.x.0/24）につないで同時に起動する E2E（`CloneDHCPEndToEndTests`）を作った。Alpine（DUID は同一）、Fedora、Ubuntu LTS のいずれも別の IP（.2 と .3）になった。Alpine の dhcpcd は識別子を IAID＋DUID にし、IAID は既定で MAC から作るので、MAC の違う複製では識別子も違う。Ubuntu は Lima の netplan で MAC を識別子に使う。
- 結論: netd は変えない（オプション 61 の除去は予約のある MAC に限ったまま）。E2E を回帰の確認として残す。

## 23. E2E の通しと、持ち主のいないデータ（2026-10-12）
- E2E の後片付けを `defer { Task { … } }` から同期的な `E2ECleanup.deleteInstances` に替えた（Task はテストの終了までに走らず VM が残った）。全 12 スイートを通しで実行し、すべて通過（約 25 分、ブリッジは除く）。
- 使用量に、VM ごとのスナップショットの容量と、`limactl delete` で消した VM が残したスナップショット・外付けのディスクを表示し、削除できるようにした。実機で、CLI で消した VM のスナップショットが表示され、削除後は `fedora` のスナップショットだけが残ることを確かめた。

## 24. 作業フォルダだけを共有（2026-10-12）
- 作成画面でホームの共有をオフにしたとき、作業フォルダを 1 つ選べるようにした（`--mount-only=<パス>:w`）。使い捨ての VM で、空白を含むパスでも同じパスにマウントされ、ゲストから書いたファイルが Mac に現れ、`/Users` は見えないことを確かめた。

## 25. VM をホストから切り離せるか（2026-10-14）
- マルウェアの検証のための「ゲスト専用ネットワーク」の前提として、Lima の VM に残るホストとの経路を調べた（[06](06-isolation-investigation.md)）。共有、ポートの自動転送、ゲストエージェント（`plain: true`）は閉じられたが、NIC 0（usernet）を外す設定はなく、インターネット、LAN、Mac の `127.0.0.1` のサービスに届いた。ゲスト専用ネットワークは作らないことにした。
- 「ホームフォルダを共有しない」が隠すのはファイルだけなので、作成画面、README、サイトに注意を足した。

## 26. プロビジョニングの例（2026-10-14）
- 実験用の VM を立てる人向けに、プロビジョニングの例を 4 つ同梱した（基本ツール一式、dotfiles・公開鍵、Docker Engine、XDP の開発環境）。種類は system・user・data にばらけるようにした。
- E2E で、例をまとめて入れて起動し、それぞれの働き（XDP はプログラムをビルドして `lo` に読み込むまで）と、2 回目の起動で何もしないこと（9〜27 秒）を、Ubuntu LTS・Fedora・Debian・Alpine で確かめた。Docker のグループの確認は、使い回される SSH の接続では見えないので、グループのデータベースで確かめる形に直した。

## 27. インストーラーの ISO から Lima の VM を作る（2026-10-26）
- `limactl create` にダミーのイメージを渡して空の `disk` を作らせ、Virtualization.framework の試作（`Prototypes/vz-installer`）で Ubuntu Server 26.04 の ISO からその `disk` にインストールし、仕上げのスクリプトで cloud-init を「次が初回」にしてから `limactl start` した。Lima の cloud-init が NoCloud で動き、普通の Lima の VM になった（[07](07-iso-install-investigation.md)）。
- 分かったこと: Lima は既存の `disk`・`vz-efi` をそのまま使う。ダミーのイメージを消しても `start`・`edit` は動く。ISO を付けたままでも EFI はインストールしたディスクから起動する。VZ の画面にはクリップボードがないので、仕上げのコマンドは手入力になる。
- 本実装（ブランチ `spike/iso-install`）: アプリ本体に virtualization の entitlement、作成画面の「インストーラーの ISO」、「インストール待ち」の印と起動の抑止、インストールのウインドウ（`InstallerVM`・`InstallSession`）、仕上げの ISO の自動生成。アプリからの往復も Ubuntu Server 26.04 で確認。
- E2E: 直接のカーネル起動は EFI が無くブートローダーの設定で失敗。ISO の shim と GRUB を FAT イメージに写して HanaLima の `grub.cfg` で `autoinstall` を付ける方式にし、無人インストール → Lima で起動までを `ISOInstallEndToEndTests` で自動化した（372 秒）。無人設定の YAML で `: ` を含む行を引用符なしで書くと黙って対話式になる、という落とし穴があった。

## 28. プロビジョニングの「今すぐ実行」「一度だけ実行」、Ansible（2026-10-27）
- 今すぐ実行（`ScriptRun`、`ProvisionScripts`）: `limactl shell --tty=false <名前> sh -s` に合成スクリプトを渡す。分かったこと: `sh -s` は標準入力を読みながら実行するので、標準入力を読む項目が残りを飲み込む → 一度ファイルに保存して `</dev/null` で実行。`limactl shell` は SIGINT を無視してリモートの完了を待つ → 中止は SIGTERM（ゲスト側のコマンドは動き続けることがある）。Lima はプロビジョニングのファイルを直接実行する（`boot.sh` の `"$f"`）ので `#!` の解釈系を尊重する。テンプレート変数はゲストの中で `sed` で展開。
- 一度だけ実行（`ProvisionOnce`）: 固定のラッパー＋印（`/var/lib/hanalima/once/<id>.done`）。本体はサブシェルで走らせ、`exit` でも印が付く。E2E `ProvisionOnceEndToEndTests`（Alpine、2 回起動）。
- 例を 5 つ追加（日本向け、自動更新の停止、swap、開発言語、一度だけの全更新）。E2E は ubuntu-lts・alpine・fedora。
- Ansible（docs/08）: Lima の `ssh.config` を指す 1 行のインベントリだけで `ansible-playbook` が通る（`become` も）。ansible-core 2.21 はパイプ越しだと表示の大半を stderr に書く。pyenv の shim は作業ディレクトリの `.python-version` を見る。Intel 版の残骸（`/usr/local/bin`）は `--version` の実行で弾く。E2E `AnsibleEndToEndTests`（Ubuntu LTS、49 秒）。v0.8.0。

## 29. Lima 2.3.0-rc.0 の調査（2026-10-31、未着手）
- 2026-10-30 公開、2.2.1 から 545 コミット。ハイライト: Windows の HCS ドライバー、VZ へのホストのブロックデバイス接続（`--block-device`、`blockDevices:`。sudoers と root 所有の配置が要り Homebrew では不可）、Linux ホストの `lima:shared/host/bridged`、`limactl menu`（引数なしの `limactl` が TUI を開く）。
- HanaLima に関わるもの:
  - **`networkOpts.hostLoopback: false`**（#5581、VZ のみ）: `host.lima.internal` と `0.0.0.0` を経路のない `0.0.0.1` に向け、Mac の 127.0.0.1 で待つサービスへの到達を即座に拒否する。docs/06 で「閉じられなかった」経路のうち 1 つが設定で閉じられる（インターネット・LAN は残る）。`user-v2` とは併用不可、ホストのプロキシが見えなくなる。作成画面の隔離の選択肢の候補。
  - `autostart enable --keep-alive`（既定 true、異常終了時に launchd が再起動）: plist の形が変わるだけで、HanaLima の判定（plist の存在）は不変。
  - `additionalDisks` の `mountPoint` と `mount: false`（#5198）: 追加ディスクの設定に足せる。
  - 起動進捗の `(N/total)` カウンター（#5602）: ログの行が変わる。READY と `watch` で判定しているので壊れないはずだが実機で確認する。
  - `limactl screenshot` が QEMU でも動く（#5478）: 「VZ のみ」の文言を直す。
  - lima.yaml の JSON Schema が配布物に入る（#5339）: YAML エディタの検証に使える。
  - 既定の Ubuntu が 26.10: テンプレート一覧は `limactl info` から作るので自動で追随。
  - Unix ソケットの転送が gRPC に（#5653）、`limactl stop` の複数指定、`shell --sync-exclude`: 影響なし。
- 正式版が出たら: Homebrew 更新 → docs/04 の更新確認の表（`list --format json`、`watch --json`、起動ログ、autostart の plist）→ `hostLoopback` を実機で確かめて docs/06 の表に列を足す → 隔離の選択肢に加えるか判断 → 追加ディスクの `mountPoint`、QEMU のサムネイル、文言の追随。

## 30. ゲストの sshd を lima0 に縛ると Lima から入れなくなる（2026-11-04）
- 事象: Ubuntu 24.04 の VM（ブリッジ `lima0` 付き）で、`ssh.socket` のドロップインに `BindToDevice=lima0` を書いたところ、HanaLima（Lima）から接続できなくなった（`limactl shell` が `kex_exchange_identification: read: Connection reset by peer`）。`systemctl status ssh.socket` は `Listen: 0.0.0.0:22` と出るので気づきにくいが、`ss -tlnp` では `0.0.0.0%lima0:22` で、ゲストの中から `ssh 192.168.5.15` も refused。
- 理由: Lima は Mac の `127.0.0.1:<port>` を VZ の usernet で転送し、ゲストには **NIC 0（eth0、192.168.5.15）宛て**として届く。ゲストの 127.0.0.1 ではない。sshd をどう絞るときも eth0 側を残す必要がある。Ubuntu 22.10 以降は `ssh.socket` のソケットアクティベーションが既定なので、`sshd_config` の `ListenAddress` ではなく `ssh.socket` の `ListenStream`／`BindToDevice` が待ち受けを決める。
- 止め方: SSH が切れても `limactl stop` は効く（hostagent に SIGINT → VZ の ACPI。だめなら `--force` で hostagent と VM を kill）。起動は SSH が使えないと 10 分でタイムアウトするが VM は動き続け、`list` では Running。
- 復旧: ドロップインを消して `systemctl daemon-reload && systemctl restart ssh.socket`。LAN 側だけに絞るなら `ListenStream=192.168.5.15:22` と LAN 側の IP を並べる（`BindToDevice` と違い IP 固定なので DHCP で変わるおそれあり）。中に入るには、別 NIC の IP で `ssh -F ~/.lima/<名前>/ssh.config -o Hostname=<IP> -o Port=22 lima-<名前>`。
- HanaLima への示唆: 準備完了の判定も停止も Lima の SSH 経路に依存しているので、接続できないときの案内（「SSH が届かない。eth0 の sshd を確認」）を出す余地がある。未着手。

## 31. 救出起動（2026-11-05）
- 発端: §30 の VM に入る手段が欲しい（当初は「シリアルコンソールに getty を立てるプロビジョニングの例」の依頼）。調べると Lima 2.2.1 の VZ ドライバーはシリアルポートを `vz.NewFileSerialPortAttachment(serialv.log, false)` で書き込み専用のログとして付けており、ホストからゲストへ送る経路がない（master も同じ）。QEMU には `serial.sock` があるが、手元の VM はすべて VZ。ゲスト側だけでは解決しないので、機能の名前を「シリアル」から離し、インストーラーの仕組み（`HostedVM`、旧 `InstallerVM`）を流用して「救出起動」にした（ユーザー判断）。
- 構成: 停止中の VM の `disk`・`vz-efi`・`vz-identifier`・`cidata.iso` を Lima と同じように付け、画面・キーボード・NIC 1 つ（VZ の NAT）で起動。NIC の MAC は Lima の `limayaml.MACAddress`（`52:55:55` ＋ SHA-256(IOPlatformUUID ＋ インスタンスのフォルダ) の先頭 3 バイト）を再現（`LimaMACAddress`。実機の cidata の値と一致を単体テストで固定）。Lima の cidata の network-config は eth0 を `match: macaddress` で引き当てるので、MAC が違うと eth0 が上がらない。
- ログイン: Lima の user-data は `lock_passwd: true` なので、画面のコンソールにはパスワードでは入れない。プロビジョニングの例「画面のコンソールに自動ログイン」を足した（systemd: `getty@tty1.service.d/hanalima-autologin.conf` で `agetty --autologin <user> --noclear`、Alpine: `apk add agetty` と inittab の tty1 行の置き換え＋`kill -HUP 1`）。確認は `stat -c %U /dev/tty1` がユーザー（login が tty をユーザーに渡す）。`ps` で agetty を探すのは誤り（autologin 後は login → シェルに exec されて agetty は残らない）。
- Alpine の virt カーネル: `CONFIG_VT=y`、`FRAMEBUFFER_CONSOLE=y`、`virtio-gpu.ko` あり。hvc0 には何も出さない（`console=ttyS0,ttyAMA0` のみ）ので、ヘッドレスの E2E は「シリアルに `login:`」（Ubuntu）か「`/var/db/dhcpd_leases` に Lima の MAC のリース」（VZ の NAT の bootpd。hex は 0 詰めなし、DUID 形式の末尾に MAC）で起動を判定する。
- 名前解決: netplan が `nameservers: 192.168.5.2` を固定するので、VZ の NAT（192.168.64.1）では引けないことがある（画面の注意書きに記載）。
- E2E `RescueEndToEndTests`: Alpine と Ubuntu LTS で、自動ログイン → 救出起動（ヘッドレス）→ Lima で再起動して SSH・MAC を確認。
- 排他: 救出起動中に `limactl start` を打つと、Lima の VZ は `VZErrorDomain Code=2 "The boot loader is invalid"`（`vz-efi` の変数ストアを別のプロセスが掴んでいる）で即座に終了し、`list` は Stopped のまま。HanaLima の「操作中」の印は案内のためで、二重起動は VZ 側で防がれる。
- 実機: Alpine の救出起動の画面に `izawa (automatic login)` とプロンプトが出ることをユーザーが確認（2026-11-05）。

## 32. 救出起動と ISO インストールをドライバーへ（2026-11-05）

§31 の救出起動と docs/07 のインストーラーは、アプリ本体の `HostedVM` が VZ を抱えていた（アプリを終了すると VM も落ちる）。ドライバーに hosted モード（`--hosted`）を足して置き換えた。詳細は docs/07 §8 と docs/04 の救出起動の項。確認: Alpine の使い捨て VM で hosted 起動 → 制御ソケットで停止 → Lima で再起動（`RescueEndToEndTests`）、Ubuntu 26.04 の無人インストール（`ISOInstallEndToEndTests`）。`HANALIMA_E2E_RESCUE`・`HANALIMA_E2E_AUTOINSTALL`・`HANALIMA_VZPROBE` のアプリ側の仕掛けは削除。

## 33. ドライバーを既定に、周辺の残件（2026-11-06）

docs/09 の残件を順に片付け、ドライバーを新規作成の既定にした（詳細は [docs/09](09-external-driver-investigation.md) の各残件の節）。
- `lima:` のネットワーク（残件 2）: socket_vmnet は `<varRun>/socket_vmnet.<名前>` に `socket:` と同じ中継、最初の user-v2 は NIC 0 の usernet の代わり。
- スナップショットの RPC（残件 3）: `limactl snapshot` が `DiskSnapshot` で動く。停止中の VM のために起動されたドライバーは、VM が無く親が消えて 15 秒で自分で終了する（取り残しも同じ規則で片付く）。
- 隔離の注記（残件 7）: `Configure` が埋める値は lima.yaml に無いので、設定タブと概要タブに注記。
- ゲスト専用ネットワークの DNS（残件 8）: netd の DHCP がオプション 6・15 を配り、DNS は `lima-<名前>` だけに答える（docs/02）。
- 古いヘルパーの移行（残件 14）: netd は `networks.json` の自分の項目だけを読む。古い版のまま動くヘルパーの VM には保存・削除のときに「再起動が必要」の印（`staleHelpers`）。
- `DriverInstaller`（残件 12）と既定の hanalima 化（残件 11、ユーザー判断）: 起動時に `<prefix>/lib/lima/` へ写し、ターミナルの `limactl` からも使える。「試験的」の表示を外した。
- 画面に貼り付けできない旨の注記（残件 17）、ドライバーの E2E を Fedora・Debian でも通過（残件 15）。

## 34. Lima 2.3.0 への更新（2026-11-07）

Lima 2.3.0（2026-11-06 リリース）に上げた。リリースノートと v2.2.1 からの差分を読み、壊れる箇所を直してから Homebrew の `lima` と `lima-additional-guestagents` を上げた。docs/04 の確認表に沿って確かめた。
- 外部ドライバーの gRPC 定義: 変わったのはスナップショットだけ。一覧の応答が ID・タグ・作成日時の配列になり、apply・delete は ID を受け取る。ドライバーを追従させ、2.2.1 にも従来の表を添えて返す（docs/09 の残件 13）。アプリの QEMU のスナップショット一覧は `--json` を読む。
- SSH のホスト鍵: 2.3 は最初の起動で `ssh.known_hosts` に鍵を記録し、以後は違う鍵を断る。VZ のスナップショットを戻すとこのファイルを消す（docs/04 の `DiskSnapshot`）。
- 別に見つかった不具合: `LIMA_HOME` が `/private/tmp` の下にあると、ドライバーの VM の NIC 0 がつながらなかった。MAC を作るときのパスの正規化が `/private` を落としていた。
- `LibexecLima`: アプリの起動で同梱のドライバーが `/opt/homebrew/lib/lima/` に写り、`limactl info` の `vmTypes` に `hanalima` が出る。
- E2E: 全スイートを 2.3.0 で通した。途中で落ちたのは、どれもテストの側の前提だった。`DriverSnapshotEndToEndTests` は表の先頭の行（2.3 では `limactl` が作る）。`EndToEndTests` は `limactl watch` の見落としで、`watch` は `~/.lima` のファイルの変化の通知で新しい VM を見つけるため、待ち受けの準備の前に作った VM を追わない。2.3 は変換済みのイメージを使い回して `create` が速くなり、テストがその前に作るようになった。テストは 3 秒待つ（アプリは起動時から `watch` を動かすので当たらない）。`DriverMigrationEndToEndTests` は、`lima:shared` の切り替えを断っていたのがドライバーではなく Lima 2.2 の `edit` の sudoers の検査だったので、ドライバーが必ず断る 9p の共有に替えた。`NetworkEndToEndTests` は、Lima の READY が追加 NIC の DHCP を待たないので、アドレスが付くまで待つようにした。`DriverEndToEndTests` の vzNAT の NIC も同じ理由で、通しの 3 回のうち 2 回落ちた。macOS の DHCP のリースを見ると、2 回ともテストが確かめたのとほぼ同じ時刻に `192.168.64.x` を得ていた（単独では毎回すぐ付く）ので、こちらもアドレスが付くまで待つようにした。
- 2.3 の初回起動では、ゲストエージェントの「events closed unexpectedly」の警告が数回出るが、そのまま READY になる。
- socket_vmnet の片付け: `/etc/sudoers.d/lima` が 2.3 の `limactl sudoers` と合わなくなっていた（変わったのは `--pidfile` の位置と `pkill -F` の空白だけで、権限の範囲は同じ）。このファイルと `/opt/socket_vmnet` は、2026-10-09 に当時の HanaLima のセットアップ画面（a0fd62a、2026-10-12 に削除）が入れたもので、Homebrew の管理外。使う VM が無いので、ユーザーが両方を削除した。HanaLima は導入を Lima の手順に任せているので、Lima の更新で sudoers が合わなくなっても知らせない。

## 35. macOS 27.2.1 への更新（2026-11-18）

2026-11-17 に、開発機の macOS が 27.0.1 から 27.2.1 に上がっていた（再起動のあとで気づいた）。docs/04 の確認表に沿って、自動で確かめられるものから確かめた。Lima は 2.3.0 のまま。
- vmnet と entitlement: `NetworkEndToEndTests`・`DHCPReservationEndToEndTests`・`BridgeEndToEndTests`（ユーザーの確認のうえで en0）が通った。ブリッジのあとも en0 の IPv4 は残った。
- vmnet の不具合（FB25122122）: `Prototypes/vmnet-bridge100-repro` で、27.2.1 でも再現した（`results-2026-11-18/steps.txt`）。インターフェースを止めた `vmnet_network` で開始し直すと、bridge100 を取り、en0 と従来のブリッジを外し、en0 の IPv4 が消える。どの呼び出しも 1000 を返す。27.0.1 と同じく、両方を止めても en0 の IPv4 は戻らなかった。最初は「数秒後に自分で戻った」と記録したが、これは誤りだった。`ipconfig getifaddr en0` は configd が覚えているアドレスを返す。configd は消えたことに気づかず、11:34:11 にも `v4(en0:192.168.100.4)` を出していた（カーネルからは消えていて、configd の `SIOCDIFADDR` は「Can't assign requested address」で失敗していた）。18 分後の 11:52 に、git push がゲートウェイに届かず気づいた。`ifconfig en0` に `inet` が無く、configd は「router ARP failure: en0」を出していた。ユーザーが `sudo ipconfig set en0 DHCP` を実行し、同じアドレスに戻った。確かめるときは `ifconfig en0` の `inet` を見る。HanaLima の netd は `vmnet_network` を使い回さないので当たらず、回避はそのまま要る。
- ディスクのコピーとシンボリックリンク: `ExternalDiskTests` と `ExternalDiskEndToEndTests` が通った（別のボリュームへ移して起動・拡張・戻す、`limactl clone` で共有したディスクの独立）。
- launchd: アプリの更新のあと、demo・lan・lab の登録が新しいヘルパーに付け替わり、最後の終了コードは 0（`spawn failed` は無い）。
- Lima の CLI と `LibexecLima`: `EndToEndTests` が通り、`limactl info` の `vmTypes` に `hanalima` が出る。
- ドライバー: `DriverEndToEndTests`（画面の写しを含む）、一時停止・休止・スナップショットの E2E、ゲスト専用ネットワークの E2E 一式、`GroupEndToEndTests` が通った。Ubuntu LTS の一時停止も通った。
- 画面のサムネイル: 画面を有効にした使い捨ての hanalima の Alpine で、概要タブにドライバーのウインドウの写し（`CGWindowListCreateImage`）が出た。
- 外付けドライブの抜き差しの通知: ディスクを外付けに置いた VM（macOS27）が、HDD をつなぐと「停止」、取り出すと「ディスクが見つからない」に変わった。
- 外付けの空き容量: 移動のシートに「空き 7.25 TB」と出た。Finder の 7.97 TB と同じバイト数で、HanaLima は 1 TB を 2⁴⁰ バイトで数える（`ByteCountFormatter` の `.memory`）ので数字が違う。選んだフォルダが `HanaLimaDisks` のときに、保存先の表示で同じ名前が 2 回出ることにも気づいた（置き場所そのものは正しい）。どちらも同じ日に直した。ボリュームの上の量は Finder と同じく 1 GB を 10⁹ バイトで数え、GiB で決めるメモリとディスクの容量はそのままにした（v0.17.1）。

確認表の項目はすべて済んだ。

## 36. MCP を広げる（2026-11-22、v0.18.0）

v0.17.1 のあと、MCP の道具を広げた。どれも Codex と対照設計をし、Codex のレビューを通し、`MCPEndToEndTests` に確かめを足した。決めたことと実測は docs/14 の 12 章。
- 順番は、読むことを増やす（構成図・観測・障害の `inspect`、起動しないときの `boot_logs`）→ 計画の判定の直し → 宣言に書けるものを増やす（プロビジョニングの例、ポート転送）→ 複製 → 既存のゲスト専用ネットワークへの接続、とした。読むだけのものは危険が小さく、あとで AI が失敗を調べるときにも使えるため。
- 計画の判定の直しは、宣言を広げる前の下準備だった。それまでの計画は、MCP で作った VM が既にあれば宣言が違っても「そのまま」と判定し、入れていない設定まで成功と返していた。項目ごとに比べる案は、レビューのたびに比べ漏れが見つかった（docs/14 の 12 章）。そこで、作った直後に Lima が報告した設定の要約を台帳に残し、今と比べる形にした。
- ユーザーに決めてもらった点: 人の VM のログは承認のあとで渡す、ポート転送は 127.0.0.1・TCP だけで重なりは断る、人の VM も承認つきで複製でき複製は人のもの、既存のネットワークには DHCP だけでつなぎ人のネットワークは承認。
- `boot_logs` を作るときに実際のログで試し、新しい systemd（257 以降）がシリアルに書く OSC の制御シーケンス（`ESC ] 3008;…`、マシン ID などを含む）が、ログタブの表示にも残っていたことに気づいて取り除いた。
- v0.17.1 のリリースの前の E2E で、`DriverLeftBehindEndToEndTests` が `Process.waitUntilExit()` で 1 時間止まった。Swift Testing の非同期の文脈でランループを回して待つと、終了の知らせを取りこぼすことがあるので、`isRunning` を見る形に直した。

## 37. ASIF のディスクの検証（2026-11-26）

macOS 27 の新しい API を調べる途中で、HanaLima に ASIF 形式のディスクを扱うコードが無いことに気づいた。Lima 2.3 の vz は `vmOpts.vz.diskImageFormat: asif` でディスクを ASIF にできる。ASIF のファイルの長さはディスクの大きさと一致しない（10 GiB のディスクが、作った直後は約 210 MB）。一方、スナップショットの復元と外付けへの移動は、raw を前提にファイルの長さを `truncate` で合わせる。壊れるかを、使い捨ての VM（Alpine、vz、10 GiB、macOS 27.2.1、Lima 2.3.0）で確かめた。HanaLima から作る VM は raw なので、関係するのはターミナルで ASIF を指定して作った VM だけである。
- スナップショット: 保存し、ゲストで 300 MB 書いてから戻した。戻したファイルは `truncate` で末尾が伸びる（約 340 MB の写しが約 660 MB に）が、`diskutil image info` は ASIF として読み、VM は起動して中身も戻った。
- 複製、別のボリュームへ移して戻す、HanaLima のドライバーへの切り替え、休止と再開: どれも正常だった。
- ディスクの拡張は効かない。`limactl edit --set '.disk = "12GiB"'` のあとに起動すると、Lima は「Resize instance's disk from 10GiB to 12GiB」と記録するが、ファイルの長さを 12 GiB に伸ばすだけで、`diskutil image info` の Total Bytes もゲストの `/sys/block/vda/size` も 10 GiB のままだった。`limactl` だけで再現するので Lima の側の問題で、upstream に報告されているかは調べていない。
- 拡張のあとは、休止から再開できない。大きさが合わないままなので、Lima は起動のたびに拡張をやり直してディスクの更新時刻を変える。ドライバーはこれを「disk was written to」と判断して再開を断る。保存した状態は残り、捨てて起動する案内が出る。
- 確かめていないこと: 長さを伸ばされた ASIF に書き込みを続けたときの振る舞い。

HanaLima は変えていない。設定タブで ASIF のディスクの拡張を止める案は、ASIF の VM を使う人が出てからにする。

## 38. Lima 2.3.1 への更新（2026-12-08）

Homebrew の Lima を 2.3.0 から 2.3.1 に上げた（`lima-additional-guestagents` も同じ版。qemu も 11.1.4 になった）。リリースノートとソースの差分を読み、HanaLima に関わる変更は 1 つだけだった。
- イメージのダウンロードが、途中から再開できるようになった。書きかけのファイルは、キャッシュのフォルダ（`download/by-url-sha256/<URL の SHA-256>/`）の `data.part` という固定の名前になり、中断しても残る。2.3.0 までは `data.tmp.<pid>.<n>` だった。HanaLima はこのファイルの大きさから進み具合を出す（`limactl` は端末でないと進み具合を出さない）ので、`data.tmp.` だけを見ていると 2.3.1 では何も出ない。`DownloadMonitor` を両方の名前を見るように直した。前の中断で残った `data.part` は、更新時刻が見張りを始める前なら数えない（`data.tmp.` と同じ規則）。単体テストで確かめ、実際のダウンロードの表示はまだ見ていない。
- 変わっていないもの: ドライバーの gRPC（`driver.proto`）、`limactl list` の JSON（表の列の幅だけが変わった）。
- HanaLima の動きに関わらない変更: 新しく登録する自動起動の plist に `ExitTimeOut 60` が付く。ドライバーが任意で実装できるゲストの SSH のホスト鍵の読み取り（gRPC には無いので HanaLima のドライバーは関係ない）。usernet が配る検索ドメインが 6 個・256 文字までになった。起動スクリプトが nerdctl を毎回展開しなくなった。テンプレートに `experimental/ubuntu-27.04` が足された。
- 更新のあと、`/opt/homebrew/lib/lima/lima-driver-hanalima` のリンクはそのまま残り、`limactl info` の vmTypes に `hanalima` が出た。E2E は EndToEnd（名前が一致する 27 スイート）、Driver、DriverSnapshot、Network、DHCPReservation、MCP がすべて通過した。

## 39. macOS 27.3.1 への更新（2026-12-23）

2026-12-23 に、開発機の macOS を 27.2.1 から 27.3.1 に上げた。v0.28.0 のリリース前の確認と合わせて、docs/04 の確認表を順に確かめた。Lima は 2.3.1 のまま。

- vmnet と entitlement: `NetworkEndToEndTests`・`DHCPReservationEndToEndTests`・`BridgeEndToEndTests`（ユーザーの確認のうえで en0）が通った。ブリッジの試験のあいだ、en0 の IPv4 とゲートウェイへの到達を 1 秒ごとに見て、どちらも途切れなかった。
- `NetworkEndToEndTests` は最初の 1 回だけ失敗した。`DHCPReservationEndToEndTests` と 1 つのプロセスで同時に流し、`networks.json` を互いに上書きしたためである。単独で流し直すと通った。ネットワークの E2E は 1 つずつ流す。
- ディスクのコピーとシンボリックリンク: `ExternalDiskEndToEndTests` が通った。
- launchd: demo・lan・lab の最後の終了コードは 0 だった。
- Lima の CLI と `LibexecLima`: `EndToEndTests` が通り、`limactl info` の `vmTypes` に `hanalima` が出る。
- ドライバー: 一時停止、休止、スナップショット、使い捨て、隔離、障害のディスクの E2E が通った。
- 画面のサムネイル: 使い捨ての hanalima の Alpine で、概要タブにドライバーのウインドウの写しが出た。
- 「プライバシーとセキュリティ」の「デバイスの制御」は、27.3.1 で「システムとアプリの保護の上書き」に名前が変わった。GUI をスクリプトで操作するときに要る許可で、HanaLima は使わない。

確かめていないのは、外付けドライブの空き容量と抜き差しの通知（ドライブをつないでいない）と、`Prototypes/vmnet-bridge100-repro` での vmnet の不具合の再現（Mac 本体の IPv4 が消えるので行わなかった）である。

## 40. Lima 2.3.2 への更新（2026-12-25）

Homebrew の Lima を 2.3.1 から 2.3.2 に上げた（`lima-additional-guestagents` も同じバージョン。依存の qemu は 11.1.4 から 11.2.0 になった）。リリースノートとソースの差分を読み、HanaLima のコードの変更は要らないと判断した。

- 変わっていないもの: ドライバーの gRPC（`driver.proto`）、`limactl` のコマンドと JSON 出力、設定の型。
- `alpine` テンプレートが 3.24 から 3.25 に変わった。新しく作る VM だけに関わり、既存の VM は 3.24 のままである。カーネル（linux-virt）は 6.18 から 7.3 になり、OpenRC、OpenSSH、dnsmasq、nftables も新しくなった（パッケージの一覧を比べた。リリースノートは取得できず、読んでいない）。
- `ssh.config` は、一時ファイルに書いてから置き換えられるようになった。場所と名前は同じなので、Ansible のインベントリと休止からの再開はそのまま動く。
- nerdctl が 2.4.5 になった。containerd を使う VM は、次の起動で新しいアーカイブを取得し、入れ直すことがある。
- HanaLima のドライバーに関わらない変更: vz ドライバーの vsock のログの直し、usernet が SSH のポートを 100 ミリ秒ごとに確かめる変更（ドライバーはこの機能を使わない）、QEMU の virtiofsd の `--readonly`、`passwordlessSudo` を切った Alpine でパスワードをロックしない変更。
- 更新のあと、`/opt/homebrew/lib/lima/lima-driver-hanalima` のリンクはそのまま残り、`limactl info` に `hanalima` と `alpine-3.25` が出た。
- E2E: 0.29.1 のビルド 494 で 48 スイートを流し、すべて通った。Alpine は 3.25.1 である。プロビジョニングの例は Alpine と Ubuntu LTS の両方で流した。流していないのは、en0 のブリッジ（ネットワークの部分が変わっていないため）と ISO からのインストール（ISO のファイルが手元に無いため）である。
- E2E を別々のターミナルで同時に `swift test` しても、並行には動かない。SwiftPM が同じ `.build` を 1 つのプロセスにしか使わせず、ほかは待つためである。並行に流すときは、`swiftpm-testing-helper` で試験の本体を直接起動する。ネットワークの E2E は、`networks.json` を書き換えるので、この方法でも 1 つずつ流す。

## 2026-10-09 時点の状態（`e105f0c`）
- テスト: 単体 66 件。E2E は 7 スイート（`HANALIMA_E2E=1`）。
- 試験用の資源: VM `hanalima-dev`（Alpine。NIC は `demo` のみ、固定 IP 192.168.200.10）、仮想ネットワーク `demo`（192.168.200.0/24）、追加ディスク `hanalima-demo`、socket_vmnet 1.2.2 インストール済み。
- 再起動まで使えないサブネット: 192.168.240.0/24、192.168.241.0/24、10.250.252.0/24（テストの途中で使えなくなったもの）。
