# Windows 11 のゲスト

2026-12-02 の記録。Lima 2.3 のテンプレート `windows-11` で、Apple Silicon の Mac に Windows 11（Arm64）の VM を作り、HanaLima から起動して使えるところまで進めた。手順は最後まで通ったが、途中で何か所か手作業が要った。この文書には、そのとき通った手順と、HanaLima と Lima に残る問題を書く。

## 1. 前提

Lima は Windows のゲストを 2.2 から試験的に扱っている。Windows を動かせるのは QEMU だけで、vz と HanaLima のドライバーでは起動しない。動くのは plain モードだけなので、次のものは使えない。

- フォルダの共有
- ポート転送（SSH のほかは無い）
- ゲストエージェント
- 起動のたびに走るプロビジョニング（PowerShell のものに限られる）

確かめた環境は次のとおり。

| 項目 | 値 |
|---|---|
| Mac | Apple Silicon（Mac16,11）、macOS 27.2.1 |
| Lima | 2.3.0（Homebrew） |
| QEMU | 11.1.3（Homebrew） |
| swtpm | 0.10.2（Homebrew） |
| ISO | Windows 11 Arm64、英語（米国）、ビルド 26300.9457 |
| VM | CPU 4、メモリ 8 GiB、ディスク 100 GiB |
| 入った OS | Windows 11 Pro |

## 2. 準備

### swtpm

テンプレートは既定で TPM を有効にし、TPM のエミュレーションに swtpm を使う。

```bash
brew install swtpm
```

TPM を使わない場合は、lima.yaml で `tpm: false` にする。Lima が Windows 11 の TPM の検査を回避する。

### ISO

Windows 11 の ISO は Lima が自動ではダウンロードしないので、Microsoft の Arm64 用のダウンロードページから入手する。

- https://www.microsoft.com/software-download/windows11arm64

言語は English (United States) を選ぶ。Lima は無人インストールの応答ファイル（autounattend.xml）を自分で作り、言語を `en-US` に固定している。日本語の ISO には `en-US` が入っていないので、インストーラーが応答ファイルの指定を満たせず、途中で止まる。日本語の表示は、インストールしたあとで言語パックを足せば使える。

テンプレートは、`images` に書かれた場所と名前のファイルだけを読む。Arm64 なら次の名前になる。

```
~/Downloads/Win11_25H2_English_Arm64_v2.iso
```

ダウンロードしたファイルの名前は版ごとに違う（今回は `Windows11_Client_arm64_en-us_26300_9457.iso`）ので、この名前に変える。名前の中の版と ISO の中身の版が違っていても問題ない。名前が合っていないと、作成が `failed to download … clonefile failed: no such file or directory` で止まる。

## 3. 作成

HanaLima の作成画面で、次のように選ぶ。

| 項目 | 値 | 理由 |
|---|---|---|
| テンプレート | Windows | Lima の `windows-11` |
| 仮想化方式 | QEMU | Lima の Windows は QEMU だけ。新規作成の既定は HanaLima のドライバーなので、切り替える |
| アーキテクチャ | この Mac と同じ（aarch64） | x86_64 はエミュレーションになり、実用にならない |
| CPU | 4 | インストールと更新が速く終わる |
| メモリ | 8 GiB | 最低要件の 4 GB では、更新とブラウザを同時に動かすと重い |
| ディスク | 100 GiB | インストール直後で 20〜30 GB を使い、更新で増える。qcow2 なので書いた分しか Mac の容量を使わない |

作業フォルダを選んでも、plain モードなので共有されない（`--mount-only` は付くが無視される）。

作成のときに、Lima はドライバーの ISO（virtio-win、約 700 MB）を fedorapeople.org からダウンロードする。2 台目からはキャッシュを使う。

## 4. 最初の起動で止まったところ

### swtpm のソケット

swtpm を入れた直後の最初の起動は、`swtpm socket … never appeared` で失敗した。Lima は swtpm を起動してから約 1 秒でソケットを探し、まだ無ければあきらめる。最初の起動は macOS がプログラムを検査するので遅れ、ソケットができたのはそのあとだった。2 回目からは 0.2 秒ほどでソケットができ、起動も通った。失敗したときは、残ったソケット（VM のフォルダの `swtpm.sock`）を消してから起動し直す。

### ディスクの選択

無人インストールが、インストール先のディスクを選ぶ画面で止まり、ディスクの一覧が空だった。VM のディスクは virtio のディスクで、Windows のインストーラーはそのドライバーを持っていない。

Lima の応答ファイルは、virtio-win の CD が `E:` にあると決め打ちして、`E:\viostor\w11\arm64` などからドライバーを読むように書いている。ところが、インストーラーの中では virtio-win の CD が `D:` だった（インストールのあとは `E:` になる）。そのため、ディスク、NIC、入力のドライバーがどれも読み込まれなかった。

ディスクのドライバーを手で読ませれば先へ進める。マウスもまだ動かないので、キーボードで操作する。

1. 「Load Driver」（Alt+L）、続けて「Browse」を押す
2. ツリーで virtio-win の CD を選び、→ で開く。`viostor` › `w11` › `ARM64` へ進み、Enter を押す
3. 一覧の「Red Hat VirtIO SCSI controller」を ↓ で選び（選ばないと「Install」が押せない）、Alt+I を押す
4. ディスクの選択に戻ったら「Drive 0 Unallocated Space」を選び、Alt+N で進める

ここから先は、応答ファイルがユーザーの作成までを進めた。インストールの画面では「Cancel」にフォーカスがあるので、Enter やスペースを押すと中止される。

### HanaLima の「起動に失敗しました」

デスクトップが出たあとで、HanaLima は `did not receive an event with the running status` を出した。Lima は SSH が通ったら準備完了とするが、この時点では Windows に sshd が入っていない（次の節）。VM と QEMU は動いたままで、`limactl list` でも Running だった。止めずに次の節へ進めばよい。2026-12-29 からは、このとき「起動に失敗しました」とは出さず、VM が動いていることを帯で知らせる（docs/04）。

## 5. インストールのあとで直すこと

### ドライバー

インストールのときに読み込んだのはディスクのドライバーだけなので、ネットワークとマウスが使えない。管理者の PowerShell で、virtio-win の CD から Windows 11 の Arm64 用のドライバーをまとめて入れる。CD のドライブ文字は `Get-Volume` で確かめる（今回は `E:`）。

```powershell
Get-ChildItem E:\ -Recurse -Filter *.inf | ? FullName -like '*\w11\ARM64\*' | % { pnputil /add-driver $_.FullName /install }
```

QEMU の画面には Mac のクリップボードが届かないので、手で打つ。

### OpenSSH

最初のサインインのときに、Lima の `first_logon.ps1`（cidata の CD、今回は `F:`）が次のことを順に行う。

1. ユーザーのパスワードをランダムな値に変え、`%USERPROFILE%\password.txt` に書く
2. GitHub から Win32-OpenSSH をダウンロードしてハッシュを確かめ、入れる
3. ファイアウォールを開け、Lima の公開鍵を `C:\ProgramData\ssh\administrators_authorized_keys` に置く
4. プロビジョニングの仕組みを入れ、準備完了の印（`C:\ProgramData\Lima\lima-boot-done.txt`）を書く

NIC のドライバーが無いと 2 のダウンロードで失敗し、そこで終わる。記録は `%USERPROFILE%\lima-setup.log` に残り、`OpenSSH SHA256 verification failed`（Actual が空）と出ていた。ドライバーを入れたあとで走らせ直すと、最後まで通った。

```powershell
powershell -ep bypass -f F:\first_logon.ps1
```

走らせ直すとパスワードも新しい値に変わるので、`password.txt` を読み直す。これで Mac から SSH で入れるようになり、`limactl shell <名前>` が使える。VM を起動し直せば、Lima も準備完了まで進む。

パスワードは、Windows の「設定」の Accounts › Sign-in options で変えられる。Mac からなら次のようにする。

```bash
limactl shell <名前> net user <ユーザー> '<新しいパスワード>'
```

キーボードは US 配列として扱われる（応答ファイルの `InputLocale` が `en-US`）。JIS のキーボードでは記号の位置が違うので、日本語のキーボードを足すまでは英数字のパスワードにしておく。

### Mac からのコマンド

`limactl shell` は、引数をつなげて Windows に渡すときに引用符を外す。空白を含む引数（`"HKLM\…\Terminal Server"` など）は 2 つに分かれ、`reg` は `Invalid key name` で失敗した。コマンド全体を引用して `ssh` に渡せば通る。

```bash
ssh -F ~/.lima/<名前>/ssh.config lima-<名前> 'reg query "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" /v fDenyTSConnections'
```

## 6. 画面

QEMU の画面は小さなウインドウで、Windows の設定にも解像度の選択肢が無い。

- Lima は Arm の Windows の画面に QEMU の `ramfb` を使う。Windows はこれを基本ディスプレイ アダプターとして扱い、UEFI が起動のときに決めた解像度をそのまま使う。
- `ramfb` には、QEMU のオプションで解像度を指定する項目が無い（`-device ramfb,help`）。
- UEFI の設定画面で解像度を変えても、この VM には UEFI の変数の領域が付いていない（pflash はコードだけ）ので、VM を止めると戻る。

QEMU のメニューの View › Zoom To Fit をオンにすると、ウインドウを広げて拡大できる。ただし引き伸ばすだけで、文字はぼやける。

実用になったのはリモートデスクトップだった。Windows 11 Pro が入るので、リモートデスクトップのサーバーが使える。解像度を選べ、Mac とのクリップボードとフォルダの共有も使える。

1. リモートデスクトップを有効にし、ファイアウォールの規則を開ける。

   ```bash
   ssh -F ~/.lima/<名前>/ssh.config lima-<名前> 'reg add "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" /v fDenyTSConnections /t REG_DWORD /d 0 /f'
   ```

   ```bash
   ssh -F ~/.lima/<名前>/ssh.config lima-<名前> 'netsh advfirewall firewall set rule group="remote desktop" new enable=Yes'
   ```

2. plain モードではポート転送が無いので、SSH のトンネルを張る。このコマンドは、つないでいる間は動かしたままにする。

   ```bash
   ssh -F ~/.lima/<名前>/ssh.config -N -L 13389:127.0.0.1:3389 lima-<名前>
   ```

   `-N` を付けても、Windows のコマンドプロンプトが出た（Win32-OpenSSH の振る舞いと思われるが、確かめていない）。トンネルは張れているので、そのタブには何も打たない。`exit` を打つとトンネルも切れる。SSH のポートは起動のたびに変わるが、`ssh.config` から読むので同じコマンドでよい。

3. Mac のリモートデスクトップのクライアント（Microsoft が Mac App Store で配っているもの）で、接続先を `127.0.0.1:13389` にしてつなぐ。解像度は 1920×1080 にできた。フォルダの転送で Mac のフォルダを足すと、Windows からは `\\tsclient\<名前>` で開ける。

リモートデスクトップでサインインしている間、QEMU の画面はロック画面になる。

## 7. 残っている問題

Lima は Windows のゲストを 2.2 から試験的な機能として扱っている（[Lima の文書](https://lima-vm.io/docs/usage/guests/windows/)）。文書には「Windows 11 の起動はときどき失敗するので、そのときは VM を消して最初から作り直す」とある。今回つまずいた点も、この範囲に入る。そこで HanaLima では、Windows のための仕組みを足さず、次の小さな手当てにとどめる。

- **起動の結果の表示**（2026-12-29 に済み）: VM が動いたまま準備完了に至らないとき、「起動に失敗しました」とだけ出ていた。いまは、VM が動いていることと、確かめている項目を帯で示し、ログと停止のボタンを置く。Linux のゲストでも同じ表示になる（docs/04）。Windows のゲストではまだ確かめていない。
- **作成画面**: Windows のテンプレートを選んだら仮想化方式を QEMU に切り替え、Lima の試験的な機能であることを 1 行示す。ISO の名前や言語の注意は、Lima のテンプレートと文書に任せる。
- **`sh -s` を使う機能**: OS の表示（docs/20）と今すぐ実行は、Windows では動かない。Windows の VM ではこれらを出さない。

リモートデスクトップのトンネルを HanaLima が張る案は採らない。手順は 6 章に書いたとおりで足りる。

Lima の側で気づいた点と、関係する issue は次のとおり。新しい issue は立てていない。

- autounattend.xml の `DriverPaths` が、virtio-win の CD を `E:` と決め打ちしている。今回の ISO では、インストーラーの中で `D:` だった。新しい ISO で応答ファイルがうまく効かない件（[lima-vm/lima#5759](https://github.com/lima-vm/lima/issues/5759)）と同じ根の可能性がある。
- 画面が 800×600 に固定される件は [lima-vm/lima#5278](https://github.com/lima-vm/lima/issues/5278) で扱われている。
- swtpm のソケットを約 1 秒しか待たない。
- `limactl shell` が Windows に渡す引数の引用符を外す。
