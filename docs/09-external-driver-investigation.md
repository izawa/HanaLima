# 09. Lima の外部ドライバーで VZ を自前にできるか（2026-11-05 調査）

HanaLima が Lima に任せている部分のうち、Virtualization.framework の操作だけを自前にする道として、Lima 2.x の**外部 VM ドライバー**を調べた。Lima 2.2.1 のソース（`pkg/driver`、`pkg/driver/external`、`pkg/registry`、`pkg/driverutil`、`pkg/hostagent`、`pkg/driver/vz`、`pkg/networks/usernet`）と公式ドキュメント（lima-vm.io/docs/dev/drivers/）による。コードは書いていない（冒頭の調査時点。以降の段階で実装した）。

## 結論

- **できる。** Lima 2.0 以降、VM ドライバーは `lima-driver-<名前>` という別の実行ファイルにでき、hostagent は gRPC（Unix ソケット）で呼ぶ。ドライバーは Go でなくてよい（契約は `driver.proto` だけ。公式は「実験的で API は変わりうる」と明記）。
- **Lima が残してくれるもの**: イメージの取得と変換、テンプレート、cloud-init（cidata.iso）、SSH の鍵と待ち受け、ポート転送、ゲストエージェントとの会話、`list`/`watch`、autostart、clone、edit、ゲストの初期化スクリプト。これらはすべて Lima 側に残る。
- **自前になるもの**: VZ の設定と起動・停止、**NIC 0 のユーザーモードネットワーク（usernet）**、vsock でのゲストエージェント接続、画面。usernet は hostagent ではなく **vz ドライバーの中で動いている**ので、ドライバーを替えるとこれも引き受ける。ただし Lima は `limactl usernet` という独立したサブコマンドで同じネットスタックを提供しており、HanaLima のドライバーはそれを子プロセスとして起動して使える。
- **名前は `vz` にできない。** 内部ドライバーと同名の外部ドライバーは登録時に無視される（`registry.registerExternalDriver`）。`vmType: hanalima`（仮）のような新しい名前になり、既存の VM は `lima.yaml` の `vmType` を書き換えて移す（Lima は「vmType は作成後に変えられない」としているが、ファイルの実体は同じ）。
- 工数の目安は **1.5〜2 人月**（gRPC の口、VZ の構成、usernet の受け渡し、vsock、E2E、既存 VM の移行）。得るもの: シリアルの双方向（救出起動が不要になる）、VZ の `saveMachineState` による一時停止・再開、ディスクの置き場所の自由、起動完了の判定を SSH でなく vsock で行える、画面を HanaLima のウインドウに出せる。

## 仕組み（Lima 2.2.1）

### 発見と起動

- 探す場所: 環境変数 `LIMA_DRIVERS_PATH`（`:` 区切り、ディレクトリかファイル）と、`limactl` の置き場所から決まる標準ディレクトリ `<prefix>/libexec/lima/` と `<prefix>/lib/lima/`（Homebrew では `/opt/homebrew/lib/lima/`。`libexec` は Homebrew が私用に取るため）。実行可能で `lima-driver-` で始まるファイルが名前 `<名前>` のドライバーになる（`pkg/registry/registry.go`）。
- 選び方: `limactl create --vm-type=<名前>`。`vmType` の検証は組み込みの一覧か登録済みのドライバーにあれば通る（`driverutil.ResolveVMType`）。`limactl info` の `vmTypes` に外部ドライバーも並ぶ。
- 起動: hostagent が `<ドライバー> --inst-dir <VM のフォルダ>` を実行し、stderr を `<VM>/driver.stderr.log` に、PID を `<VM>/<名前>.drv.pid` に書く。ドライバーは `<VM>/<名前>.drv.sock` で gRPC を待ち受ける。**ソケットがすでに応答すれば、新しいプロセスを起動せずそれに接続する**（`server.Start` の "Reusing already-running external driver server"）。つまり HanaLima のアプリ自身がこのソケットで待ち受けていれば、hostagent はアプリに接続する。
- 状態の問い合わせ: `limactl list` は `<ドライバー> --inspect-status` を実行し、stdin に instance の JSON を渡して stdout の JSON を読む（VM が動いていなくても呼ばれる。vz ドライバーは空文字を返して hostagent の PID 判定に任せる）。

### 契約（`driver.proto`、JSON を運ぶ gRPC）

起動の順序は `Configure`（instance の JSON を渡し、既定値を埋めた JSON を返す。`SSHLocalPort` もここで届く）→ `Validate` → `Create`（`vz-identifier` のような初回の支度。冪等。ディスクは作らない）→ `CreateDisk` → `Start`（サーバーストリーミング。起動を始めたら最初の応答、以後のエラーをストリームで、終了時に最後の応答）→ `AdditionalSetupForSSH`（最初の SSH の前。vz はここで usernet が SSH ポートを転送し始めるのを待つ）→ `SSHAddress`（`dynamicSSHAddress` のときだけ再照会）。ほかに `Stop`（ブロックして終わるまで待つ）、`Delete`、`BootScripts`（cidata に入れる `boot.Linux/<名前>` のスクリプト。vz は Rosetta のマウントの 1 本だけ）、`Info`（名前、vsock のポート、virtio のポート、機能フラグの JSON。hostagent が定期的に呼ぶのでサーバーは並行に応答する）、`RunGUI`（`canRunGui` のとき hostagent が呼び、VM が終わるまでブロック）、スナップショット 4 つ、`ForwardGuestAgent`／`GuestAgentConn`。`limactl create` は `Configure` と `Create` だけを呼ぶ。

### ネットワーク（いちばん重い部分）

- NIC 0（`192.168.5.0/24`、SSH の転送、DNS、`host.lima.internal`）は gvisor-tap-vsock のネットスタックで、**vz ドライバーの `startVM` が自分のプロセス内で起動している**（`startUsernet`）。hostagent が動かすのは hostResolver の DNS だけ。
- ドライバーと netstack のつなぎ方は 2 つのソケット: `<VM>/…_ep.sock`（HTTP のエンドポイント。gvproxy の API: `/services/forwarder/expose`・`unexpose`、`/services/dhcp/leases`、Lima 拡張の `/extension/wait_port?ip=&port=22&timeout=`、DNS の静的ホスト追加）と `<VM>/…_fd.sock`（SCM_RIGHTS で socketpair の片側を渡す "Bess 互換"。VZ 側は `VZFileHandleNetworkDeviceAttachment` にもう片側を付ける）。
- Lima には同じネットスタックを単独で動かす **`limactl usernet --endpoint <ep.sock> --listen <fd.sock> --subnet 192.168.5.0/24 --leases 192.168.5.15=<MAC>`** がある（`lima:user-v2` ネットワークの実体）。外部ドライバーはこれを子プロセスにし、HTTP と SCM_RIGHTS を自分で話せばよい。起動後の手順は vz ドライバーと同じ: DHCP のリースで MAC → IP を引き、`expose` で `127.0.0.1:<SSHLocalPort>` を `<IP>:22` に転送し、`wait_port` で sshd が開くのを待ってから `AdditionalSetupForSSH` を返す。
- vz ドライバーは SSH を vsock（ポート 22 相当）でも試し、通れば usernet の転送をやめる。これは省略できる（usernet の転送だけでも動く）。
- `networks:` の `socket:`（HanaLima の netd）、`vzNAT`、`lima:*` はドライバーが VZ のデバイスとして付ける。netd の socket は QEMU 互換ストリーム（4 バイト長＋フレーム）を unixgram に変換する `DialQemu` が要るが、これは `hanalima-netd` が話している側のプロトコルなので HanaLima の既知の領域。

### ゲストエージェント

- `ForwardGuestAgent` が false なら、ドライバーの `GuestAgentConn` が返した接続（vz は vsock のポート 2222）を**外部ドライバーのサーバー側が `<VM>/ga.sock` に橋渡し**し、hostagent はそこに unix で接続する。Swift のドライバーも `VZVirtioSocketDevice` で接続し、ga.sock で待ち受ければよい。true を返せば hostagent が SSH で転送するので、最初は true で済ませられる。

### 画面

- 内部の vz は hostagent のプロセス（`limactl`、`runtime.LockOSThread`）で `VZVirtualMachineView` のウインドウを開く。外部ドライバーでは `RunGUI` が**ドライバーのプロセス**で呼ばれるので、画面を出すならドライバーが GUI を持てるプロセス（LSUIElement のアプリか、HanaLima 本体）である必要がある。HanaLima 本体がソケットで待ち受ける形なら、画面は HanaLima のウインドウに出せる（一方で HanaLima を終了すると VM も止まる。インストーラーと同じ）。VM をアプリから独立させたいなら、別プロセスのドライバーにして画面は後回し。

### ディスク

- `CreateDisk` はドライバーの仕事。vz は `SupportedImageFormats: raw, asif` を名乗り、Lima 側が qcow2 を raw に変換して渡す（`pkg/imgutil`）。HanaLima のドライバーは置き場所（外付けドライブ）を `CreateDisk` の時点で選べるようになる。

## HanaLima でやるとしたら

1. **段階 0（1〜2 日）**: Go の `cmd/lima-driver-vz` を `make ADDITIONAL_DRIVERS=vz limactl additional-drivers` で外部化し、`LIMA_DRIVERS_PATH` に置いて `--vm-type=vz` が外部で動くこと、`driver.stderr.log` と `vz.drv.sock` の挙動、`limactl list` の `--inspect-status` の呼ばれ方を実機で見る。名前の衝突（内部 `vz` が優先）もここで確認する。
2. **段階 1（2〜3 週）**: Swift の `lima-driver-hanalima`。grpc-swift（Swift 6）でサーバー、protobuf は `driver.proto` から生成。`Configure`/`Info`/`Create`/`CreateDisk`/`Start`/`Stop`/`Validate`/`BootScripts`/`SSHAddress`。VZ の構成は `HostedVM` を土台に。usernet は `limactl usernet` の子プロセス＋HTTP＋SCM_RIGHTS。`ForwardGuestAgent` は true。画面なし。E2E: Alpine と Ubuntu LTS で `limactl create --vm-type=hanalima` → start → shell → stop。
3. **段階 2（1〜2 週）**: vsock のゲストエージェント（`ga.sock`）、シリアルの双方向（HanaLima のコンソールに serial 端末を足す）、`saveMachineState` による一時停止、netd の `socket:` NIC、vzNAT、virtiofs の共有（`mounts` の `virtiofs` はドライバーがタグを付け、ゲスト側は Lima の boot script がマウントする。タグの命名を vz と揃える）。
4. **段階 3**: 画面（HanaLima 本体がドライバーを兼ねるか、別プロセスで `RunGUI`）、既存 VM の移行（`vmType` の書き換え。`vz-efi`・`vz-identifier`・`disk` はそのまま使える）、QEMU の VM はこれまで通り Lima の内部ドライバー。

## 注意

- API は実験的（公式の明記）。Lima 2.3.0-rc では Unix ソケットの転送が gRPC に変わるなど周辺が動いている（docs/03 §29）。`driver.proto` の差分を版ごとに追う前提になる。
- `vmType` を新しい名前にすると、HanaLima なしの `limactl start` はドライバーが見つからず失敗する（ドライバーの実行ファイルを `/opt/homebrew/lib/lima/` に置けば HanaLima を起動していなくても動く。これは `hanalima-netd` と同じ配り方）。
- Rosetta（`rosettaEnabled`/`rosettaBinFmt`）と virtiofs のタグ、`05-rosetta-volume.sh` の boot script は vz の実装を写す。
- 外部ドライバーの `Info` は hostagent から頻繁に呼ばれ、10 秒のタイムアウトがある。サーバーは並行に答える。

## 隔離への応用（docs/06 の未解決への答え）

docs/06 で「Lima を改造しないと NIC 0（usernet）は外せず、Mac の 127.0.0.1・LAN・インターネットに届く」と結論した。外部ドライバーなら NIC 0 を付けるかどうかをドライバーが決めるので、改造なしに「隔離のプロファイル」が作れる見込み。

- Lima の配管は usernet 無しで成り立つ材料を持っている。SSH: vz ドライバーは起動後に vsock のポート 22 を試し、通れば usernet の転送をやめる（`startVsockForwarder`。ゲスト側は systemd 256 以降の `systemd-ssh-generator`。Ubuntu 24.10・Fedora 41 以降は無設定。それ以前と Alpine はドライバーの `BootScripts` で vsock の socket unit か socat を入れる）。ゲストエージェント: `GuestAgentConn` が vsock を返せばよい。ポートの自動転送: 2.x ではエージェントの gRPC トンネル経由。失うのは hostagent の DNS（hostResolver）だけ。
- プロファイル案: (a) NIC なし＝ホストとの接点は vsock と共有フォルダだけ。(b) NIC 0 を HanaLima のホストオンリーに＝届くのはそのサブネットだけ。Mac の 127.0.0.1 だけで待つサービス、LAN、インターネットには届かない。ただし Mac はブリッジのゲートウェイ IP でそのサブネットに居るので、`0.0.0.0` で待つサービスには届く。
- cidata の network-config は usernet の MAC で eth0 を書くが `optional: true` なので NIC が無くても起動は止まらない（実際は止まる: cloud-init が設定ごと捨てて wait-online が 2 分待つ。NIC 0 は付けてつながない、段階 4 参照）。apt・dnf は出られないので、プロビジョニングはその VM では使えない前提。
- Lima 2.3 の `hostLoopback: false`（docs/03 §29）は 127.0.0.1 だけを塞ぐ部分解で、こちらはそれより強く切れる。

## 段階 0 の結果（2026-11-05、実機）

Lima 2.2.1 の `cmd/lima-driver-vz` を `go build` して ad-hoc 署名（`vz.entitlements`）し、`LIMA_DRIVERS_PATH` の下に `lima-driver-vz` と `lima-driver-hanalima` の 2 名で置いた。

- **名前**: `lima-driver-vz` は「内部に同名あり」で無視され（`--debug` に "already registered as an internal driver" と出る）、`lima-driver-hanalima` は `limactl info` の `vmTypes` に `hanalima` として並ぶ。Homebrew の標準の置き場所は `/opt/homebrew/Cellar/lima/2.2.1/libexec/lima/`（Lima 自身が krunkit をここに外部ドライバーとして入れている）。版ごとに変わるので、HanaLima は `LIMA_DRIVERS_PATH` を `limactl` の環境に足す方が確実。
- **プロセスとファイル**: `limactl start` で hostagent がドライバーを `--inst-dir` 付きで起動し、`<VM>/hanalima.drv.sock`・`hanalima.drv.pid`・`driver.stderr.log` ができる。usernet のソケットは `default_ep.sock`・`default_fd.sock`。`limactl stop` は "Waiting for the host agent and the driver processes to shut down" のあと 14 秒で終わり、ドライバーのプロセスもソケットも消える。`limactl list` は `vmType` に `hanalima` と出す。`LIMA_DRIVERS_PATH` が無い環境で `limactl list` すると、その VM は "vmType `hanalima` is not a registered driver" の警告つきで空の行になる（壊れはしない）。
- **`--inspect-status`**: stdin に instance の JSON（`limactl list --format json` と同じ形）を Go の `[]byte` の JSON（base64 の文字列）で渡し、stdout に同じ形で返す。
- **落とし穴（最初の起動が失敗した原因）**: cidata は `vmType == "vz"` のときだけ DNS を usernet のゲートウェイ（192.168.5.2）にし、それ以外は QEMU の SLIRP の流儀で 192.168.5.3 にする（`pkg/cidata/cidata.go`）。gvisor の usernet は .3 に答えないので、Alpine の `10-alpine-prep.sh` が apk の DNS で失敗し、その中の `usermod -p '*'` が走らず、ロックされたままのアカウントを sshd が拒否して（"Permission denied (publickey)"）起動が 10 分でタイムアウトした。**`dns: [192.168.5.2]` と `hostResolver.enabled: false` を入れると通る**（Alpine、57 秒で READY。DNS、virtiofs の共有（`05-lima-mounts.sh` は vz 以外で何もしないが、cloud-init の `mounts:` の fstab でマウントされる）、ゲストエージェントの vsock、`limactl shell` まで正常）。Swift のドライバーでは `Configure` の応答でこの 2 つを補えばよい（hostagent は応答の JSON で instance を置き換えてから cidata を作る）。ほかに `vmType` の名前で分岐しているのは `05-lima-mounts.sh`（パスの空白の扱い）だけ。
- **注意**: `limactl start <存在しない名前>` は既定テンプレート（Ubuntu、4 CPU、4 GiB、100 GiB）で VM を作ってしまう。`create` の失敗を確かめずに `start` を続けない。
- **Swift のスタブで gRPC が通った**（`Prototypes/lima-driver-spike`、Codex に骨組みを書かせて手で直した）: `limactl create --vm-type=hanalima` が Info → Configure → Create（1 回目の起動）、Configure → Validate → Create → Info → CreateDisk（2 回目）の順にスタブを呼び、`limactl list`（`--inspect-status`）と `delete` も通る。ドライバーのプロセスは呼び出しのたびに起動され、`create` の終わりで消える。分かったこと: (1) **Lima はドライバーの `Configure` に既定値を埋めさせる**。`mountType` を空で返すと `limayaml.Validate` が nil を踏んで `limactl` が panic する（vz の `fillConfig` 相当: `mountType`、`ssh.overVsock`、`vmOpts.vz`）。(2) **Lima はソケットを「接続して即 close」で疎通確認する**が、Darwin の NIO はその accept で `NIOFcntlFailedError` を出し、grpc-swift-nio-transport はそれで accept ループごと終わる（listen し直しても Go 側の dial に間に合わない）。待ち受けチャネルに `errorCaught` でその例外だけ握りつぶすハンドラを `channelDebuggingCallbacks.onBindTCPListener` から足して解決。(3) grpc-swift-protobuf のプラグインは `protoc.executablePath` を設定しないと protoc を見つけない。(4) パッケージは `grpc-swift-2`・`grpc-swift-nio-transport` 2.x・`grpc-swift-protobuf` 2.x で揃える（2.0.0 のタグが別リポジトリを指していて重複する）。
- 段階 0 の結論: **外部ドライバーの経路は Swift から使える。** 段階 1 は、このスタブに `HostedVM` の VZ 起動と `limactl usernet` の接続を足すこと。

## 段階 1 の結果（2026-11-05）: Swift のドライバーで Lima の VM が起動する

`Driver/`（別パッケージ、`lima-driver-hanalima`）。Lima の `limactl start` が Swift のドライバーを呼び、ドライバーのプロセスの中で Virtualization.framework が VM を動かし、`limactl shell`・DNS・virtiofs の共有・ゲストエージェント・ポート転送・`limactl stop` まで通った（E2E `DriverEndToEndTests`、Alpine: 起動 53 秒、停止 5 秒、残骸なし）。

- **構成**: `InstanceSpec`（Configure の JSON から dir・cpus・memory・sshLocalPort・mounts）、`VZMachine`（専用の DispatchQueue、EFI の変数ストア、識別子、disk、cidata、virtiofs のタグ `lima-<sha256(location:mountPoint) の先頭 8 バイト>`、serialv.log、エントロピー、バルーン、NIC は `VZFileHandleNetworkDeviceAttachment` に Lima の MAC）、`DriverCore`（actor。usernet の子プロセス、socketpair、SSH の転送、停止）、`DriverService`（gRPC）、`FDPassing`（2026-12-24 に NetworkKit の `DatagramHandover` へ移した）・`UsernetClient`（Codex が書き、自己テストで確認）。
- **Configure で埋めるもの**: `mountType: virtiofs`、`ssh.overVsock: false`、`vmOpts.vz`、`dns: [192.168.5.2]` と `hostResolver.enabled: false`（段階 0 の落とし穴）。
- **CreateDisk**: `image`（Lima の imgconv キャッシュから来る raw）を `disk` に改名するだけ。大きさの変更は Lima の `instance/start.go` がそのあとで行う。
- **usernet**: `limactl usernet --endpoint <dir>/default_ep.sock --listen <dir>/default_fd.sock --subnet 192.168.5.0/24 --leases 192.168.5.15=<MAC> --pidfile …`。socketpair（SOCK_DGRAM、送受信バッファ 1〜4 MiB）の片側を `default_fd.sock` に SCM_RIGHTS で渡し、もう片側を VZ に付ける。静的リースなので `/services/dhcp/leases` には起動前から 192.168.5.15 が載る。
- **wait_port は使わない**: usernet の `/extension/wait_port` は、ポートが開いた瞬間に応答を書かずに接続を閉じる（curl でも再現）。Lima の Go クライアントは EOF で再試行するので気づかない。ドライバーは転送先 `127.0.0.1:<sshLocalPort>` に接続して `SSH-` のバナーが返るまで待つ。usernet は accept してからゲストに dial するので、接続できるだけでは足りない。
- **pid ファイル**: `<dir>/hanalima.pid` に自分の pid（`limactl stop --force` が殺す）、`hanalima-usernet.pid`。停止で両方消す。
- **grpc-swift の注意**（段階 0 の 4 点に加えて）: 生成物（`Generated/driver.pb.swift`・`driver.grpc.swift`）はコミットし、protoc をビルドの必須にしない。
- **未解決の 1 回**: Lima 経由の最初の起動で、VM は running なのにゲストが usernet に一切パケットを出さず、10 分でタイムアウトした（usernet のログに tcpproxy の dial 失敗だけ）。直後に同じ構成で起動すると通り、以後は再現していない。直前のスモークの停止から 1 秒後の起動だったので、EFI の変数ストアか NIC の初期化の競合を疑っている。E2E の回数を重ねて様子を見る。
- **Codex のレビュー（読み取りのみ）で直した 8 点**: `VZMachine.stop` が starting/stopping の途中を「止まった」と誤認する、Stop が中断している間に次の Start が走ると古い Stop が新しい VM を片付ける（起動ごとの世代番号で防ぐ）、Start の途中失敗で usernet と pid ファイルが残る、強制停止の失敗で Start のストリームが終わらない、usernet の古い pid ファイルで再起動が拒まれる（`--pidfile` は既存を拒否）、VZ の delegate をキューの外で設定していた、gRPC サーバーの異常終了で usernet が残る、qcow2 の magic の比較が UTF-8 で壊れていた。
- **usernet の道連れ**: `limactl delete --force` はドライバーを SIGKILL するので、usernet が孤児になった（実機で 1 件）。macOS に親の死の通知は無いので、usernet は `sh` の番犬（ドライバーの pid を 1 秒おきに `kill -0`、消えたら子を kill、SIGTERM は trap で転送）の下で動かす。kill -9 の実機確認: usernet は 4 秒以内に消える。残った hostagent のせいで Lima は VM を "Broken: host agent is running but driver is not" と表示し、`start` を拒む（`delete --force` は通る）。これは Lima の外部ドライバー一般の挙動。
- **E2E**: Alpine（起動 58 秒、停止 5 秒）と Ubuntu LTS（起動 42 秒、停止 8 秒）。Ubuntu は resolv.conf が systemd-resolved なので `resolvectl status` も見る、nc が無いので python3 で待ち受ける。URLSession の既定の 60 秒タイムアウトで転送の確認ループが 20 分になった（3 秒に短縮）。
- **起動が失敗する経路**（`vz-efi` をディレクトリにして確認）: `limactl start` は 2 秒で fatal になり、ドライバーの pid ファイルと usernet は残らない。残るのは Lima 側の `hanalima.drv.pid`・`.drv.sock`。
- **ドライバーのプロセスの親は hostagent ではない**: 起動の Prepare（Configure・Create・CreateDisk）を `limactl start` のプロセスが起動したドライバーで行い、hostagent はその「動いているサーバー」を使い回す。だから「親が消えたら終了する」番犬をドライバーに入れると、`limactl start` が READY で抜けた瞬間にドライバーが死んで VM が Broken になる（実機で確認して取り消した）。
- **残り（段階 2 へ）:** vsock のゲストエージェント（`ga.sock` の橋渡し）、SSH の vsock 化、`socket:` の NIC（netd）、vzNAT、追加ディスク、Rosetta、画面、アプリ側（作成画面の `hanalima`、`LIMA_DRIVERS_PATH=Contents/Helpers` を `ProcessRunner` の環境に）。（2026-11-06: すべて済み。段階 2〜4 と各残件の節を参照）

## 段階 2 の結果（2026-11-05）: Lima の vz と同等の構成

E2E `DriverEndToEndTests` を広げ、Alpine（起動 71 秒、停止 4 秒）で次がすべて通る: HanaLima のネットワーク（netd の `socket:`）の NIC、vzNAT の NIC、追加ディスク（Lima が `/mnt/lima-<名前>` にマウント、`in_use_by` のロックと解放）、vsock のゲストエージェント、ポート転送、停止後に残骸なし。

- **アプリ側**: `AppModel.bootstrap` が `LIMA_DRIVERS_PATH=<バンドル>/Contents/Helpers` を `limactl` の環境に足す（ドライバーが無いビルドでは足さない）。作成画面の「仮想化方式」に「HanaLima のドライバー（VZ、試験的）」が並ぶ（ドライバーがあるときだけ）。（2026-11-06: 「試験的」を外して既定に。残件 11）
- **NIC**: `networks[i].macAddress` は Lima の既定値（`MACAddress("<dir>#<i>")`）が Configure の JSON に埋まっているのでそれを使う。`socket:` は `StreamDatagramRelay`（QEMU の 4 バイト長＋フレームのストリーム ↔ SOCK_DGRAM の socketpair。Lima の `DialQemu` と同じ）、`vzNAT` は `VZNATNetworkDeviceAttachment`。`lima:`（socket_vmnet、user-v2）は未対応でエラーにする。
- **追加ディスク**: `<LimaHome>/_disks/<名前>/datadisk`。**Lima 2.2.1 の `limactl disk create --format raw` は「raw を作る」と言いながら qcow2 を作る**（`disk list` も qcow2）。Lima の vz は最初の接続時に qcow2 を raw に書き換えるので、ドライバーも同じく `QCOW2Converter`（Codex が書いた v2/v3 の読み出し、圧縮・backing・暗号は拒否、スパースに書く）で `datadisk.hanalima-raw` に変換して `replaceItemAt` で置き換える。qemu-img の出力と 2 種類の画像で `cmp` 一致。ロックは `in_use_by` → VM のフォルダのシンボリックリンク（別の VM のものならエラー）。**デバイスの順番は disk（vda）、追加ディスク（vdb…）、cidata が最後**。cidata を先に付けると Lima の `05-lima-disks.sh` が cidata を `sfdisk` しようとして失敗する。
- **vsock**: `VZVirtioSocketDeviceConfiguration` を付け、`Info` の `vsockPort` を 2222、`ForwardGuestAgent` を false にする。hostagent は `GuestAgentConn` のあと `<dir>/ga.sock` に unix で接続する（Go の外部ドライバーではサーバー側の共通コードが橋渡しするが、Swift では自前）。`UnixSocketBridge`（Codex）が `ga.sock` で待ち受け、接続ごとに `VZVirtioSocketDevice.connect(toPort: 2222)` を VZ のキューで行い、その fd の dup と双方向コピーする。bridge の close は接続の終了を待たない（VM が消えた vsock は答えないので、待つと teardown が止まり、usernet と pid ファイルが残った）。
- **teardown は actor の外**（`Task.detached`）: usernet の終了待ち（最大 5 秒）で Info まで止まらないように。usernet の起動待ちも同様。
- **「ゲストが usernet に何も送らない」の原因（段階 1 の未解決、2〜5 回に 1 回）**: 失敗時は fd 渡しは成功していて（usernet と VZ のヘルパーが socketpair の両端を持つ）、usernet の `/stats` が `BytesReceived: 0`。違いは、Lima の `PassFDToUnix` が fd を渡したストリーム接続を**閉じない**のに対し、こちらは sendmsg の直後に閉じていたこと（と、バッファを SND 1 MiB／RCV 4 MiB にせず両方 1 MiB にしていたこと）。Lima に揃えてストリームを VM の寿命のあいだ開いたままにし、バッファも同じにしたら 12 回連続で通った。usernet の `listenFD` は `fd.Get` のあともその接続を持ち続けるので、こちらの hang-up が何かを壊すのだと思われる（Go 側の `Recvmsg` は data を nil で呼ぶ）。
- **2 回目の Codex のレビューで直した 7 点**: ディスクのロックを変換より先に（別の VM が使っているディスクを書き換えない）、変換の一時ファイルを pid 付きの名前にして失敗時に消す、Start/Stop の再入（`busy`）、teardown 中の次の Start を拒む、vsock の接続オブジェクトは dup のあと閉じる（保持し続けると fd が増える）、relay の `dup` の失敗を見る。
- **残る不安定さ**: Alpine で追加ディスクが `/mnt/lima-<名前>` にマウントされないことが 4 回中 1 回あった（起動自体は通る）。Lima の `05-lima-disks.sh` が初回起動で `sfdisk`・`mkfs.ext4` を要し、それは `10-alpine-prep.sh` の apk が入れるので、初回の DNS かミラーの揺らぎを疑っている。E2E は失敗時にブートログの該当箇所を出すようにした。Ubuntu では 4 回とも通る。
- **孤児の注意**: 手動の調査で `limactl usernet` を起動したまま親を落とすと残る（1 時間 52 分動いていた）。`ps -axo pid,ppid,command | grep usernet` で確かめる。
- **Codex の部品の品質**: `UnixSocketBridge` と `QCOW2Converter` は自己テストが通った。`StreamDatagramRelay` は Codex 版が自己テストの終了処理で詰まった（データは両方向に流れていた）ので、同じ設計で短く書き直した。

## 段階 3 の結果（2026-11-05）: 画面、シリアル、既存 VM の移行

- **Lima の `RunGUI` は外部ドライバーでは使えない。** `pkg/driver/external/client/methods.go` の `RunGUI` は 10 秒の `context.WithTimeout` で呼び、hostagent は `CanRunGUI` なら `return a.driver.RunGUI(ctx)` で `Run` を終える（内部の vz は VM が止まるまで `RunGUI` が返らない前提）。外部ドライバーが待てば 10 秒で DeadlineExceeded、すぐ返せば `Run` が nil で返り、どちらでも hostagent のプロセスが終わる。`limactl screenshot` も `driver.Screenshotter` を内部ドライバーにしか問わない。そこで `Info` は `canRunGui: false` のまま、画面はドライバーが自分で出す。
- **画面はドライバーのプロセスのウインドウ**（`DisplayWindow`）。`VZVirtualMachineView` は同じプロセスの VM しか映せないので、HanaLima のウインドウには出せない（アプリをドライバーにする案は VM の寿命がアプリに縛られ、ログイン時の自動起動も壊れるので採らない）。`Main` は `NSApplication` を main スレッドで回し（`setActivationPolicy(.prohibited)`）、gRPC と VM は別のスレッド。`video.display` が `none` でなければ `VZVirtioGraphicsDeviceConfiguration`（1920×1200、Lima の vz と同じ）・USB キーボード・ポインタを付け、起動後に `NSWindow` を開く。閉じる（`windowShouldClose`）は隠すだけで VM は動き続け、`openScreen` で開き直す。ウインドウを出す間は `.regular`（Cmd-Tab に出る。Dock のアイコンは `Contents/Resources/AppIcon.icns`、名前は実行ファイル名のまま）、隠すと `.accessory`。別キューの `VZVirtualMachine` を view に渡すのは Lima の vz（Go）と同じで、macOS 27 の `VZVirtualMachineViewAdaptor` は使わない（26 でも動かすため。`@unchecked Sendable` の箱で main に運ぶ）。
- **スクリーンショットは Lima の vz と同じ `CGWindowListCreateImage`。** macOS 26 の SDK はこれを「15 以降では使えない」と印し（ScreenCaptureKit を勧める）、Swift からは呼べないが、関数自体は残っていて Lima 2.2.1（`-mmacosx-version-min=11`）はこれで撮っている。ScreenCaptureKit は自分のウインドウでも画面収録の許可を求めるので、`dlsym` で呼ぶ。撮れるのはウインドウが表示中のときだけ（隠すとエラー。Lima と同じ）。タイトルバーを除いてゲストの画面だけに切り出す。画面には Mac のクリップボードから貼り付けできない（VZ の制約。Lima の vz も同じ）ので、概要タブの画面の下にコンソールタブ（シェル・シリアル）へ案内する注記を出す（残件 17、2026-11-06）。2026-12-05 からは、VM ごとの設定でクリップボードを共有できる（デスクトップのゲストだけ。docs/04 の「クリップボードの共有と解像度の追従」）。
- **HanaLima とドライバーの側道 `hanalima-ctl.sock`**（`ControlServer`、LimaKit の `DriverControl`）: 1 接続に JSON 1 行ずつ。`status`（VZ の状態名、画面の有無、表示中か）、`openScreen`、`screenshot`（PNG を base64）。アプリは概要タブのサムネイルと「画面を開く」で使う。`limactl create` はドライバーを SIGKILL で終えるので、作成直後はこのソケットファイルが残る（接続は拒否されるだけ。次の起動で作り直す）。
- **シリアルコンソールは双方向**（`SerialConsole`）: `VZFileHandleSerialPortAttachment` に socketpair の片側を渡し、もう片側から読んだものを `serialv.log` と `serialv.sock`（Lima の QEMU の名前）の接続先へ流し、接続先からの入力をゲストへ書く。Lima 2.2.1 の vz は書き込み専用のログしか付けないので（docs/03 §31）、これが「シリアルからログインする」の答え。アプリのコンソールタブは `serialv.sock` があれば「シェル／シリアル」を切り替えられ、シリアルは `sh -c 'stty raw -echo; exec /usr/bin/nc -U "$1"'` を SwiftTerm の pty で動かす（`/usr/local/bin/nc` は Intel 版の残骸で落ちるので絶対パス）。
- **落とし穴: イメージは hvc0 を使っていない。** Alpine（lima 3.23）のカーネル行は `console=ttyS0,115200n8 console=ttyAMA0,115200n8` で、inittab は `tty1` の getty だけ。つまり virtio コンソールにはカーネルも getty も何も書かず、`serialv.log` は Lima の vz でも空。ゲストの中で `echo … > /dev/hvc0` と書くとホストに届くので中継は正しい。使えるようにするのはプロビジョニングの例「コンソールに自動ログイン（画面・シリアル）」で、systemd は `serial-getty@hvc0.service.d` のドロップイン（`agetty --autologin <user> --keep-baud 115200,… %I`）と `enable`、Alpine は inittab に `hvc0::respawn:/sbin/agetty --autologin <user> --noclear hvc0 linux`。起動ログまで hvc0 に出すにはカーネル行の `console=hvc0` が要り、ディストリビューションごとに違う（grub、extlinux）ので例では触らない。
- **既存 VM の移行は `limactl edit --set '.vmType = "hanalima"'` だけ。** Lima は `vmType` の変更を禁じておらず（`ValidateAgainstLatestConfig` はディスクの縮小だけ）、`edit` は新しい `vmType` のドライバーで `Validate` を呼ぶ。`disk`・`vz-efi`・`vz-identifier` は vz と同じファイルなので、vz で書いたファイルは hanalima で見え、戻しても見える（使い捨ての Alpine で往復を確認。`DriverMigrationEndToEndTests`）。設定タブの「ハードウェア」に「仮想化方式」のピッカー（vz ⇄ hanalima、ドライバー入りのビルドのとき）。`Validate` で断るもの（理由は `lima.REJECTED.yaml`）: Rosetta、`ssh.overVsock: true`、virtiofs 以外の `mountType`（マウントがあるとき）、`lima:` のネットワーク（Rosetta・overVsock・`lima:` はいずれも後に解除。残件 1・段階 4・残件 2）。
- **アプリ側の「VZ だけ」判定を「vz か hanalima」に広げた**（`LimaInstance.usesVirtualization`）: vzNAT の選択肢、画面のサムネイル、救出起動（同じ `disk`・`vz-efi`・MAC の導出）。QEMU の判定（スナップショット、複製、ログの順）はそのまま。
- **3 回目の Codex のレビューで直した 3 点**: シリアルの接続先の fd は読む側のスレッドだけが（ロックの中で）閉じ、送る側はロックの中で `MSG_DONTWAIT` で送る（閉じた番号が再利用されて別の接続に書く競合）、`SerialConsole` の初期化が途中で失敗したときの socketpair の解放、閉じた（VM が止まった）ウインドウは `dismiss` で無効にし `openScreen` と `screenshot` を断る（teardown と要求の順序）。
- E2E: `DriverEndToEndTests`（自動ログインの例を入れ、hvc0 のシェルでコマンドを実行して出力が `serialv.sock` と `serialv.log` に出ること、制御ソケットの `status`、画面なしの VM では `openScreen` が断られること。Alpine、起動 69〜75 秒）、`DriverMigrationEndToEndTests`（130 秒）。Alpine の追加ディスクのマウントの揺らぎ（段階 2）はこの日も 8 回中 3 回あり、原因がわかった: Lima の `05-lima-disks.sh` が `sfdisk` → `mkfs` → `mount /dev/vdb1` と進むうち、`mount` が `fsconfig() failed: /dev/vdb1: Can't lookup blockdev` で落ちる（`/proc/partitions` には vdb1 があり `mkfs.ext4` も通っているのに、`/dev/vdb1` のノードが無く `/dev/vdb` だけになっている。dmesg には `vdb: vdb1` が 2 回（初回の検出と sfdisk の再読み込み）出ていて、mdev が remove と add の順を取り違えてノードを消したように見える。`mdev -s` で作り直すと mount できる。ゲスト側（mdev）の競合で、DNS やミラーではない）。**Lima 自身の vz でも同じ**（同じ Alpine＋raw の追加ディスクで初回起動を 4 回繰り返して 2 回失敗）なので、ドライバーの問題ではない。E2E は Lima が付け損ねたときは `mdev -s` でノードを作り直して自分で `mount` し、接続と区画を確かめる。
- **残り**: `lima:` のネットワーク（socket_vmnet、user-v2）、Rosetta、スナップショット（VZ 側は HanaLima の `DiskSnapshot` が vmType を問わず使える）、macOS ゲスト、SSH の vsock 化、一時停止（`VZVirtualMachine.pause`／`saveMachineState`。Lima に「一時停止」の状態がないので、側道で持つなら Lima からは Running に見える）。（2026-11-06: macOS ゲストと一時停止を除き済み。段階 4、残件 1・2・3 の節を参照）

## 段階 4 の結果（2026-11-05）: SSH の vsock 化

隔離プロファイル（usernet を付けない VM）の前提として、SSH を usernet の転送ではなく vsock で通す。

- **ゲスト側は何も要らない（systemd 256 以降）。** Lima の vz もゲストに何も入れておらず、`systemd-ssh-generator` に頼っている。`vmType: hanalima` の Ubuntu 26.04（systemd 259）を起動して見ると、`sshd-vsock.socket`（AF_VSOCK、ポート 22）と `sshd-unix-local.socket` が自動で active、`ss --vsock` に `*:22` と `3:2222`（ゲストエージェント）が並ぶ。Alpine には systemd が無いので無い。
- **ホスト側は `VZVirtioSocketDevice.connect(toPort: 22)` でそのまま届く。** 試作: `AdditionalSetupForSSH` で vsock 22 に接続して `SSH-` のバナーを待ち（2 秒おき）、応えたら `UnixSocketBridge` を TCP の `127.0.0.1:<sshLocalPort>` で待ち受けさせ、接続ごとに vsock 22 へつなぐ（Lima の vz の `startVsockForwarder` と同じ形）。usernet の転送は行わない。Ubuntu 26.04 の 2 回目の起動で、起動 11 秒、`AdditionalSetupForSSH` から 4 秒（3 回目の試行）で sshd が応え、`limactl shell` はドライバーの待ち受け（`lsof` で `lima-driver-hanalima` が LISTEN）→ vsock 22 を通り、ゲストの `ss --vsock` に `3:22` の ESTAB、usernet の `/services/forwarder/all` は `[]`。
- **本実装は Lima の vz と同じ順序。** usernet がある VM では usernet の経路（IP の解決 → expose → バナー）を先に通し、通ってから vsock 22 を 3 秒だけ確かめ、応えれば乗り換える（unexpose → 橋渡し。失敗したら転送を張り直す）。usernet が無い VM（隔離プロファイル）では vsock だけを、応えるまで（最大 600 秒）探す。いったん「vsock の探索と usernet を並走させて先に通った方を採る」形にしたが、**起動中に vsock 22 へ 2 秒おきに接続を試みると、同じ vsock を使うゲストエージェント（2222）の接続が不安定になった**（Alpine で `GuestAgentConn` が 2 秒おきに繰り返され、hostagent が「guest agent events closed unexpectedly」を 10 秒おきに出す。探索を止めると 1 回でつながる。E2E でも起動 32 秒のあと SSH が全滅する失敗が 1 回）。VZ の `VZVirtioSocketDevice.connect` が、待ち受けの無いポートへの未完了の接続を抱えたまま次の接続を遅らせるように見える。`Configure` の `ssh.overVsock` の既定値は Lima の vz と同じく Linux なら true、`Validate` はもう断らない。`lima.yaml` で `ssh.overVsock: false` にすると usernet だけ。
- **停止時**: `Stop` で橋渡しを閉じてから電源を落とす。teardown でも閉じる。
- E2E（`DriverEndToEndTests`）は、`sshd-vsock.socket` が active なゲストではドライバーのログに「ssh over vsock」があり、ゲストの `ss --vsock` に `:22` の接続が見え、usernet の `/services/forwarder/all` が `[]`（転送なし）であること、無いゲスト（Alpine）では「over usernet」で通ることを確かめる。Alpine は起動 60〜71 秒で usernet のまま、Ubuntu LTS は起動 40 秒前後で usernet → vsock に乗り換える。

## 段階 4 の結果・後半（2026-11-05）: 隔離プロファイル

`vmOpts.hanalima.usernet: false` で、ドライバーが usernet を起動せず NIC 0 を付けない。Ubuntu 26.04 で試作した。

- **1 回目: NIC を本当に付けないと、起動に 180 秒かかる。** SSH は vsock で通り、ポート転送（hostagent の SSH トンネル）も通り、ゲストは `lo` だけでインターネット・DNS・192.168.5.2 に届かない（狙いどおり）。しかし cidata の network-config は usernet の MAC の eth0 を必ず書くので（`cidata.go` が `limayaml.MACAddress(instDir)` を無条件に足す）、cloud-init が「Not all expected physical devices present」とネットワーク設定を**丸ごと捨て**、netplan は書かれず、`systemd-networkd-wait-online` が 120 秒待って失敗、`sshd-vsock.socket` は `sysinit.target` の後ろなので 156 秒後にやっと応えた。`param.internal_netplanOptional=true` は cidata には効いていた（`optional: true` が入る）が、設定ごと捨てられては意味がない。
- **対策: NIC 0 は付けるがつながない。** `VZVirtioNetworkDeviceConfiguration` の `attachment` を nil、MAC は Lima のもの。ゲストには eth0 が NO-CARRIER で存在し、cloud-init は netplan を書き（`optional: true`）、wait-online は待たない。2 回目の起動 57 秒、sshd は 35 秒。
- **残りは Lima の起動スクリプトの失敗。** `30-install-packages.sh`（hostResolver の DNS ポートがあると iptables、rootless containerd があると newuidmap を apt で入れる）と `40-install-containerd.sh` が網なしで失敗し、cloud-init が `status: error`。`Configure` で `hostResolver.enabled=false`・`containerd.system/user=false` にすると `status: done`、起動 37 秒（`cloud-init-network.service` にまだ 30 秒かかる。eth0 の DHCP の待ちと思われる）。
- **できること・できないこと**: 届くのは `networks:` に足した NIC の先だけ。HanaLima のホストオンリーを足せばそのサブネット（と、その上の Mac）だけ。SSH・ゲストエージェント・ポート転送・共有フォルダ（virtiofs）は vsock と VZ の中なので残る。ゲストに systemd 256 以降が要り（`sshd-vsock.socket`）、Alpine は使えない（後に残件 6 の socat で可）。apt・dnf は出られないのでプロビジョニングは使えない。docs/06 の結論「Lima を改造せずに Mac から切り離すことはできない」は、外部ドライバーで覆った（§7）。
- UI: 作成画面と設定タブの「NIC 0: Lima のユーザーモード NAT」のトグル（hanalima のときだけ）、概要タブの「ユーザーモード: なし（隔離）」。残件 7（2026-11-06）: `Configure` が隔離で埋める値（`hostResolver` オフ、containerd オフ、`dns` をゲスト専用の DNS に、eth0 を optional に）は lima.yaml に書かれないので、設定タブの NIC 0 の下と概要タブのユーザーモードの行に「ドライバーが起動時に切る」旨の注記を出す。
- **4 回目の Codex のレビューで直した 4 点（SSH の経路）**: 競走は「先に終わった方」でなく「先に通った方」を採る（その後、上記の理由で並走自体をやめた）。`AdditionalSetupForSSH` の待ちは `Task` として Run に持ち、`Stop` が取り消す（取り消さないと vsock の探索が時間切れまで続く）。`unexpose` の待ちのあとに世代を見直し、橋渡しの bind に失敗したら usernet の転送を張り直す（乗り換えで SSH が消えない）。`connectVsock` の完了待ちに期限（10 秒）を付け、遅れて来た接続は閉じる。
- 作成画面: 隔離のトグルはドライバー以外に切り替えると戻り、隔離中は NIC 1 の vzNAT を隠す（NAT を足せば出られるのは説明に書く）。
- **停止の競合**: `Stop` の RPC が「VM が止まった」時点で返ると、hostagent が終わって SIGTERM が来て、デリゲート経由の後片付け（usernet の終了、pid・ソケットの削除）が終わる前にドライバーが exit することがあった（E2E で停止直後に `hanalima-usernet.pid`・`default_ep.sock` が残る）。`stop()` は後片付けの完了（`run == nil && !busy`）まで待ってから返す（最大 30 秒）。

## 残件 6（2026-11-05）: Alpine でも vsock の SSH

systemd 256 以降は `systemd-ssh-generator` が vsock のポート 22 に sshd を置くが、Alpine（OpenRC）や古い systemd（Ubuntu 24.04 の 255、Debian 12 の 252）には無い。ドライバーの `BootScripts` RPC で `boot.Linux/35-hanalima-vsock-ssh.sh` を cidata に足し、ゲストで socat（`VSOCK-LISTEN:22,fork,reuseaddr TCP:127.0.0.1:22`）を OpenRC の `hanalima-vsock-ssh` サービス、または systemd のユニットとして立てる。generator があれば何もしない。socat は apk／apt／dnf で入れるので網が要り、隔離する VM は usernet 付きで一度起動してから `usernet: false` にする。Lima の `boot.sh` は `boot.Linux/*.sh` を名前順に実行するので、35 は 30-install-packages の後、cloud-init の中で走る。初回起動では usernet の SSH が先に通ってから vsock を 1 回見るだけなので、乗り換えは 2 回目以降になりうる（E2E はどちらの経路でも可とし、隔離の E2E `alpineGetsVsockSSHFromTheBootScriptThenRunsIsolated` が Alpine の 2 回目の起動、usernet なしで vsock 経由の SSH を確かめる。起動 79 秒）。

## 残件 1（2026-11-05）: Rosetta

Lima の vz を写した。`VZMachine` が `vmOpts.vz.rosetta.enabled` のとき `VZLinuxRosettaDirectoryShare`（タグ `vz-rosetta`、AOT キャッシュは `/run/rosettad/rosetta.sock` の unix ソケット。Swift では `setCachingOptions(.unixSocket(…))`）を共有に足し、`Info` が `rosettaEnabled`/`rosettaBinFmt` を返して cidata の `LIMA_CIDATA_ROSETTA_*` になり、ゲストでは Lima の `05-rosetta-volume.sh`（Apache-2.0、そのまま `BootScripts` に同梱）がマウント・binfmt_misc・rosettad を設定する。Lima の vz は Rosetta が無いと `softwareupdate --install-rosetta` を自分で呼ぶが、HanaLima は呼ばない（ユーザー判断）: `availability` が `.notInstalled`／`.notSupported` ならログに案内して共有なしで起動する。開発機では `arch -x86_64 /usr/bin/true` が「Bad CPU type」で落ちる（Mac アプリ向けの Rosetta 2 は未導入）のに、`VZLinuxRosettaDirectoryShare.availability` は `.installed` を返し、ゲストは `vz-rosetta` をマウントして binfmt_misc に登録できた（`DriverRosettaEndToEndTests`、Alpine、起動 1 回）。Linux ゲスト向けの Rosetta の実行環境は macOS に同梱されているらしく、何もインストールしていない。最初の実行では binfmt が登録されず、原因は Lima の鍵が `binfmt`（小文字）なのを `binFmt` と読んでいたこと。作成画面の Rosetta のトグルは hanalima でも有効。

## 残件 2（2026-11-05）: `lima:` のネットワーク

- **socket_vmnet（`lima:shared/host/bridged`）**: Lima の `Config.Sock` と同じ `<paths.varRun>/socket_vmnet.<名前>`（`networks.yaml` の `paths.varRun`、既定 `/private/var/run/lima`）を、`socket:` と同じ `connectQemuStreamSocket` でつなぐ。デーモンは `limactl start` の `reconcile` が sudoers 経由で起動するので、ドライバーの `Start` の時点で待ち受けている。socket_vmnet が未導入なら `Validate` で断る。E2E は root のデーモンを起こすことになるので入れていない（`socket:` と同じ経路なので、手で `lima:shared` を付けて確かめる程度）。
- **user-v2**: Lima の共有 usernet。`FirstUsernetIndex` と同じ扱いで、最初の user-v2 を NIC 0 にし、自前の `limactl usernet` は起動しない。fd は `_networks/<名前>/<名前>_fd.sock` に socketpair の片側を渡し（NIC 0 と同じ `sendFileDescriptor`）、SSH の転送と IP の解決は `_ep.sock` の API、DNS はサブネットの 2 番目のアドレス（`usernet.GatewayIP`。`networks.yaml` の `gateway` は 1 番目を書いているが、usernet が答えるのは 2 番目）。2 つ目以降の user-v2 は追加の NIC。`usernet: false`（隔離）との併用は断る。`LimaNetworks` に `varRun`・ソケットの場所・ゲートウェイの計算を足した。E2E は `DriverLimaNetworksEndToEndTests`（Alpine、`lima:user-v2` だけ: 自前の usernet が無く、ゲストが 192.168.104.x を取り、DNS が引け、ゲートウェイに ping が通る）。
- **残件 3: スナップショットの RPC**（2026-11-05）: `CreateSnapshot`・`ApplySnapshot`・`DeleteSnapshot`・`ListSnapshots` を `DiskSnapshot`（アプリの VZ 用スナップショット、APFS のクローン）で実装した。`limactl snapshot` は `createConfiguredDriver` でドライバーにつなぐ: VM が動いていればそのドライバー（ソケットの再利用）、止まっていれば新しいプロセスを起動する。後者は `server.Stop` を呼ばず、limactl が終わってもドライバーが残るので、ドライバー側に「VM が無く、親が消えた（`getppid() == 1`）状態が 15 秒続いたら終了」の番犬を置いた（下の取り残しの件も同じ規則で片付く）。停止中だけ: 自分が VM を持っていれば断り、別プロセスでは `ha.pid` の生存で断る。`list` は QEMU の `info snapshots` と同じ列（ID・TAG・VM SIZE・DATE・VM CLOCK・ICOUNT）で、`--quiet` が 2 列目をタグとして読むため、タグは空白なしの 1 語に限る（アプリで付けた空白入りの名前は `--quiet` では最初の語だけ出る）。VM SIZE はクローンのフォルダの割り当てサイズ（共有ブロックも数える）。E2E は `DriverSnapshotEndToEndTests`（Alpine、3 回起動、約 2.5 分）。
- **残件 13: Lima 2.3 の `driver.proto` への追従**（2026-11-07、Lima 2.3.0）: 2.2.1 との差はスナップショットだけだった。`ListSnapshotsResponse` は文字列のフィールド 1 を欠番にし、ID・タグ・作成日時の `Snapshot` の配列（フィールド 2）になった。`ApplySnapshotRequest`・`DeleteSnapshotRequest` はフィールド 1 の名前が `tag` から `id` に変わった（番号は同じ）。`limactl snapshot apply/delete --tag` は一覧からタグを ID に引き直してから送る。ドライバーは ID に `DiskSnapshot` の UUID を返し、受け取った値をまず UUID として、次にタグとして引く。2.2.1 とも動くように、一覧の応答には従来の表をフィールド 1 の未知のフィールドとして添えた。SwiftProtobuf は未知のフィールドを外から足させないので、そのフィールドだけのバイト列を手で組み、デコードして残させている。確かめたこと: 2.2.1 で `DriverSnapshotEndToEndTests`。2.3.0 の公式バイナリと別の `LIMA_HOME` で、Alpine 3.23・3.24 の hanalima の VM の起動、ホスト鍵の記録、`snapshot create/list/list --quiet/list --json/apply --tag/apply --id/delete`、戻したあとの鍵の記録し直し。このとき別の不具合も見つかった。`LIMA_HOME` を `/private/tmp` の下に置くと NIC 0 がつながらない。`LimaMACAddress` がパスを `standardizedFileURL` で正規化しており、これが存在するフォルダの `/private` を落とすため、Lima とは違う MAC になっていた。Lima が渡したパスをそのまま使うように直した（`~/.lima` では起きない）。2.3 では最初の起動でゲストエージェントの「events closed unexpectedly」の警告が 10 秒おきに数回出るが、そのまま READY になる。
- **残件 8: ゲスト専用ネットワークの名前解決**（2026-11-05）: netd の DHCP がオプション 6（自分）と 15（検索ドメイン `hanalima`）を配り、netd の DNS がリースの名前（`lima-<名前>`）だけに答える（詳細は docs/02）。ドライバー側は、隔離（usernet なし）で `dns` が空なら最初のゲスト専用ネットワークの DNS を入れる。usernet が無いと Lima は Mac の `/etc/resolv.conf` のリゾルバ（LAN のルーターなど）を DNSAddresses にし、Alpine では cloud-init が起動のたびに `/etc/resolv.conf` へ書くので dhcpcd の resolv.conf（lima0 の DNS）が消えていた。Ubuntu は systemd-resolved がリンク別の DNS と検索ドメインで `lima-<名前>.hanalima` を引く（自分の素の名前は Lima の `06-etc-hosts.sh` が `/etc/hosts` に書くので DNS には行かない）。E2E は `GuestOnlyEndToEndTests`（vz・Alpine 2 台。usernet があると cloud-init の resolv.conf が残るので netd のサーバーに直接尋ねる）と `DriverIsolationEndToEndTests`（Ubuntu と Alpine の隔離 VM にゲスト専用 NIC を足し、リゾルバ経由で引く）。
- **残件 14: 古いヘルパーの移行**（2026-11-06）: netd が `networks.json` の自分の項目だけを decode するようにした（`NetworkStore.network(named:)`。単体テスト `NetworkStoreHelperReadTests`）。古い版のまま動いているヘルパー（`staleHelpers`: 登録先が現在のヘルパーでなく running）の VM には、ネットワークの保存・削除のときに「再起動が必要」の印を付け、帯の文言を「ヘルパーが古い版のまま」にする。動いているヘルパーへの SIGTERM は VM の NIC が切れるので行わない。
- **残件 12: HanaLima なしでも動く配り方**（2026-11-06）: `DriverInstaller`（LimaKit）がアプリの起動時に同梱のドライバーを `<prefix>/lib/lima/lima-driver-hanalima` に写す。prefix は limactl のあるフォルダの親（`/opt/homebrew/bin` → `/opt/homebrew`）で、Lima 2.2.1 の `usrlocal.LibexecLima` が `<prefix>/libexec/lima` と `<prefix>/lib/lima` を探す（Homebrew は `libexec` を自分用に予約しているので Lima 側が `lib/lima` を足した、lima-vm/lima#4295）。Cellar の中ではないので Lima の更新で消えない。ユーザー所有の prefix なので sudo は要らない。実機: 写したあと `limactl info` の `vmTypes` に `hanalima` が出て、`limactl list` の「vmType `hanalima` is not a registered driver」の警告が消えた。
- **残件 11: 新規作成の既定を hanalima に**（2026-11-06 ユーザー判断、12 を先に済ませたうえで）: 作成画面の既定を HanaLima のドライバーにし、作成画面・設定タブの「試験的」を外した。説明に「ターミナルの limactl からも使える」「HanaLima を入れていない Mac では起動できない」「VZ に戻すのは設定タブで 1 手順」を書いた。
- **取り残されるドライバー**: この回の E2E で 1 度、停止・削除のあとにドライバーのプロセス（アイドル、`NSApp.run` で待機）が残った。hostagent は終了時に `*.drv.pid` へ SIGTERM を送る（`server.Stop(force: false)`）が、それが届かなかったとみられる（手で SIGTERM を送るとすぐ終了した）。再現はしていないが、ドライバーに番犬を足した（最初は `ha.pid` の生存を見ていたが、残件 3 で「VM が無く、親プロセスが消えた」に改めた。Lima は起動ごとに新しいドライバーを起動するので、残っても使われない）。E2E は 10 秒の猶予のあとに pid ファイルとログを出す。

## 残件 10（2026-11-05）: 救出起動と ISO インストールをドライバーの hosted モードに

アプリ本体が VZ を抱えていた `HostedVM`（救出起動、インストーラー）を、`lima-driver-hanalima --hosted <dir> --cpus <n> --memory <bytes> [--iso] [--boot-image] [--helper] [--seed] [--no-cidata] [--headless] [--serial-log]` に置き換えた。gRPC は立てず、制御ソケット `hanalima-ctl.sock`（`status`・`openScreen`・`screenshot`・`stop`・`forceStop`）と pid ファイル `hanalima-hosted.pid`（`hanalima.pid` と分け、Lima が hanalima の VM と誤認しない）だけ。同じフォルダの二重起動は `hanalima-hosted.lock` の排他ロックで防ぐ。画面はドライバーのウインドウで、hosted ではウインドウを閉じると電源が切れる（Lima 配下では隠すだけ）。NIC 0 は usernet（Lima の MAC）なので、cidata が eth0 の DNS を 192.168.5.2 に固定していても名前解決が通る（VZ の NAT だった頃は通らないことがあった）。アプリ側は `HostedProcess` がドライバーを起動して制御ソケットを 1 秒おきに見るだけで、VM はアプリを終了しても動き続け、次の起動で `hanalima-hosted.pid`（`ps` のコマンド行が `--hosted <そのフォルダ>` のものに限る）と制御ソケットから再接続する（`reattachHostedBoots`。`pendingInstall` があればインストール、無ければ救出のセッション）。アプリ本体の virtualization の entitlement は不要になったが残している。E2E は `RescueEndToEndTests`（ヘッドレスで起動し、シリアルの `login:` か usernet の `wait_port` で 22 番を待って制御ソケットで止め、Lima で再起動）と `ISOInstallEndToEndTests`（無人インストール）。詳細は docs/07 §8、docs/03 §32。

## 残件 9（2026-11-05）: 隔離のプリセット

作成画面の「隔離した仮想マシンとして作る」は、ドライバー・NIC 0 なし（`usernet: false`）・ホームの共有なし・NIC 1 の候補はゲスト専用ネットワークだけ、をまとめて設定するトグル。Alpine や古い systemd のゲストは残件 6 の socat に網が要るので、「最初の 1 回だけ NIC 0 を付けて起動する」（`prepareFirstBoot`）を選ぶと usernet 付きで作り、記録（`hanalima-vm.json`）の `pendingIsolation` を見て、起動を終えて停止したら HanaLima が `usernet = false` を書く（`applyPendingIsolation`）。起動を終えたかは `ha.stdout.log` の `running` のイベントで見るので、作成しただけで起動していない VM は外さない。この 1 回の起動でプロビジョニング（apt・dnf・apk）も済ませられる。docs/06 §9 も参照。

## 検証済みのゲストと E2E（2026-11-06）

- ドライバーの E2E（`DriverEndToEndTests`、`HANALIMA_E2E_TEMPLATE` でゲストを変える）は Alpine・Ubuntu LTS・Fedora・Debian で通過（2026-11-06）。
- ドライバーに関わるスイート: `DriverEndToEndTests`（NIC・追加ディスク・ゲストエージェント・ポート転送・制御ソケット・シリアル）、`DriverMigrationEndToEndTests`（vz ⇄ hanalima）、`DriverRosettaEndToEndTests`、`DriverSnapshotEndToEndTests`（`limactl snapshot`）、`DriverLimaNetworksEndToEndTests`（`lima:user-v2`）、`DriverIsolationEndToEndTests`（隔離。ゲスト専用 NIC と DNS を Ubuntu と Alpine で）、`RescueEndToEndTests`、`ISOInstallEndToEndTests`（hosted モード）、`GuestOnlyEndToEndTests`（netd のゲスト専用ネットワーク）。

## 現在の残件（2026-11-06）

- 一時停止（`VZVirtualMachine.pause`／`saveMachineState`。Lima の状態との見せ方が先）。
- macOS ゲスト（`VZMacPlatformConfiguration`）。
- Alpine の追加ディスクの揺らぎ（Lima の `05-lima-disks.sh` と mdev の競合。Lima の vz でも起きる。upstream に報告するかは未定）。
- vsock 探索の設計メモ（段階 4: 起動中の探索がゲストエージェントの vsock を不安定にする件の整理）。
- 取り残されたドライバーの原因（hostagent の SIGTERM が届かない件。番犬で回避済み）。
