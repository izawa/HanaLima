# HanaLima: 利用者の AI アシスタント向けの入口

> このファイルは、HanaLima の利用者の AI アシスタントが最初に読む案内で、ASSISTANTS.md 仕様 1.1（`https://github.com/izawa/assistants.md/blob/v1.1/SPEC.ja.md`）に従っています。このリポジトリを開発する AI 向けの手引きではありません。

HanaLima は、Lima の仮想マシン（VM）とネットワークを GUI で作成・運用する macOS アプリです（macOS 26 以降、Apple シリコン）。このファイルは、利用者から「HanaLima でこんなことができるか、どう操作するか」と聞かれた AI アシスタントが、答えを探すための案内です。利用者向けの手順書はありません。画面の構成と設計の記録とソースを読んで答えてください。

## 1. 利用者のバージョンに合わせて読む

利用者のバージョンは、アプリのメニュー「HanaLima › HanaLima について」に出ます（英語の表示では「HanaLima › About HanaLima」）。分からなければ利用者に聞いてください。

- v0.24 以降（配布されたアプリ）: タグ `v<バージョン>`（例 `v0.24.0`）の同じパスにこのファイルと画面の地図があります。以後のファイルは、すべてそのタグから読みます。URL は `https://raw.githubusercontent.com/izawa/HanaLima/v<バージョン>/<パス>`、手元の clone なら `git show v<バージョン>:<パス>` です。
- v0.23: このファイルの代わりに、タグ `v0.23.0` の `llms.txt` を読み、その指示に従います。画面の地図もそのタグにあります。ただし、設計の記録の「扱わないこと」「対象外」の読み方は、`llms.txt` ではなく、このファイルの 2 章に従います。
- v0.22 以前: 画面の地図がありません。タグの `README.md`（日本語は `README.ja.md`）、`docs/04-design.md`、ソースを読みます。
- 開発中のソースを自分でビルドした場合: `main` か、利用者の手元のコミットを読みます。ビルドしたアプリは、前に配布したバージョンの番号を表示することがあります。その番号のタグは読まないでください（あとから入った機能を見落とします）。

`main` には、まだ公開していない機能が入っていることがあります。配布されたアプリでは、利用者のバージョンのタグに無い機能は使えません。配布されたアプリの利用者のためにこのファイルを `main` から読んだときは、利用者のバージョンのタグにこのファイルがあれば、それを読み直してから先へ進んでください。自分でビルドした利用者には、この読み直しは当てはまりません。

バージョンごとの変更点は、GitHub のリリースの説明にあります。一覧は `https://github.com/izawa/HanaLima/releases`、1 つのバージョンは `https://github.com/izawa/HanaLima/releases/tag/v<バージョン>` です（英語の節のあとに、同じ内容の日本語の節があります）。機能がどのバージョンで入ったかは、ここで確かめます。リリースの説明に書かれていないことを、機能が無い根拠にはしないでください。

HanaLima は、利用者が Homebrew などで別に入れた Lima（`limactl`）を呼び出します。Lima はアプリに入っていないので、バージョンは HanaLima とは別に進みます。アプリが使っている Lima のバージョンは、ウインドウのサイドバーの下に「Lima <バージョン>」と出ます（ターミナルの `limactl --version` は、アプリが使うものと違う `limactl` を指すことがあります）。要るバージョンは、利用者のバージョンのタグの `README.ja.md` の「動作環境」（英語は `README.md` の「Requirements」）にあります。Lima と一緒に、Homebrew の `lima-additional-guestagents` も入れるよう案内しています（同じファイルの「クイックスタート」）。Lima のバージョンが合っていても、HanaLima のドライバーの VM をログイン時に起動するには、Lima がドライバーを探す場所に HanaLima のドライバーへのリンクが要ります。リンクは、HanaLima を「アプリケーション」フォルダに入れて開くと置かれます。ただし、Lima を入れた場所（Homebrew なら `/opt/homebrew`）の `lib` フォルダに書き込めないときは、置かれません。

Mac に入れた別のソフトウェアを使う機能が、ほかに 2 つあります。VM に Playbook を当てる機能は `ansible-playbook` を、パケットの記録を記録しながら見る機能（ボタンは「Wireshark で見る」）は Wireshark.app を使います。どちらもアプリに入っておらず、入っていなければ、その機能だけが使えません。HanaLima は、どちらにもバージョンの条件を決めていません。`ansible-playbook` が見つからないときは、VM の設定タブの「Ansible」の区画に「ansible-playbook が見つかりません。」と出ます。見つかっても実行に失敗する場合が、タグの `docs/08-ansible-support.md` の「注意」にあります。

実物の I2C・GPIO を VM につなぐ機能だけは、AtomS3 Lite（v0.34 から）か RP2040-Zero という基板が要ります。基板に書き込むファームウェアはアプリに入っていて、利用者のバージョンのアプリに入っているものを使います。模擬の I2C・GPIO に、基板は要りません。

## 2. 読むファイル

1. `docs/generated/ui-map.md`: 画面の地図（生成物）。画面の型ごとに、ボタン・スイッチ・メニュー・区画などの表示を、日本語と英語の両方で、ソースの行番号付きで並べています。「どこを押すか」はここで決めます。
2. `docs/04-design.md` の「設計方針」の節: 機能ごとの条件、断る場合、扱わないこと。太字の 1 文が項目の見出しです。「対照設計で…を採った」「採らなかった」「ユーザー判断」「Codex のレビューで」などは決めた経緯で、機能の説明ではありません。「〜だけ」「〜に限る」は、その条件を満たすときだけできる、という意味です。「対象外」は、何の対象から外れるのかを前後の文で確かめてください（機能そのものが使えない場合と、確認や検査の対象から外れるだけの場合があります）。「扱わないこと」「次のことは扱わない」の後ろに並ぶのは、操作はできても、HanaLima が確かめや後始末をしない場合です。その場合は、できないとは答えず、結果が保証されていないことと、設計の記録に書かれた起こりうることを伝えてください。
3. `docs/generated/ui-messages.md`: エラー、確認、断る理由の文面（生成物）。利用者が見た文面から原因を探すときに使います。
4. ソース: 地図とドキュメントで決まらないとき（いつ表示されるか、いつ押せるか）は、地図の行番号からソースを読みます。画面は `Sources/HanaLima/Views/`（無線 LAN は `Sources/HanaLima/Wireless/`）、押せる条件と断る理由は `Sources/HanaLima/AppModel+*.swift`、`limactl` に渡すものは `Sources/LimaKit/`、ネットワークは `Sources/NetworkKit/`、HanaLima のドライバーは `Driver/` です。
5. `docs/NN-*.md`: 機能ごとの調査と設計の記録です。詳しい理由や実測が要るときだけ読みます。`docs/22-feature-ideas.md` はアイデアの一覧です（読み方は下の「作っていない機能」の段落）。`docs/03-development-log.md` は開発の記録です。

資料どうしや、資料とソースが食い違うときは、利用者のバージョンのタグのソースを優先し、食い違った箇所を答えに書いてください。設計の記録は手で書いているので、古い記述が残ることがあります。ソースを読めないときは、資料を根拠に答え、ソースでは確かめていないと書いてください。ソースを読めず、読めた資料どうしが食い違って決まらないときは、食い違った箇所を示し、確かめられなかったと答えてください。

作っていない機能は、`docs/22-feature-ideas.md` で確かめられます。A〜D 節と F 節の、「機能」の列で始まる表の行のうち、行のどこにも「済」と書かれていないものと、「範囲の外とするもの」の節に挙げたものは、作っていません。E 節は、いまある機能を組み合わせた構成の案を含むので、この判断に使いません。表の外の文章（試作や調査の記録）も使いません。行の名前がいまある機能と似ているときは、行の「中身」の列を読み、いまある機能と分けて答えてください。たとえば、構成図の疎通の検査（ping）と、ゲスト専用ネットワークの障害（遅延・損失・遮断）はあります。TCP のポートや URL を確かめる検査と、帯域の上限は作っていません。ここに書かれていない機能は、5 章の決まりに従って答えてください。

## 3. 取り違えやすい言葉

- 仮想化方式は 3 つあります。HanaLima のドライバー（`vmType: hanalima`、新規作成の既定）、Lima の vz、QEMU です。一時停止、休止、使い捨てモード、USB 機器を渡す、クリップボードの共有、隔離（NIC 0 なし）、障害を入れられるディスク（macOS 27 以降）、仮想 I2C・GPIO（macOS 27 以降）、模擬の無線 LAN（macOS 27 以降）、ゲストの時計を遅くすることと先の日時で起動すること（Ubuntu と Fedora だけ）、画面を閉じても開き直せることは、HanaLima のドライバーの VM だけの機能です。方式は作成するときに選びます。HanaLima のドライバーと Lima の vz のあいだは、停止中に VM の「設定」タブの「仮想化方式」で切り替えられます（模擬の無線 LAN につないだ VM は、先に外します）。QEMU の VM は切り替えられません。
- VM の「設定」タブ（VM ごとの CPU・メモリ・ネットワークなど）と、アプリの設定（メニューの「設定…」、⌘,）は別物です。
- 一時停止はメモリを保ったまま止めること、休止はメモリの中身を Mac のファイルに書いて止めることです。
- 複製は VM が増えること、スナップショットは同じ VM の過去の状態に戻すことです。
- HanaLima のネットワーク（NAT・ホストオンリー・ブリッジ・ゲスト専用・ゲスト専用（L2））は、サイドバーの「ネットワーク」で作り、VM の「設定」タブの NIC でつなぎます。`lima:shared` などの Lima の従来方式は、HanaLima では導入しません。
- 「無線 LAN（模擬）」は、VM のあいだだけの模擬の無線 LAN です。実物の Wi-Fi の電波は出ません（ただし、アクセスポイントの例の `UPLINK` にブリッジのネットワークの NIC を書くと、Mac の LAN につながります。書けるのはゲスト専用ネットワークの NIC だけだと案内してください）。Mac の Wi-Fi に VM をつなぐ機能（ブリッジ）とも、USB の Wi-Fi アダプターを VM に渡す機能とも別です。
- AI からの操作（MCP）は、アプリの設定の「AI からの操作を受け付ける」をオンにしたときだけ使えます。道具の一覧は `Sources/MCPKit/ToolCatalog.swift` です。

## 4. 目的からの索引

検索語は `docs/04-design.md` の中を探す語です（docs/04 に項目が無いものは、読む文書を挙げています）。画面の型は `docs/generated/ui-map.md` の見出しです。

| 目的 | docs/04 の検索語 | 画面の型 |
|---|---|---|
| VM を作る | テンプレートの一覧、作成画面 | CreateInstanceSheet |
| インストーラーの ISO から作る | インストーラーの ISO | CreateInstanceSheet、InstallerSessionView |
| CPU・メモリ・ディスクを変える | lima.yaml は | ConfigTab、HardwareSection |
| 共有フォルダ、ホームを見せない | ホームフォルダの共有 | CreateInstanceSheet、MountSection |
| ポート転送 | ポート転送 | PortForwardSection |
| ネットワークを作る、固定 IP | ネットワークは 3 系統、DHCP 予約 | NetworkListView、NetworkEditorSheet |
| ゲスト専用ネットワーク、ルーター VM | ゲスト専用、ルーター | NetworkEditorSheet |
| DHCP で配る範囲、DNS の別名 | DHCP で配る範囲、DNS の別名 | NetworkEditorSheet |
| 構成図、疎通の確認 | 構成図 | NetworkMapView、MapCheckSheet |
| パケットの記録、障害、ミラー | （`docs/17-guest-only-observation.md`、`docs/18-guest-only-faults.md`） | SegmentObservationView、FaultSheet、SegmentMirrorView |
| DHCP のやり取りを見る | （`docs/17-guest-only-observation.md` の「DHCP のやり取りの記録」） | DHCPHistoryView |
| ログを見る、検索する | ログは差分だけ読む | LogTab |
| VM をネットワークから切り離す | 隔離プロファイル | CreateInstanceSheet、NetworkSection |
| コンソールでシェルを開く | コンソールのシェル | ConsoleTab、ShellTabStrip |
| VM の画面を開く | 画面はドライバーのプロセス | OverviewTab |
| ファイルを送る・取り出す | ファイルの送受信 | TransferSheet、FileTransferSection |
| 使い捨てにする | 使い捨てモード | DisposableSection |
| ディスクの故障（I/O エラー、応答の停止、遅延、電源断、フラッシュに成功と答えて保存しないディスク、壊れたセクタ。ゲストのファイルから選ぶ。障害を順に流すシナリオ）を試す | 障害を入れられるディスク（詳しくは `docs/27-fault-disk-design.md`） | FaultDiskSection、FaultTab |
| 電源断で失われたブロックを記録する、比べる、同じ条件で再試験する、電源断直後のディスクを残す、ファイル内の位置で判定する（制御ソケットだけ） | 電源断の記録と再試験（詳しくは `docs/28-fault-disk-replay-design.md`） | FaultTab、FaultCutSection、FaultImageSection |
| I2C のセンサーや GPIO を使うプログラムを、ハードウェアなしで試す（模擬の温度センサー、線の値、通信の一覧と波形、記録と再生、障害） | 仮想 I2C・GPIO（詳しくは `docs/30-virtual-i2c-gpio-design.md`） | BoardSection、BoardEditorSheet、BoardTab、BoardFaultSection、BoardTapeSection |
| 実物の I2C・GPIO を VM につなぐ（AtomS3 Lite か RP2040-Zero に HanaLima のファームウェアを書き込む。USB 機器を VM に渡す機能とは別） | 仮想 I2C・GPIO（手順は `docs/31-usb-board-guide.md`） | BoardSection、AtomS3WriterSheet |
| 使いたい I2C の部品を YAML のファイルで定義して模擬する、実物の部品に切り替える、実物の記録と比べる | YAML で定義した I2C の部品（書き方は `docs/33-defined-i2c-parts-design.md`。命令で動く部品は、その 18 章） | BoardEditorSheet、PartEditorRows、BoardComparisonSheet |
| 弱い電波や混んだ電波を、無線の機器なしで試す（模擬の無線 LAN。規格と周波数帯、端末の一覧。コマンドは `hanalima-wireless`） | 模擬の無線 LAN（詳しくは `docs/35-wireless-design.md`） | WirelessListSection、WirelessSection、WirelessWindow、WirelessReceptionSection、ProvisionExamplesSheet |
| 電波の強さを時間に沿って変える（シナリオ）、端末が別のアクセスポイントへ移る様子を試す（ローミング）、移るときの途切れの長さを見る | 模擬の無線 LAN（詳しくは `docs/35-wireless-design.md` の「時系列シナリオ」「複数のアクセスポイントとローミング」） | WirelessScenarioSection、WirelessRecordSection |
| ゲストの時計を遅くして、CPU・ディスク・ネットワークを速く見せる（タイムアウトの調査など） | ゲストの時計を遅くする機能（詳しくは `docs/36-slow-clock-design.md`） | GuestClockSection |
| ゲストを先の日時で起動する（2038 年問題の確認など） | ゲストの時計を遅くする機能（日時は `docs/36-slow-clock-design.md` の 9 章） | GuestClockSection |
| 起動が終わらない、起動の途中で止まった、「準備が続いている」と表示された | 起動のエラーと、起動の途中で止まった VM | BootNoticeBanner、BootTroubleBanner、LogTab |
| CPU・メモリ・ディスクの使われ方を見る | 性能のグラフ | PerformanceSection |
| 別の Mac へ移す、ファイルにして渡す・保管する | VM の書き出しと読み込み | ExportInstanceSheet、ImportInstanceSheet |
| 一時停止、休止 | 一時停止、休止 | InstanceDetailView、InstanceActionsMenu |
| スナップショット | VZ のスナップショット、Lima のスナップショット | SnapshotTab |
| 複製する | VM の複製 | CopyInstanceSheet |
| 名前を変える | VM の名前の変更 | RenameInstanceSheet |
| 削除を禁止する | 削除の禁止 | ProtectionToggle |
| ディスクを外付けに移す | ディスクを外付けドライブ | DiskLocationSection、MoveDiskSheet |
| 追加ディスク | 追加ディスク | DiskListView、DiskSection |
| 使用量、残ったデータの削除 | 使用量、持ち主のいないデータ | StorageView |
| 起動時に何かを入れる | プロビジョニングの例、今すぐ実行、一度だけ実行 | ProvisionSection、ProvisionExamplesSheet |
| Ansible | Ansible | AnsibleSection |
| SSH で入れない VM を直す | 救出起動、シリアルコンソール | RescueSessionView、ConsoleTab |
| ログイン時に自動で起動する | 自動起動 | MenuBarContent、SettingsView |
| VM をグループでまとめて操作する | VM のグループ | SidebarView、GroupDetailView、GroupRunSheet |
| USB 機器を VM に渡す | USB 機器を VM に渡す | USBRoutingView |
| クリップボード、全画面 | クリップボードの共有、全画面表示 | ClipboardSection、ドライバーの画面のウインドウ |
| ゲストの OS のバージョンを見る | VM に入っている OS | GuestOSRow |
| アップデートする | アップデートの確認 | UpdateView |
| AI アシスタントに尋ねる文面を得る | 利用者の AI アシスタント向けの案内 | AssistantGuideView |
| AI から操作する（MCP。VM の構築、USB 機器、パケットの記録、ディスクの障害、模擬の無線 LAN、時計の速さと日時を含む） | MCP で AI から操作 | SettingsView、AgentApprovalSheet、BuildApprovalSheet、DeviceApprovalSheet |
| Lima が見つからないと表示された | （`README.ja.md` の「クイックスタート」） | SetupView |
| VM の作成元、複製元、メモを見る | VM ごとの記録 | OriginSection |

## 5. 答え方

- どのバージョンについて答えたかを書きます。
- 操作は、利用者の画面の言語の表示どおりに、押す順に書きます（英語の表示なら地図の「／」の右側を使います）。
- その操作に要る状態（停止中であること、HanaLima のドライバーの VM であることなど）と、できない場合とその理由を添えます。
- 根拠のファイル（タグ付きの URL か、パスと行番号）を示します。
- 地図は画面の文字列の一覧で、キーボードショートカットやドラッグなどの操作は、文字列に書かれたものしか載っていません。地図とドキュメントに無いことは、読めるならタグのソースで確かめます。ソースにも無ければ無いと答え、ソースを読めなければ確かめられなかったと答えます。似た機能を勧めるときは、別の機能だと分かるように書きます。
- ターミナルの `limactl` でできることを添えるときは、HanaLima の画面の操作と分けて書きます。
- 原因を調べるときに、利用者に次のものを送らせないでください: SSH の秘密鍵（`~/.lima/_config/user`）、パケットの記録（pcap のファイル。通信の中身が入ります）、書き出した VM のファイル（`.hanalima`。ディスクの中身がそのまま入ります）、ゲストのパスワードやトークンの写ったスクリーンショット。代わりに、HanaLima と Lima のバージョン、操作の順、表示されたエラーの文面を尋ねます。ログを見せてもらうときは、秘密が写っていないかを利用者に確かめてもらいます。
- 利用者の Mac を操作できる AI アシスタントでも、Lima の保存先（`LIMA_HOME`、既定は `~/.lima`）と `~/Library/Application Support/HanaLima` の中のファイルを、直接書き換えたり消したりしないでください。VM とネットワークの変更は、HanaLima の GUI の操作として案内します。`sudo` の要る操作は実行せず、利用者に任せます。
