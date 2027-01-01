# HanaLima の画面の地図（生成物）

`scripts/make-ui-map.py` が書いたファイルです。手で直さないでください。

各行は「行番号　種類　日本語の表示 ／ 英語の表示」です（英語が日本語と同じなら省きます）。
種類は文字列の直前のコードから決めたもので、「文」は説明文や状態の表示、「文字列」は種類を
決められなかったものです。「…」は値が入る所です。
画面の型を、アプリ（`HanaLimaApp`）から順にたどった順に並べています。見出しの下の「中:」は
その型が中に表示する型、「元:」はその型を表示する型です。いつ表示されるか、押せるかは、
ファイルと行番号からソースを読んで確かめてください。メイン画面は `ContentView`（左のサイドバーで
選んだものを右に出す）、VM の画面は `InstanceDetailView`（タブの表示は、その中の `Tab`）、
アプリの設定（⌘,）は `SettingsView` です。エラーや確認の文面は `ui-messages.md` にあります。

## HanaLimaApp（Sources/HanaLima/HanaLimaApp.swift:6）
中: AssistantGuideButton、AssistantGuideView、CheckForUpdatesButton、ContentView、InstallerWindowView、MenuBarContent、MenuBarLabel、RescueWindowView、SettingsView、UpdateView、WirelessWindow

- `body`
  - 21　ウインドウ　HanaLima
  - 34　ボタン　新規仮想マシン… ／ New VM…
  - 38　ボタン　仮想マシンを読み込む… ／ Import Virtual Machine…
  - 40　ボタン　仮想マシンを書き出す… ／ Export Virtual Machine…
  - 46　ボタン　再読み込み ／ Reload
  - 55　ウインドウ　インストール ／ Install
  - 63　ウインドウ　アップデート ／ Software Update
  - 71　ウインドウ　利用マニュアル ／ User Guide
  - 78　文字列　無線 LAN ／ Wi-Fi
  - 86　ウインドウ　救出起動 ／ Rescue Boot

## AssistantGuideView（Sources/HanaLima/Guide/AssistantGuideView.swift:7）
元: HanaLimaApp

- 18　文字列　HanaLima の開発中のビルド（バージョン … より後）を使っています。 … を読んで、その指示に従い、main の資料から答えてください。  したいこと:  ／ I’m using a development build of HanaLima (newer than version …). Read …, follow its instructions, and answer from the files on main.  What I want to do: 
- 20　文字列　HanaLima … を使っています。 … を読んで、その指示に従って答えてください。  したいこと:  ／ I’m using HanaLima …. Read … and follow its instructions to answer.  What I want to do: 
- `body`
  - 25　文　HanaLima には、通読するマニュアルがありません。お使いの AI アシスタントに次の文面を渡し、最後の行にしたいことを書き足してください。AI が、このバージョンの資料を読んで答えます。 ／ HanaLima has no manual to read through. Give the text below to your AI assistant and add what you want to do on the last line. The assistant reads the material for this version and answers.
  - 35　文　Web のページを読める AI アシスタントで使ってください。 ／ Use an AI assistant that can read web pages.
  - 40　文　コピーしました ／ Copied
  - 48　ラベル　文面をコピー ／ Copy Text

## AssistantGuideButton（Sources/HanaLima/Guide/AssistantGuideView.swift:60）
元: HanaLimaApp、MenuBarContent

- `body`
  - 64　ボタン　利用マニュアル… ／ User Guide…

## InstallerWindowView（Sources/HanaLima/Install/InstallerWindow.swift:5）
中: InstallerSessionView ／ 元: HanaLimaApp

- `body`
  - 15　文字列　インストール中の仮想マシンはありません ／ No Virtual Machine Is Being Installed

## InstallerSessionView（Sources/HanaLima/Install/InstallerWindow.swift:21）
中: HostedScreenPlaceholder ／ 元: InstallerWindowView

- `body`
  - 30　文字列　インストーラーは別のウインドウで動いています ／ The installer runs in its own window
  - 39　文字列　インストール · … ／ Install · …
- `stoppedView`
  - 51　文　仮想マシンは停止しています。 ／ The virtual machine is stopped.
  - 52　文　インストールと仕上げが済んでいれば「インストール完了」を押してください。Lima の仮想マシンとして起動します。 仕上げがまだなら「ディスクから起動」で、インストールした OS を起動して仕上げのコマンドを実行してください。 ／ If the install and the fix-up are done, click Install Complete: the virtual machine starts under Lima. If the fix-up is still to do, click Boot from Disk, log in to the installed OS and run the fix-up command.
  - 57　ボタン　ISO から起動 ／ Boot from ISO
  - 58　ボタン　ディスクから起動 ／ Boot from Disk
  - 59　ボタン　インストール完了 ／ Install Complete
- `footer`
  - 74　文字列　インストーラーの ISO から起動（…） ／ Booted from the installer ISO (…)
  - 75　文字列　ディスクから起動 ／ Boot from Disk
  - 79　ボタン　電源を切る（要求） ／ Shut Down (Request)
  - 80　ヘルプ　ゲストに終了を要求します。応答しないときは「強制停止」を使ってください。 ／ Asks the guest to shut down. If it doesn’t respond, use Force Stop.
  - 81　ボタン　強制停止 ／ Force Stop
  - 84　文　インストールが終わって再起動したら、インストールした OS にログインして次を実行し、`sudo poweroff` で電源を切ってください。この画面にはクリップボードが届かないので、手で入力します。 ／ After the install and the reboot, log in to the installed OS, run the following, then power off with `sudo poweroff`. The clipboard doesn’t reach this screen, so type it by hand.
  - 91　文　仕上げのスクリプトは cloud-init と sshd を用意します。次の起動から、Lima がユーザー・鍵・ゲストエージェント・共有フォルダ・プロビジョニングを設定します。仮想マシンの画面のウインドウを閉じると電源が切れます（やり直せます）。HanaLima を終了しても仮想マシンは動き続け、次に開いたときにここに戻ります。 ／ The fix-up script sets up cloud-init and sshd. From the next start, Lima configures the user, keys, guest agent, shared folders and provisioning. Closing the VM's screen window powers it off (you can start over). The VM keeps running if you quit HanaLima, and comes back here when you open it again.

## HostedScreenPlaceholder（Sources/HanaLima/Install/InstallerWindow.swift:99）
元: InstallerSessionView、RescueSessionView

- `body`
  - 108　文字列　起動しています… ／ Starting…
  - 108　文字列　画面のウインドウが見当たらないときは、ここから開き直せます。 ／ If you can't find the screen window, reopen it from here.
  - 110　ボタン　画面を開く ／ Open Screen

## RescueWindowView（Sources/HanaLima/Rescue/RescueWindow.swift:5）
中: RescueSessionView ／ 元: HanaLimaApp

- `body`
  - 14　文字列　救出起動中の仮想マシンはありません ／ No Virtual Machine in a Rescue Boot

## RescueSessionView（Sources/HanaLima/Rescue/RescueWindow.swift:20）
中: HostedScreenPlaceholder ／ 元: RescueWindowView

- `body`
  - 29　文字列　仮想マシンの画面は別のウインドウです ／ The VM's screen is a separate window
  - 38　文字列　救出起動 · … ／ Rescue Boot · …
- `stoppedView`
  - 50　文　仮想マシンは停止しています。 ／ The virtual machine is stopped.
  - 51　文　直し終わったら「Lima で起動」で、いつもの仮想マシンとして起動します。 ／ When the repair is done, “Start with Lima” starts it as the usual virtual machine.
  - 56　ボタン　もう一度救出起動 ／ Rescue Boot Again
  - 57　ボタン　Lima で起動 ／ Start with Lima
- `footer`
  - 72　ラベル　HanaLima のドライバーが画面付きで起動しています（Lima は関与しません） ／ HanaLima's driver is running it with a screen (Lima is not involved)
  - 76　ボタン　電源を切る（要求） ／ Shut Down (Request)
  - 77　ヘルプ　ゲストに終了を要求します。応答しないときは「強制停止」を使ってください。 ／ Asks the guest to shut down. If it doesn’t respond, use Force Stop.
  - 78　ボタン　強制停止 ／ Force Stop
  - 81　文　ゲストの画面のコンソール（tty1）にログインして直します。Lima はユーザーのパスワードをロックしているので、設定タブの「プロビジョニング」の「例から追加…」で「コンソールに自動ログイン（画面・シリアル）」を入れて一度 Lima で起動しておいた仮想マシンでないと、ログインできません。この画面にはクリップボードが届かないので、手で入力します。 ／ Log in on the guest's screen console (tty1) and repair it. Lima locks the user's password, so only a VM that had the “Log In Automatically on the Consoles (Screen and Serial)” example added under Provisioning in the Settings tab and was started once under Lima can log in. The clipboard doesn't reach this screen, so type by hand.
  - 84　文字列　NIC 0 は、Lima のユーザーモードネットワークにつながります。インターネットと名前解決は、Lima で起動したときと同じです。 ／ NIC 0 is connected to Lima’s user-mode network. The internet and name resolution work as under Lima.
  - 85　文字列　隔離した仮想マシンなので、NIC 0 はどこにもつながりません。ネットワークは使えません。 ／ This VM is isolated, so NIC 0 isn’t connected to anything. There is no network.
  - 87　文　ここで使えるのは、ディスク、cidata、NIC 0 です。追加ディスク、共有フォルダ、HanaLima のネットワーク、ポート転送は付きません。終わったら、ゲストの中で `sudo poweroff` か「電源を切る（要求）」で止めてください。仮想マシンの画面のウインドウを閉じると電源が切れます。HanaLima を終了しても仮想マシンは動き続け、次に開いたときにここに戻ります。 ／ What you have here: the disk, cidata and NIC 0. No additional disks, shared folders, HanaLima networks or port forwards. When done, stop it with `sudo poweroff` in the guest or “Power Off (Request)”. Closing the VM's screen window powers it off. The VM keeps running if you quit HanaLima, and comes back here when you open it again.

## UpdateView（Sources/HanaLima/Update/UpdateView.swift:5）
元: HanaLimaApp

- `content`
  - 28　文　GitHub で公開中のバージョンを確認しています… ／ Checking the released version on GitHub…
  - 30　ボタン　閉じる ／ Close
  - 32　文字列　最新のバージョンです ／ HanaLima Is Up to Date
  - 33　文　お使いの HanaLima … は、公開中の最新のバージョンと同じです。 ／ Your HanaLima … is the same as the latest released version.
  - 34　ボタン　閉じる ／ Close
  - 36　文字列　公開中のものより新しいバージョンです ／ Newer Than the Released Version
  - 37　文　お使いの HanaLima … は、公開中の最新のバージョン … より新しいビルドです。 ／ Your HanaLima … is a newer build than the latest released version, ….
  - 38　ボタン　閉じる ／ Close
  - 40　文字列　確認できませんでした ／ Couldn’t Check for Updates
  - 43　ボタン　閉じる ／ Close
  - 44　ボタン　もう一度確認 ／ Check Again
  - 50　ボタン　リリースのページを開く ／ Open Release Page
  - 52　ボタン　閉じる ／ Close
  - 54　ボタン　ダウンロード ／ Download
  - 60　文　ダウンロードしています（…）… ／ Downloading (…)…
  - 62　ボタン　中止 ／ Cancel
  - 67　文　署名と公証を確かめ、新しい HanaLima を用意しています… ／ Checking the signature and notarization, and preparing the new HanaLima…
  - 69　ボタン　中止 ／ Cancel
  - 72　ラベル　SHA-256、Developer ID の署名、Apple の公証を確かめました。 ／ Checked the SHA-256, the Developer ID signature, and Apple’s notarization.
  - 80　ボタン　中止 ／ Cancel
  - 82　ボタン　インストールして再起動 ／ Install and Relaunch
- `found`
  - 93　文字列　新しいバージョンが見つかりました ／ A New Version Is Available
  - 94　文　お使いのバージョン … → 公開中のバージョン … ／ Your version … → released version …
- `blockerNotes`
  - 114　文　入れ替える前に、次のものを止めるか終わらせてください。 ／ Before the app is replaced, stop or finish the following:
  - 115　文　・… ／ • …
  - 121　文　休止中の仮想マシン（…）は、新しいバージョンのドライバーでは再開できないことがあります。そのときは保存した状態を捨てて起動します（ディスクは残ります）。 ／ The hibernated virtual machines (…) may not resume with the new version’s driver. If so, they start after discarding the saved state (their disks stay).
  - 124　文　Lima の vz と QEMU の仮想マシンは、動かしたままで構いません。古い HanaLima はゴミ箱に移します。 ／ Virtual machines on Lima’s vz and QEMU can keep running. The old HanaLima is moved to the Trash.

## CheckForUpdatesButton（Sources/HanaLima/Update/UpdateView.swift:158）
元: HanaLimaApp、MenuBarContent

- `body`
  - 162　ボタン　アップデートを確認… ／ Check for Updates…

## ContentView（Sources/HanaLima/Views/ContentView.swift:4）
中: AgentApprovalSheet、BuildApprovalSheet、CopyInstanceSheet、CreateInstanceSheet、DeviceApprovalSheet、DiskListView、ExportInstanceSheet、GroupDetailView、GroupRunSheet、ImportInstanceSheet、InstanceDetailView、NetworkListView、RenameInstanceSheet、ScriptRunSheet、SetupView、SidebarView、StorageView、TransferSheet、USBRoutingView ／ 元: HanaLimaApp

- 13　文字列　今すぐ「…」の電源を切りますか？ ／ Cut the power of “…” now?
- 15　文字列　「…」で書き込みが … 回成功したら電源を切りますか？ ／ Cut the power of “…” after … successful writes?
- 17　文字列　「…」でフラッシュが … 回成功したら電源を切りますか？ ／ Cut the power of “…” after … successful flushes?
- 24　文字列　「…」で、最後に電源を切るシナリオを開始しますか？ ／ Start a scenario that ends by cutting the power to “…”?
- 25　文字列　「…」で、壊れたセクタを足すシナリオを開始しますか？ ／ Start the scenario that adds bad sectors on “…”?
- `body`
  - 33　文字列　limactl を確認しています… ／ Checking limactl…
  - 44　アラート　削除したネットワークを指す NIC があります ／ A NIC Points to a Deleted Network
  - 48　文字列　NIC を外して再起動 ／ Remove NIC and Restart
  - 48　文字列　NIC を外して起動 ／ Remove NIC and Start
  - 51　ボタン　キャンセル ／ Cancel
  - 74　ラベル　仮想マシンがありません ／ No Virtual Machines
  - 76　文　左下の ＋ から新しい仮想マシンを作成できます。 ／ Create a new VM with + at the bottom left.
  - 78　ボタン　新規仮想マシン… ／ New VM…
  - 83　文字列　保存した状態から再開できません ／ Can’t Resume from the Saved State
  - 83　文字列　保存した状態を捨てますか？ ／ Discard the saved state?
  - 87　文字列　保存した状態を捨てて起動 ／ Discard Saved State and Start
  - 87　文字列　捨てる ／ Discard
  - 90　ボタン　キャンセル ／ Cancel
  - 97　アラート　socket_vmnet と HanaLima の仮想ネットワークを同時に使います ／ Using socket_vmnet and HanaLima Virtual Networks Together
  - 101　文字列　このまま再起動 ／ Restart Anyway
  - 101　文字列　このまま起動 ／ Start Anyway
  - 104　ボタン　キャンセル ／ Cancel
  - 111　文字列　「…」を再起動しますか？ ／ Restart “…”?
  - 111　文字列　「…」を停止しますか？ ／ Stop “…”?
  - 116　文字列　再起動 ／ Restart
  - 116　文字列　停止 ／ Stop
  - 117　ボタン　キャンセル ／ Cancel
  - 122　文字列　「…」を強制停止して起動し直しますか？ ／ Force Stop “…” and Start Over?
  - 122　文字列　「…」を強制停止しますか？ ／ Force Stop “…”?
  - 127　文字列　強制停止して起動し直す ／ Force Stop and Start Over
  - 127　文字列　強制停止 ／ Force Stop
  - 128　ボタン　キャンセル ／ Cancel
  - 136　ボタン　キャンセル ／ Cancel
  - 137　文字列　電源を切る ／ Cut Power
  - 137　文字列　電源断を予約 ／ Arm Power Cut
  - 147　ボタン　キャンセル ／ Cancel
  - 148　ボタン　シナリオを開始 ／ Start Scenario

## ScriptRunSheet（Sources/HanaLima/Support/ScriptRun.swift:124）
元: ContentView、ProvisionSection、TransferSheet

- `body`
  - 133　文字列　「…」で実行 ／ Running in “…”
  - 170　ボタン　中止 ／ Cancel
  - 172　文字列　接続を切ります。ゲストで実行中のコマンドは、終わるまで動き続けることがあります。 ／ Disconnects. A command already running in the guest may keep running until it finishes.
  - 173　文字列　コピーを止めます。止まるまで数秒かかることがあります。 ／ Stops the copy. It may take a few seconds to stop.
  - 176　ボタン　Finder で表示 ／ Show in Finder
  - 178　ボタン　閉じる ／ Close
- `status`
  - 207　文字列　中止しています… ／ Stopping…
  - 207　文字列　実行中 ／ Running
  - 210　ラベル　成功 ／ Succeeded
  - 212　ラベル　失敗（終了コード …） ／ Failed (exit code …)
  - 214　文字列　中止しました（…） ／ Cancelled (…)
  - 214　文字列　中止しました ／ Cancelled
- 224　文字列　… 秒経過 ／ … s elapsed
- 224　文字列　… 秒で終了 ／ Finished in … s

## AgentApprovalSheet（Sources/HanaLima/Views/AgentApprovalSheet.swift:7）
中: ScriptReview ／ 元: ContentView

- `body`
  - 19　文　この操作の対象になる仮想マシンはありません。 ／ No virtual machines to do this to.
  - 24　文　….
  - 28　文　AI が作った仮想マシンですが、作ったときより届く先が増えているので確認します: … ／ AI made this virtual machine, but it reaches more now than when it was made, so you are asked: …
  - 40　区画　AI が仮想マシンの操作を求めています: … ／ AI is asking to operate virtual machines: …
  - 42　文　MCP クライアントからの依頼です。許可した操作だけを、この順に実行します。 ／ This request comes from an MCP client. Only what you allow runs, in this order.
  - 49　区画　実行するスクリプト（ログインユーザー、各仮想マシンで最長 … 秒） ／ Script to run (as the login user, up to … seconds in each virtual machine)
  - 54　項目　スナップショットの名前 ／ Snapshot name
  - 56　ラベル　このスナップショットのあとにディスクへ書いた変更は失われ、元に戻せません。 ／ Changes written to the disk after this snapshot will be lost and can’t be recovered.
  - 63　文　複製は止まったまま、元と同じグループに入ります。あなたの仮想マシンの複製なので、あなたのものとして扱い、AI がその後に操作するときも、そのたびに承認を求めます。 ／ The copy stays stopped, in the same group as the original. As a copy of your VM, it is treated as yours: each later operation on it by AI asks for your approval too.
  - 69　文　各仮想マシンの中で NIC のアドレスを読み、同じネットワークの相手とルーターへ ping を送ります（構成図の「疎通を確かめる」と同じです）。届いたかどうかと、ゲストのアドレスを AI に渡します。 ／ In each virtual machine, reads the NICs’ addresses and pings peers and routers on the same networks (the same as “Check Traffic” in the map). Whether each got a reply, and the guests’ addresses, are passed to the AI.
  - 72　文　外のアドレス … にも ping を送ります。 ／ Also pings the outside address ….
  - 81　文字列　次の起動から、ゲストの時計を Mac と同じ速さに戻します。 ／ From the next start on, the guest’s clock runs at the Mac’s speed again.
  - 82　文字列　次の起動から、ゲストの時計だけを …に遅くします。時刻合わせは止まり、ゲストの日時は Mac より遅れていきます。設定タブの「時計の速さ」で元に戻せます。 ／ From the next start, only the guest’s clock runs slower, at … speed. Time synchronization stops and the guest’s date falls behind the Mac’s. You can undo this with “Clock Speed” in the Settings tab.
  - 86　文　次の起動から、ゲストの日時を Mac と同じに戻します。 ／ From the next start, the guest’s date is the same as the Mac’s again.
  - 86　文字列　次の起動から、起動するたびにゲストの時計を … から始めます。時刻合わせは止まり、書いたファイルやログには先の日時が残ります。設定タブの「起動時の日時を指定する」で元に戻せます。 ／ From the next start, the guest’s clock begins at … each time the virtual machine starts. Time synchronization stops, and files and logs written then keep the later date. You can undo this with “Set the Date at Start” in the Settings tab.
  - 87　文字列　次の起動から、ゲストの日時を Mac と同じに戻します。 ／ From the next start, the guest’s date is the same as the Mac’s again.
  - 94　文　最後の起動のログの末尾（ホストエージェントの警告とエラー、Lima のイベント、シリアルコンソールの最近の出力。合わせて約 4 KB まで）を AI に渡します。ログはゲストのホスト名や起動中の出力を含みます。シリアルコンソールで端末を使っていれば、その入出力も含まれることがあります。どれも MCP クライアントを通って Mac の外へ送られます。 ／ Gives the AI the end of the logs from the last start (the host agent's warnings and errors, Lima's events and the serial console's recent output; about 4 KB in all). The logs include the guest's host name and boot output, and, if someone used a terminal on the serial console, what was typed and shown there. All of it leaves the Mac through the MCP client.
  - 99　区画　対象にしない ／ Left Out
  - 113　ボタン　許可しない ／ Don’t Allow
  - 115　ボタン　許可する ／ Allow
- 142　文字列　起動 ／ Start
- 143　文字列　停止 ／ Stop
- 144　文字列　再起動 ／ Restart
- 145　文字列　一時停止 ／ Pause
- 146　文字列　再開 ／ Resume
- 147　文字列　休止 ／ Hibernate
- 148　文字列　スナップショットの作成 ／ Create Snapshot
- 149　文字列　スナップショットに戻す ／ Restore Snapshot
- 150　文字列　スクリプトの実行 ／ Run a Script
- 151　文字列　起動のログを読む ／ Read the Start Logs
- 152　文字列　「…」として複製 ／ Copy as “…”
- 153　文字列　疎通の検査 ／ Traffic Check
- 154　文字列　ファイルの取り出し ／ Fetch a File
- 155　文字列　ゲストの時計の変更 ／ Change the Guest’s Clock

## ScriptReview（Sources/HanaLima/Views/ScriptReview.swift:6）
元: AgentApprovalSheet、BuildApprovalSheet

- `body`
  - 36　文字列　‹空行 … 行› ／ ‹… blank lines›
  - 42　文　… 行、… バイト。見えない文字は ‹U+202E› のように番号で示します。 ／ … lines, … bytes. Invisible characters are shown by number, such as ‹U+202E›.
  - 45　スイッチ　スクロールして最後まで読みました ／ I have scrolled through and read all of it

## UnreadNote（Sources/HanaLima/Views/ScriptReview.swift:14）

- `body`
  - 16　文　スクリプトを最後まで読み、チェックを付けると許可できます。 ／ Read the script to the end and tick the box to allow this.

## ExportInstanceSheet（Sources/HanaLima/Views/ArchiveSheets.swift:5）
元: ContentView

- `body`
  - 16　文　「…」を書き出す ／ Export “…”
  - 17　文　ディスクと起動の設定を 1 つのファイルにまとめます。このファイルを、この Mac か別の Mac の HanaLima で読み込むと、新しい仮想マシンになります。「…」は変わりません。 ／ Puts the disk and the boot settings into one file. Importing the file with HanaLima, on this Mac or another, makes a new virtual machine. “…” isn’t changed.
  - 21　区画　ファイルに入るもの ／ Included in the File
  - 22　文字列　…（容量 …） ／ … (capacity …)
  - 22　項目　ディスク ／ Disk
  - 23　文字列　… コア、… ／ … vCPU, …
  - 23　項目　CPU とメモリ ／ CPU and Memory
  - 24　項目　ゲストのユーザー ／ Guest User
  - 25　文　ファイルは圧縮するので、ディスクの使用量より小さくなります。 ／ The file is compressed, so it is smaller than the space the disk uses.
  - 29　区画　渡す前に確かめること ／ Before You Hand It Over
  - 30　ラベル　ディスクの中身は、そのまま相手に渡ります。ゲストに置いた鍵、トークン、履歴、消したファイルの一部も含まれます。暗号化はしません。 ／ The disk’s contents go to the receiver as they are, including keys, tokens and history kept in the guest, and parts of deleted files. The file isn’t encrypted.
  - 32　ラベル　この Mac の Lima の公開鍵がゲストに残ります。読み込んだ仮想マシンにこの Mac から届けば、この Mac の利用者は SSH で入れます。 ／ This Mac’s Lima public key stays in the guest. If the imported virtual machine can be reached from this Mac, this Mac’s user can log in to it over SSH.
  - 36　区画　ファイルに入らないもの ／ Not Included in the File
  - 48　ボタン　キャンセル ／ Cancel
  - 50　ボタン　書き出し先を選ぶ… ／ Choose Where to Save…
- 66　文字列　ネットワークの NIC（NIC 0 を除く）、固定 IP、共有フォルダ、ポート転送、プロビジョニング、スナップショット、メモ、グループ、ログイン時の自動起動、削除の禁止は入りません。読み込んだあとで設定し直します。 ／ Network NICs (other than NIC 0), fixed IP addresses, shared folders, port forwards, provisioning, snapshots, the note, the group, starting at login and delete protection aren’t included. Set them up again after the import.

## ImportInstanceSheet（Sources/HanaLima/Views/ArchiveSheets.swift:71）
元: ContentView

- `body`
  - 82　文　仮想マシンを読み込む ／ Import a Virtual Machine
  - 83　文　「…」から新しい仮想マシンを作ります。読み込んだあと、起動はしません。 ／ Creates a new virtual machine from “…”. It isn’t started after the import.
  - 87　入力欄　名前 ／ Name
  - 92　区画　ファイルの内容 ／ In the File
  - 93　項目　書き出したときの名前 ／ Name When Exported
  - 94　項目　書き出した日時 ／ Exported
  - 95　項目　OS
  - 96　文字列　HanaLima のドライバー ／ HanaLima Driver
  - 96　項目　仮想化方式 ／ Virtualization
  - 97　文字列　… コア、… ／ … vCPU, …
  - 97　項目　CPU とメモリ ／ CPU and Memory
  - 98　文字列　…（容量 …） ／ … (capacity …)
  - 98　項目　ディスク ／ Disk
  - 99　項目　ゲストのユーザー ／ Guest User
  - 100　文字列　HanaLima …、Lima …、macOS … ／ HanaLima …, Lima …, macOS …
  - 100　項目　書き出した環境 ／ Exported With
  - 102　区画　読み込む前に確かめること ／ Before You Import
  - 103　ラベル　信頼できる相手から受け取ったファイルだけを読み込んでください。ディスクの中のソフトウェアは、起動するとそのまま動きます。 ／ Import only files from someone you trust. The software on the disk runs as it is when the virtual machine starts.
  - 105　ラベル　書き出した Mac の公開鍵とゲストの SSH のホスト鍵が、ゲストに残っています。書き出した Mac からこの仮想マシンに届けば、その利用者は SSH で入れます。要らなければ、起動したあとでゲストの authorized_keys から消してください。 ／ The exporting Mac’s public key and the guest’s SSH host keys are still in the guest. If the exporting Mac can reach this virtual machine, its user can log in over SSH. If you don’t want that, remove the key from the guest’s authorized_keys after starting it.
  - 108　ラベル　NIC 0 の無い（隔離した）仮想マシンです。読み込んだあとも NIC 0 は付きません。 ／ This virtual machine has no NIC 0 (it is isolated). It gets none after the import either.
  - 120　ボタン　キャンセル ／ Cancel
  - 122　ボタン　読み込む ／ Import
- 141　文字列　NIC … 個 ／ … NICs
- 142　文字列　共有フォルダ … 個 ／ … shared folders
- 143　文字列　ポート転送 … 個 ／ … port forwards
- 144　文字列　プロビジョニング … 個 ／ … provisioning items
- 145　文字列　スナップショット … 個 ／ … snapshots
- 147　文字列　元の仮想マシンにあった次の設定は入っていません: …。要るものは、読み込んだあとで設定し直してください。 ／ These settings of the original virtual machine aren’t included: …. Set up the ones you need after the import.

## BuildApprovalSheet（Sources/HanaLima/Views/BuildApprovalSheet.swift:6）
中: ScriptReview ／ 元: ContentView

- `body`
  - 22　区画　AI が削除を求めています ／ AI is asking to delete
  - 24　文　MCP で作った仮想マシンとネットワークです。仮想マシンはディスクとスナップショットも消え、元に戻せません。 ／ These virtual machines and networks were made through MCP. Deleting a virtual machine removes its disk and snapshots too, and can’t be undone.
  - 33　区画　AI が構築を求めています ／ AI Is Asking to Build
  - 35　区画　確認が要る理由 ／ Why It Needs Your OK
  - 38　文　… に NIC 0（Lima のユーザーモードネットワーク）を付けます。ゲストのプログラムから、この Mac の 127.0.0.1 で動いているサービス、LAN、インターネットに届きます。作ったあとの AI の操作では、確認を求めません。 ／ … will get NIC 0 (Lima’s user-mode network). Programs in the guest can reach the services on this Mac’s 127.0.0.1, the LAN and the internet. You won’t be asked about what AI does with them afterwards.
  - 41　文　…: プロビジョニングの例「コンソールに自動ログイン（画面・シリアル）」を入れます。画面やシリアルコンソールを開ける人は、パスワードなしでこのユーザーのシェル（sudo 可）を使えます。 ／ …: adds the provisioning example “Log In Automatically on the Consoles (Screen and Serial)”. Anyone who can open the screen or the serial console gets this user's shell (with sudo) without a password.
  - 48　ラベル　… には NIC 0 も付くので、「…」にいる仮想マシンの外への通り道になりえます。 ／ … will also have NIC 0, so it can become a way out for the virtual machines on “…”.
  - 51　文　… を、あなたのゲスト専用ネットワーク「…」に DHCP でつなぎます。そのネットワークにいるほかの仮想マシンと通信できるようになります。ネットワークの設定は変えません。 ／ Connects … to your guest-only network “…” by DHCP. They can then talk to the other VMs on that network. The network's settings stay as they are.
  - 66　ボタン　許可しない ／ Don’t Allow
  - 70　ボタン　削除する ／ Delete
  - 71　ボタン　構築する ／ Build
- `details`
  - 91　項目　NIC 0
  - 92　文字列　あり（Mac の 127.0.0.1、LAN、インターネットに届く） ／ Yes (reaches the Mac’s 127.0.0.1, the LAN and the internet)
  - 93　文字列　最初の起動だけあり（そのあと外す） ／ For the first boot only (then removed)
  - 93　文字列　なし ／ None
  - 96　項目　ネットワーク ／ Networks
  - 99　項目　ポート転送 ／ Port forwarding
  - 104　項目　ゲートウェイが外へ通す先 ／ Destinations the gateway lets through
  - 107　文　起動のたびに root で実行するスクリプト ／ Script run as root at every boot

## SetupView（Sources/HanaLima/Views/ContentView.swift:249）
元: ContentView

- `body`
  - 255　ラベル　limactl が見つかりません ／ limactl Not Found
  - 261　文　Lima をインストールしてください。 ／ Please install Lima.
  - 263　文　brew install lima lima-additional-guestagents
  - 268　ボタン　再確認 ／ Check Again

## CopyInstanceSheet（Sources/HanaLima/Views/CopyInstanceSheet.swift:5）
元: ContentView

- `body`
  - 20　文　「…」のスナップショット「…」から新しい仮想マシンを作成 ／ New Virtual Machine from Snapshot “…” of “…”
  - 21　文　「…」を複製し、ディスクをこのスナップショットの状態にします。「…」自体は今の状態のままです。設定（CPU、メモリ、ネットワークなど）は今の「…」のものです。 ／ Copies “…” and puts its disk in the state of this snapshot. “…” itself stays as it is now. The settings (CPUs, memory, networks and so on) are those of “…” now.
  - 24　文　「…」を複製 ／ Copy “…”
  - 25　文　ディスクを含む仮想マシン全体をコピーし、新しい仮想マシンとしてサイドバーに追加します。コピー元とコピーは、それぞれ独立して動きます。同じ仮想マシンをあとで今の状態に戻したいだけなら、「スナップショット」タブを使います。 ／ Copies the whole virtual machine, disk included, and adds it to the sidebar as a new virtual machine. The original and the copy run independently. To return the same virtual machine to its current state later, use the Snapshots tab instead.
  - 30　入力欄　名前 ／ Name
  - 34　文　例: 検証用のクリーンな状態 ／ e.g. Clean state for testing
  - 34　入力欄　メモ ／ Note
  - 35　スイッチ　複製後すぐに起動 ／ Start After Copying
  - 37　区画　コピーで変わること ／ What Changes in the Copy
  - 38　ラベル　名前、ホスト名（lima-…）、MAC アドレス、SSH の鍵は新しくなります。ディスクの中身（インストールしたソフトやファイル）はそのままです。 ／ The name, host name (lima-…), MAC addresses and SSH keys are new. What’s on the disk (installed software and files) stays the same.
  - 40　ラベル　固定 IP（DHCP の予約）とログイン時の自動起動は引き継ぎません。必要ならコピーに設定し直してください。 ／ Fixed IPs (DHCP reservations) and starting at login aren’t carried over. Set them up again on the copy if needed.
  - 44　ラベル　スナップショットもコピーに含まれます。 ／ Snapshots are copied too.
  - 46　ラベル　スナップショットはコピーに含まれません（コピー元に残ります）。 ／ Snapshots aren’t copied (they stay with the original).
  - 55　ボタン　キャンセル ／ Cancel
  - 57　ボタン　複製 ／ Copy
- 75　文字列　英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。 ／ Use letters, digits, . _ and - (no consecutive symbols; start and end with a letter or digit).
- 77　文字列　「…」は既に存在します。 ／ “…” already exists.
- 85　文字列　ディスク（今 …）は、同じ外付けドライブ（…）の上にコピーします。APFS のクローンなので、すぐに終わり、最初は容量をほとんど使いません（どちらかが書き込んだ分だけ増えます）。 ／ The disk (… now) is copied on the same external drive (…). It’s an APFS clone, so it finishes at once and takes almost no space at first (it grows only as either one writes).
- 87　文字列　ディスク（今 …）は APFS のクローンでコピーするので、すぐに終わり、最初は容量をほとんど使いません（どちらかが書き込んだ分だけ増えます）。 ／ The disk (… now) is copied as an APFS clone, so it finishes at once and takes almost no space at first (it grows only as either one writes).

## CreateInstanceSheet（Sources/HanaLima/Views/CreateInstanceSheet.swift:5）
中: ExternalFolderPicker ／ 元: ContentView

- `body`
  - 68　区画　基本 ／ General
  - 69　入力欄　名前 ／ Name
  - 74　選択　グループ ／ Group
  - 75　選択　なし ／ None
  - 79　選択　作成元 ／ Created From
  - 80　選択　テンプレート ／ Template
  - 81　文　インストーラーの ISO ／ Installer ISO
  - 85　選択　テンプレート ／ Template
  - 95　項目　Lima のテンプレート ／ Lima Template
  - 100　項目　ISO
  - 102　文字列　未選択 ／ Not chosen
  - 106　ボタン　選択… ／ Choose…
  - 109　文　Linux のインストーラー（arm64）の ISO から、空のディスクに OS を入れます。作成したあと、インストーラーの画面が開きます。インストールが終わると、ほかの仮想マシンと同じように使えます。Ubuntu Server 26.04 で確認済みです。 ／ Installs an OS from a Linux installer ISO (arm64) into a blank disk. The installer’s screen opens after the virtual machine is created. Once the install is done, it works like any other virtual machine. Tested with Ubuntu Server 26.04.
  - 112　選択　仮想化方式 ／ Virtualization
  - 114　文　HanaLima のドライバー（VZ） ／ HanaLima's Driver (VZ)
  - 116　文　VZ（Lima） ／ VZ (Lima)
  - 117　文　QEMU
  - 121　選択　アーキテクチャ ／ Architecture
  - 123　文字列　…（この Mac と同じ） ／ … (same as this Mac)
  - 123　文字列　…（エミュレーション） ／ … (emulated)
  - 127　文　CPU をソフトウェアで再現するので、起動に数分かかり、処理の速さも数分の 1 から十数分の 1 になります。Homebrew の QEMU が要ります（brew install qemu）。 ／ The CPU is emulated in software, so the VM takes minutes to boot and runs several to over ten times slower. Needs QEMU from Homebrew (brew install qemu).
  - 132　文　Lima の VZ の代わりに HanaLima 自身が Virtualization.framework で動かします。画面を閉じて開き直せ、コンソールタブでシリアルコンソールが使え、隔離した仮想マシンも作れます。ターミナルの limactl からも使えます（HanaLima がドライバーを Lima の置き場所に写します）。HanaLima を入れていない Mac では起動できません。VZ に戻すのは設定タブで 1 手順です。 ／ HanaLima itself runs the VM on Virtualization.framework instead of Lima's VZ. The screen can be closed and reopened, the Console tab gets a serial console, and isolated VMs become possible. It works from the terminal's limactl too (HanaLima places the driver where Lima looks). A Mac without HanaLima can't start it; going back to VZ is one step in the Settings tab.
  - 137　区画　ハードウェア ／ Hardware
  - 139　項目　仮想 CPU ／ CPUs
  - 139　文　… コア ／ … cores
  - 142　項目　メモリ ／ Memory
  - 145　文　ホストの物理メモリ (… GiB) の半分を超えています。 ／ More than half of the host's physical memory (… GiB).
  - 149　項目　ディスク ／ Disk
  - 151　文　ディスクはスパースファイルなので、実際に使用した分だけホストの容量を消費します。 ／ Disks are sparse files, so they only use as much host storage as is actually written.
  - 155　区画　ネットワーク ／ Networks
  - 158　スイッチ　NIC 0: Lima のユーザーモード NAT ／ NIC 0: Lima's User-Mode NAT
  - 160　文字列　外します（隔離）。仮想マシンから届くのは NIC 1 の先だけです。NIC 1 がなければ何にも届かず、ホストオンリーならそのサブネットだけ、NAT のネットワークを選べばそこからは出られます。Mac の 127.0.0.1 には届きません。SSH とゲストエージェントは vsock を通ります。systemd 256 以降のゲスト（Ubuntu 24.10 以降、Fedora 41 以降）はそのまま届きます。Alpine や古い systemd のゲストは、先に NIC 0 を付けて一度起動してください（HanaLima が socat を入れて vsock の経路を作ります）。網のない VM では apt・dnf が使えないので、プロビジョニングは入れません。 ／ Left out (isolated). The VM reaches only what NIC 1 leads to: nothing without a NIC 1, that subnet alone on a host-only network, the outside if you pick a NAT network. The Mac's 127.0.0.1 is never reachable. SSH and the guest agent go over vsock. Guests with systemd 256 or later (Ubuntu 24.10+, Fedora 41+) are reachable as they are; for Alpine and older systemd, boot once with NIC 0 on first (HanaLima installs socat to provide the vsock route). With no network, apt and dnf can't get out, so provisioning is skipped.
  - 161　文字列　Lima と同じ、インターネットと Mac の 127.0.0.1 に届く NIC です。外すと、仮想マシンをホストから切り離せます。 ／ The same NIC Lima gives every VM, reaching the internet and the Mac's 127.0.0.1. Turn it off to cut the VM off from the host.
  - 164　項目　NIC 0
  - 164　文　ユーザーモード NAT（常に有効） ／ User-mode NAT (always on)
  - 166　選択　NIC 1
  - 167　選択　なし ／ None
  - 173　文　vzNAT（NAT・サブネット指定不可） ／ vzNAT (NAT, fixed subnet)
  - 177　文字列　サイドバーの「仮想ネットワーク」でネットワークを作ると、ここで選べるようになります。 ／ Networks you create under “Virtual Networks” in the sidebar appear here.
  - 178　文字列　ホストや他の VM から到達できる IP アドレスが割り当てられます。 ／ Gets an IP address reachable from the host and other VMs.
  - 183　選択　保存場所 ／ Location
  - 184　選択　この Mac ／ This Mac
  - 185　文　外付けドライブなど ／ Another Drive
  - 193　区画　ディスク ／ Disk
  - 196　文字列　ISO からの作成では、ディスクはまず Mac の中に作ります。インストールが終わったあと、「設定」タブから外付けドライブなどへ移せます。 ／ Created from an ISO, the disk starts out on this Mac. After the install, you can move it to an external drive from the Settings tab.
  - 198　文字列　作成したあと、最初の起動の前にディスクを移します（作成の途中は、いったん Mac の中に作ります）。ドライブを外しているあいだは起動できません。 ／ The disk moves there after creation, before the first start (it's created on this Mac first). While the drive is disconnected, the virtual machine can't start.
  - 199　文字列　一時的に使う仮想マシンなら、ディスクを外付けドライブに置いて Mac の空き容量を節約できます。あとから「設定」タブで移すこともできます。 ／ For a temporary virtual machine, keep the disk on an external drive to save space on your Mac. You can also move it later in the Settings tab.
  - 204　スイッチ　ホームフォルダを共有（読み取り専用） ／ Share Home Folder (Read-Only)
  - 206　項目　作業フォルダ ／ Work Folder
  - 209　文字列　なし ／ None
  - 214　ボタン　外す ／ Remove
  - 216　ボタン　選択… ／ Choose…
  - 220　スイッチ　仮想マシンからの書き込みを許可 ／ Allow the Virtual Machine to Write
  - 227　区画　Mac との共有 ／ Sharing with the Mac
  - 231　文字列　仮想マシンから Mac のホームフォルダ（~/.ssh などの認証情報を含む）を読めます。AI のエージェントなど、信頼しきれないものを動かすならオフにしてください。 ／ The virtual machine can read your home folder on the Mac, including credentials such as ~/.ssh. Turn this off if you run something you don’t fully trust, such as an AI agent.
  - 233　文字列　Mac のファイルは仮想マシンから見えません。作業フォルダを選ぶと、そのフォルダだけを共有します（あとから「設定」タブの共有フォルダでも追加できます）。 ／ The virtual machine can’t see any files on the Mac. Choose a work folder to share just that folder (you can also add shared folders later in the Settings tab).
  - 234　文字列　仮想マシンから見えるのは作業フォルダだけで、仮想マシンの中でも同じパスにあります。ホームフォルダのほかの場所は見えません。 ／ The virtual machine sees only the work folder, at the same path inside the virtual machine. Nothing else in your home folder is visible.
  - 240　文字列　ファイルは見えなくなりますが、ネットワークは別です。仮想マシンからは、インターネットや LAN のほか、Mac の 127.0.0.1 で動いているサービスにも届きます。切り離すには、上の「NIC 0」を外してください。 ／ Files become invisible, but the network is another matter: the VM can still reach the internet, your LAN and services on the Mac's 127.0.0.1. To cut it off, turn off “NIC 0” above.
  - 241　文字列　ファイルは見えなくなりますが、ネットワークは別です。仮想マシンからは、インターネットや LAN のほか、Mac の 127.0.0.1 で動いているサービス（開発用のサーバーやデータベースなど）にも届きます（Lima の仕様。HanaLima のドライバーなら NIC 0 を外せます）。 ／ Files become invisible, but the network is another matter: the VM can still reach the internet, your LAN and services on the Mac's 127.0.0.1 (development servers, databases). That is how Lima works; HanaLima's driver can leave NIC 0 out.
  - 249　スイッチ　隔離した仮想マシンとして作る ／ Create as an Isolated VM
  - 251　スイッチ　最初の 1 回だけ NIC 0 を付けて起動する ／ Keep NIC 0 for the First Boot Only
  - 254　区画　隔離 ／ Isolation
  - 258　文字列　HanaLima のドライバーで、Lima の NIC 0 もホームフォルダの共有も無しで作ります。NIC 1 にはゲスト専用ネットワークだけを選べます（隔離した仮想マシン同士をつなぐ用途）。Mac の 127.0.0.1、LAN、インターネットには届きません。SSH とゲストエージェントは vsock です。 ／ Creates the VM on HanaLima's driver with neither Lima's NIC 0 nor the home share. Only guest-only networks are offered for NIC 1 (to connect isolated VMs to each other). The Mac's 127.0.0.1, your LAN and the internet are out of reach. SSH and the guest agent go over vsock.
  - 259　文字列　信用しきれないものを動かす仮想マシン向けの、まとめて設定するスイッチです。オンにすると、仮想化方式・NIC 0・共有フォルダ・NIC 1 の候補が隔離の構成になります（あとから個別に変えられます）。 ／ One switch for a VM that runs something you don't fully trust. Turning it on sets the virtualization, NIC 0, the shared folders and the NIC 1 choices to the isolated arrangement (each can be changed afterwards).
  - 263　文字列　最初の起動だけ NIC 0 を付け、停止したら HanaLima が自動で外します。Alpine や systemd 256 より古いゲスト（Ubuntu 24.04 など）は、この 1 回で vsock の SSH 中継（socat）とプロビジョニングを入れられます。 ／ NIC 0 stays for the first boot only; HanaLima removes it once the VM has stopped. Alpine and guests with systemd older than 256 (Ubuntu 24.04, say) get the vsock SSH relay (socat) and their provisioning in that one boot.
  - 264　文字列　systemd 256 以降のゲスト（Ubuntu 24.10 以降、Fedora 41 以降）は最初から届きます。Alpine や古い systemd のゲストは「最初の 1 回だけ NIC 0 を付けて起動する」をオンにしてください。 ／ Guests with systemd 256 or later (Ubuntu 24.10+, Fedora 41+) are reachable from the start. For Alpine and older systemd, turn on “Keep NIC 0 for the first boot only”.
  - 271　区画　オプション ／ Options
  - 273　スイッチ　Rosetta で x86_64 バイナリを実行 ／ Run x86_64 binaries with Rosetta
  - 276　文字列　作成後にインストーラーを開く ／ Open the Installer After Creating
  - 276　文字列　作成後すぐに起動 ／ Start After Creating
  - 279　区画　実行されるコマンド ／ Command to Run
  - 291　ボタン　キャンセル ／ Cancel
  - 293　ボタン　作成 ／ Create
- 354　文字列　選択 ／ Choose
- 355　文字列　インストーラーの ISO（arm64）を選んでください。 ／ Choose an installer ISO (arm64).
- 379　文字列　英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。 ／ Use letters, digits, . _ and - (no consecutive symbols; start and end with a letter or digit).
- 381　文字列　「…」は既に存在します。 ／ “…” already exists.
- 427　文字列　パスに「:」「,」「"」「{{」、バックスラッシュ、制御文字を含むフォルダは選べません。 ／ A folder whose path contains “:”, “,”, “{{”, a double quotation mark, a backslash or a control character can’t be chosen.
- 435　文字列　選択 ／ Choose
- 436　文字列　仮想マシンと共有するフォルダを選んでください。仮想マシンから見えるのは、このフォルダだけになります。 ／ Choose the folder to share with the virtual machine. It will be the only folder the virtual machine can see.

## ExternalFolderPicker（Sources/HanaLima/Views/DiskLocationViews.swift:186）
元: CreateInstanceSheet、MoveDiskSheet

- `body`
  - 192　項目　移動先 ／ Destination
  - 194　文字列　未選択 ／ Not chosen
  - 198　ボタン　選択… ／ Choose…
  - 203　ラベル　「…」（…）・空き …。保存先: … ／ “…” (…), … free. Saved in: …
  - 208　ラベル　「…」は「このボリューム上の所有権を無視」がオンなので、この Mac のほかのアカウントも、置いたディスクの中身を読み書きできます。防ぐには、Finder の「情報を見る」でオフにしてから移してください。 ／ “Ignore ownership on this volume” is on for “…”, so other accounts on this Mac can read and change a disk placed there. To prevent that, turn it off in Finder’s Get Info before moving the disk.
- 237　文字列　選択 ／ Choose
- 238　文字列　ディスクを置く場所（外付けドライブなど）を選んでください。中に「…」フォルダを作ります。 ／ Choose where to keep the disk, such as an external drive. A “…” folder is created there.

## DiskLocationText（Sources/HanaLima/Views/DiskLocationViews.swift:149）

- 172　文字列　Mac の内蔵ディスクと同じディスクです。移しても空き容量は増えません。外付けドライブなど、別のディスクを選んでください。 ／ This is the same disk as the Mac's internal disk, so moving frees no space. Choose another disk, such as an external drive.
- 174　文字列　「…」は … です。APFS でないと、ディスクが名目のサイズ（…）を丸ごと使ってしまいます。APFS でフォーマットしたドライブを選んでください。 ／ “…” is …. Off APFS, the disk would take its full size (…). Choose a drive formatted as APFS.
- 176　文字列　空き容量が足りません（必要 …、空き …）。 ／ Not enough free space (… needed, … free).
- 178　文字列　選んだ場所に「…/…」の同じ名前のフォルダが既にあります。別の場所を選ぶか、そのフォルダを片付けてください。 ／ A “…/…” folder with this name already exists there. Choose another place or clean up that folder.
- 180　文字列　この場所には書き込めません。 ／ This location isn't writable.

## DeviceApprovalSheet（Sources/HanaLima/Views/DeviceApprovalSheet.swift:6）
中: ScenarioDrawing ／ 元: ContentView

- `body`
  - 18　区画　AI がパケットの記録を求めています ／ AI Asks to Capture Packets
  - 20　文　このネットワークに接続したすべての仮想マシンの通信内容が、この Mac のファイルに記録されます。パスワードなどが含まれることがあります。記録は 64 MiB または 5 分で止まります。記録の中身は AI に渡されません。 ／ Everything the virtual machines on this network send and receive is recorded to a file on this Mac. It may include passwords. The capture stops at 64 MiB or after 5 minutes. Its contents aren’t given to the AI.
  - 24　区画　AI がパケットの記録の停止を求めています ／ AI Asks to Stop a Packet Capture
  - 26　項目　記録の ID ／ Capture ID
  - 32　区画　AI が USB 機器の振り分けの変更を求めています ／ AI Asks to Change USB Device Routing
  - 34　文　受け取り先の仮想マシンは、その機器を直接操作できます。無線の機器（Wi-Fi、Bluetooth）は、仮想マシンの設定に従って電波を出します。 ／ The destination virtual machine controls the device directly. A wireless device (Wi-Fi, Bluetooth) transmits as the virtual machine configures it.
  - 38　区画　この変更で新しく仮想マシンに渡る機器 ／ Devices this change newly gives to a virtual machine
  - 40　ラベル　… → …
  - 48　区画　この変更で仮想マシンから外れる機器 ／ Devices This Change Detaches from Virtual Machines
  - 50　文　ストレージなら、先に仮想マシンの中でアンマウントしてください。 ／ If it’s storage, unmount it in the virtual machine first.
  - 59　区画　AI が USB 機器の付け直しを求めています ／ AI Asks to Reattach a USB Device
  - 61　文　機器を仮想マシンからいったん外し、同じ仮想マシンに付け直します。挿し直したときと同じで、ストレージなら、先に仮想マシンの中でアンマウントしてください。振り分けは変わりません。 ／ Detaches the device from the virtual machine and attaches it to the same one again, as if you had replugged it. If it’s storage, unmount it in the virtual machine first. The routing doesn’t change.
  - 74　ボタン　許可しない ／ Don’t Allow
  - 78　ボタン　記録を始める ／ Start Recording
  - 79　ボタン　記録を止める ／ Stop Recording
  - 81　文字列　変更する ／ Change
  - 81　文字列　外して変更 ／ Detach and Change
  - 82　ボタン　付け直す ／ Reattach
  - 85　ボタン　作成して付ける ／ Create and Attach
  - 87　ボタン　障害を開始 ／ Start Faults
  - 88　ボタン　障害を終わらせる ／ End Fault
  - 89　ボタン　すべて削除 ／ Delete All
  - 93　ボタン　変更する ／ Change
  - 94　ボタン　シナリオを開始 ／ Start Scenario
  - 95　ボタン　シナリオを中止 ／ Cancel Scenario
- `fault`
  - 122　項目　サイズ ／ Size
  - 124　区画　AI が、障害を入れられるディスクの追加を求めています ／ AI Asks to Add a Fault Disk
  - 126　文　空のディスクを作って付けます。ゲストには、次に起動したときから見えます。付けているあいだは、休止、スナップショット、書き出し、使い捨てモードを使えません。 ／ Creates an empty disk and attaches it. The guest sees it from its next start. While it’s attached, hibernation, snapshots, export and disposable mode aren’t available.
  - 133　文字列　手順 … ／ Step …
  - 135　区画　AI がディスクの障害の開始を求めています ／ AI Asks to Start Disk Faults
  - 137　文　障害は、障害を入れられるディスクだけに起きます。そのディスクを使っているゲストのソフトウェアは、エラーになったり、応答を待ち続けたりします。 ／ Faults happen only on the fault disk. Guest software using that disk can get errors or wait without an answer.
  - 142　文字列　この仮想マシンには USB 機器が付いています。電源断で、機器への書き込みが途中で切れることがあります。 ／ A USB device is attached to this virtual machine. The power cut can interrupt writes to it.
  - 143　文字列　この仮想マシンに USB 機器が付いているかを確かめられませんでした。付いていれば、電源断で、機器への書き込みが途中で切れることがあります。 ／ HanaLima couldn’t check whether a USB device is attached to this virtual machine. If one is, the power cut can interrupt writes to it.
  - 158　開閉　破棄するブロックをすべて表示 ／ Show All Blocks to Drop
  - 167　項目　今の障害 ／ Current Fault
  - 169　区画　AI が障害を終わらせることを求めています ／ AI Asks to End the Fault
  - 171　文　予約中か発動中の障害とシナリオを、今すぐ終わらせます。壊れたセクタは残ります。 ／ Ends the armed or active fault and the scenario now. Bad sectors stay.
  - 177　文字列　… 個の項目 ／ … entries
  - 177　項目　壊れたセクタ ／ Bad Sectors
  - 179　区画　AI が、壊れたセクタの削除を求めています ／ AI Asks to Remove Bad Sectors
  - 181　文　壊れたセクタの表の項目を、すべて削除します。削除したセクタは、ふつうに読み書きできるようになります。 ／ Removes every entry of the bad-sector table. The sectors can then be read and written normally.
- `wireless`
  - 192　項目　組 ／ Pair
  - 193　項目　減衰 ／ Loss
  - 195　区画　AI が、無線 LAN の減衰の変更を求めています ／ AI asks to change a loss in a Wi-Fi network
  - 197　文　減衰を大きくすると、通信が遅くなったり切れたりします。保存してある値は変わりません。 ／ A higher loss makes connections slower or drops them. The saved values don’t change.
  - 203　文字列　… 秒 ／ … s
  - 203　項目　長さ ／ Length
  - 205　文字列　時間と減衰のグラフ ／ Graph of the loss over time
  - 207　区画　AI が、無線 LAN のシナリオの開始を求めています ／ AI asks to start a scenario in a Wi-Fi network
  - 209　文　グラフのとおりに減衰が変わるので、この無線 LAN の通信が切れることがあります。終わると、減衰は元の値に戻ります。 ／ The losses change as the graph shows, so connections in this Wi-Fi network may drop. When it ends, they go back to what they were.
  - 216　区画　AI が、実行中のシナリオの中止を求めています ／ AI asks to stop the running scenario
  - 218　文　減衰は、シナリオを始める前の値に戻ります。 ／ The losses go back to what they were before the scenario.
- 226　文字列　「…」を、シリアル番号で見分けて「…」に渡します。 ／ Gives “…”, identified by its serial number, to “…”.
- 227　文字列　「…」を、挿したポートで見分けて「…」に渡します。 ／ Gives “…”, identified by the port it’s plugged into, to “…”.
- 228　文字列　「…」の規則を消し、規則の無い機器の受け取り先に従わせます。 ／ Removes the rule for “…”, so it follows the destination for devices without a rule.
- 229　文字列　規則の無い機器の受け取り先を「…」にします。 ／ Sets the destination for devices without a rule to “…”.
- 230　文字列　規則の無い機器の受け取り先を「なし（保留）」にします。 ／ Sets the destination for devices without a rule to “None (Hold)”.
- 231　文字列　つながっていない機器の規則（…）の受け取り先を「…」にします。 ／ Changes the destination of the rule for a disconnected device (…) to “…”.
- 232　文字列　つながっていない機器の規則（…）を削除します。次につないだときは、ほかの規則に当てはまらなければ、どの仮想マシンにも渡らず保留になります。 ／ Deletes the rule for a device that isn’t connected (…). The next time it is connected, unless another rule matches, it is held and goes to no virtual machine.
- 233　文字列　つながっていない機器の規則（…）を削除します。次につないだときは、ほかの規則に当てはまらなければ、見つからない仮想マシンが受け取り先になります。 ／ Deletes the rule for a device that isn’t connected (…). The next time it is connected, unless another rule matches, it goes to a virtual machine that can’t be found.
- 234　文字列　つながっていない機器の規則（…）を削除します。次につないだときは、ほかの規則に当てはまらなければ「…」に渡ります。 ／ Deletes the rule for a device that isn’t connected (…). The next time it is connected, unless another rule matches, it goes to “…”.

## ScenarioDrawing（Sources/HanaLima/Wireless/WirelessScenarioSection.swift:135）
元: DeviceApprovalSheet、ScenarioChart

- `body`
  - 156　文字列　秒 ／ Seconds
  - 156　文字列　減衰（dB） ／ Loss (dB)
  - 156　文字列　減衰（dB） ／ Loss (dB)
  - 157　文字列　組 ／ Pair
  - 159　文字列　組 ／ Pair
  - 164　文字列　秒 ／ Seconds
  - 164　文字列　減衰（dB） ／ Loss (dB)
  - 165　文字列　組 ／ Pair
  - 167　文字列　組 ／ Pair
  - 181　文字列　秒 ／ Seconds
  - 182　文字列　減衰（dB） ／ Loss (dB)

## DiskListView（Sources/HanaLima/Views/DiskListView.swift:6）
中: CreateDiskSheet、ResizeDiskSheet ／ 元: ContentView

- `body`
  - 19　ラベル　ディスクがありません ／ No Disks
  - 21　文　追加ディスクを作成して、仮想マシンの「設定」から接続できます。 ／ Create additional disks here and attach them in a VM's Settings.
  - 23　ボタン　新規ディスク… ／ New Disk…
  - 27　文字列　名前 ／ Name
  - 28　文字列　サイズ ／ Size
  - 30　文字列　形式 ／ Format
  - 32　文字列　接続先 ／ Interface
  - 36　文　未接続 ／ Not attached
  - 39　文字列　ゲストでのマウント先 ／ Mount Point in Guest
  - 43　ボタン　サイズを変更… ／ Resize…
  - 44　ボタン　Finder で表示 ／ Show in Finder
  - 48　ボタン　削除… ／ Delete…
  - 54　タイトル　ディスク ／ Disk
  - 55　文字列　処理中… ／ Working…
  - 55　文字列　… 個 ／ …
  - 59　ラベル　新規ディスク ／ New Disk
  - 60　ヘルプ　新規ディスク ／ New Disk
  - 61　ラベル　サイズ変更 ／ Resize
  - 62　ヘルプ　サイズ変更 ／ Resize
  - 64　ラベル　削除 ／ Delete
  - 65　文字列　接続中のディスクは削除できません ／ Attached disks can't be deleted
  - 65　文字列　削除 ／ Delete
  - 71　確認　ディスク「…」を削除しますか？ ／ Delete disk “…”?
  - 73　ボタン　削除 ／ Delete
  - 77　文　ディスク上のデータはすべて失われます。この操作は取り消せません。 ／ All data on the disk will be lost. This can't be undone.

## CreateDiskSheet（Sources/HanaLima/Views/DiskListView.swift:82）
元: DiskListView、DiskSection

- `body`
  - 96　文　data
  - 96　入力欄　名前 ／ Name
  - 101　項目　サイズ ／ Size
  - 103　選択　形式 ／ Format
  - 104　選択　qcow2（スパース） ／ qcow2 (sparse)
  - 105　文　raw
  - 107　文　VZ の仮想マシンでは、初回起動時に Lima が raw 形式へ変換します。 ／ For VZ VMs, Lima converts the disk to raw on first boot.
  - 115　ボタン　キャンセル ／ Cancel
  - 117　ボタン　作成 ／ Create
- 138　文字列　英数字と . _ - が使えます（記号は連続不可）。 ／ Use letters, digits, . _ and - (no consecutive symbols).
- 139　文字列　「…」は既に存在します。 ／ “…” already exists.

## ResizeDiskSheet（Sources/HanaLima/Views/DiskListView.swift:144）
元: DiskListView

- `body`
  - 156　項目　ディスク ／ Disk
  - 157　項目　現在のサイズ ／ Current Size
  - 159　項目　新しいサイズ ／ New Size
  - 161　文　拡張のみ可能です。ゲスト側のファイルシステムは次回起動時に Lima が拡張します。 ／ Disks can only grow. Lima grows the guest file system on the next start.
  - 165　ラベル　「…」の実行中はサイズを変更できません。 ／ Can't resize while “…” is running.
  - 174　ボタン　キャンセル ／ Cancel
  - 176　ボタン　変更 ／ Change

## GroupDetailView（Sources/HanaLima/Views/GroupDetailView.swift:6）
中: GroupRunPanel、InstanceActionsMenu、StatusDot ／ 元: ContentView

- `body`
  - 21　文字列　グループが見つかりません ／ Group Not Found
- `content`
  - 38　ラベル　すべて起動 ／ Start All
  - 40　ヘルプ　すべて起動（グループの並び順に 1 台ずつ） ／ Start All (one at a time in the group’s order)
  - 43　ラベル　すべて停止 ／ Stop All
  - 45　ヘルプ　すべて停止（並び順の逆に 1 台ずつ） ／ Stop All (one at a time in reverse order)
  - 49　ラベル　すべて休止 ／ Hibernate All
  - 51　ヘルプ　すべて休止（HanaLima のドライバーで動く仮想マシンを、並び順の逆に 1 台ずつ） ／ Hibernate All (virtual machines on HanaLima’s driver, one at a time in reverse order)
  - 57　文字列　… 台、実行中 … 台 ／ … VMs, … running
- `members`
  - 65　ラベル　仮想マシンがありません ／ No Virtual Machines
  - 67　文　サイドバーで仮想マシンをこのグループへドラッグするか、仮想マシンのメニューの「グループへ移動」で入れます。 ／ Drag virtual machines onto this group in the sidebar, or choose Move to Group from a virtual machine’s menu.
  - 72　文字列　順 ／ #
  - 72　文　…
  - 74　文字列　名前 ／ Name
  - 81　文字列　状態 ／ Status
  - 83　文字列　仮想化方式 ／ Virtualization
  - 85　文字列　CPU
  - 85　文　—
  - 85　文字列　…
  - 85　文字列　—
  - 87　文字列　メモリ ／ Memory
  - 98　文　並び順は、サイドバーでドラッグして変えられます。 ／ Drag in the sidebar to change the order.

## GroupRunPanel（Sources/HanaLima/Views/GroupRunViews.swift:159）
元: GroupDetailView

- `body`
  - 171　ボタン　閉じる ／ Close
  - 173　ボタン　中止 ／ Cancel
  - 175　ヘルプ　いま処理している仮想マシンが終わったら、次へ進まずに止めます。 ／ Stops after the current virtual machine, without going on to the next.
  - 187　ボタン　保存した状態を捨てて起動… ／ Discard Saved State and Start…
- 202　文字列　中止しています… ／ Stopping…
- 203　文字列　… を処理しています… ／ Working on ……
- 206　文字列　終わりました ／ Finished
- 206　文字列　終わりました（失敗 … 台） ／ Finished (… failed)
- 231　文字列　飛ばしました: … ／ Skipped: …
- 232　文字列　確認にチェックが無いので飛ばしました。 ／ Skipped: not confirmed.
- 234　文字列　行いませんでした。 ／ Not done.

## GroupConfirmation（Sources/HanaLima/Views/GroupRunViews.swift:240）

- 244　文字列　削除したネットワーク（…）の NIC を外して起動する ／ Remove the NICs on deleted networks (…) and start
- 245　文字列　socket_vmnet と HanaLima の仮想ネットワークを同時に使って起動する ／ Start using socket_vmnet and HanaLima virtual networks together
- 246　文字列　使い捨ての仮想マシンなので、この起動での変更を捨てて停止する ／ Stop it and discard the changes made since it started (disposable)

## InstanceActionsMenu（Sources/HanaLima/Views/SidebarView.swift:639）
元: GroupDetailView、VMSidebarRow

- `body`
  - 649　ボタン　再開 ／ Resume
  - 651　ボタン　一時停止 ／ Pause
  - 653　ボタン　休止 ／ Hibernate
  - 655　ボタン　停止 ／ Stop
  - 656　ボタン　再起動 ／ Restart
  - 658　文字列　再開 ／ Resume
  - 658　文字列　起動 ／ Start
  - 660　ボタン　保存した状態を捨てる… ／ Discard Saved State…
  - 663　ボタン　複製… ／ Copy…
  - 665　ボタン　書き出す… ／ Export…
  - 667　ボタン　名前を変更… ／ Rename…
  - 669　ボタン　救出起動… ／ Rescue Boot…
  - 673　ボタン　ゲストへ送る… ／ Send to Guest…
  - 675　ボタン　ゲストから取り出す… ／ Fetch from Guest…
  - 680　ボタン　Finder で表示 ／ Show in Finder

## GroupRunSheet（Sources/HanaLima/Views/GroupRunViews.swift:6）
元: ContentView

- `body`
  - 19　文　この操作の対象になる仮想マシンはありません。 ／ No virtual machines to do this to.
  - 24　文　….
  - 27　文　休止から再開 ／ Resumes from hibernation
  - 49　文字列　使い捨ての仮想マシンは、確認の項目にチェックを付けたものだけを停止し、チェックの無いものは飛ばします。ほかの仮想マシンはすべて停止します。 ／ Disposable virtual machines are stopped only if their item is checked; the others of them are skipped. All other virtual machines are stopped.
  - 50　文字列　確認の項目にチェックを付けた仮想マシンだけを起動します。チェックの無いものは飛ばします。 ／ Only the virtual machines whose confirmations are checked start; the others are skipped.
  - 55　区画　対象にしない ／ Left Out
  - 74　ボタン　キャンセル ／ Cancel
- 100　文字列　「…」の仮想マシンを、この順に起動します ／ The virtual machines in “…” start in this order
- 101　文字列　「…」の仮想マシンを、この順に停止します ／ The virtual machines in “…” stop in this order
- 102　文字列　「…」の仮想マシンを、この順に休止します ／ The virtual machines in “…” hibernate in this order
- 123　文字列　起動する仮想マシンのメモリの合計は … です（実行中の仮想マシンは …、この Mac の物理メモリは …）。 ／ The virtual machines to start have … of memory in all (running virtual machines: …; this Mac’s physical memory: …).
- 124　文字列　起動する仮想マシンのメモリの合計は … です（この Mac の物理メモリは …）。 ／ The virtual machines to start have … of memory in all (this Mac’s physical memory: …).
- 130　文字列　保存には最大 … を使います（空き …）。 ／ Saving takes up to … (… free).
- 139　文字列　実行中です。 ／ Running.
- 140　文字列　停止しています。 ／ Stopped.
- 141　文字列　休止中です。 ／ Hibernated.
- 142　文字列　ほかの処理の最中です。 ／ Busy with another operation.
- 143　文字列　休止できるのは HanaLima のドライバーで動く仮想マシンだけです。 ／ Only virtual machines on HanaLima’s driver can hibernate.
- 144　文字列　使い捨ての仮想マシンは休止できません。 ／ A disposable virtual machine can’t hibernate.
- 149　文字列　起動の完了を待っています。 ／ Waiting for the start to finish.
- 150　文字列　ほかのグループの一括操作の対象です。 ／ Part of another group’s operation.
- 153　文字列　削除したネットワークの NIC があるので、休止した状態から再開できません。「保存した状態を捨てる…」のあとで起動してください。 ／ It has a NIC on a deleted network, so it can’t resume from hibernation. Choose Discard Saved State…, then start it.

## InstanceDetailView（Sources/HanaLima/Views/InstanceDetailView.swift:4）
中: BoardTab、BootNoticeBanner、BootTroubleBanner、ConfigTab、ConsoleTab、DropTargetOverlay、FaultTab、InstanceNoticeBanner、LogTab、OperationBanner、OverviewTab、SnapshotTab ／ 元: ContentView

- `body`
  - 109　選択　表示 ／ View
  - 121　文字列　強制停止して削除 ／ Force Stop and Delete
  - 121　文字列　削除 ／ Delete
  - 126　文　仮想マシンの設定などが削除されます。ディスクは「…」のものなので削除しません。この操作は取り消せません。 ／ The virtual machine’s settings and other files will be deleted. The disk belongs to “…” and is not deleted. You can’t undo this action.
  - 130　文　仮想マシンのディスクを含むすべてのデータが削除されます。この操作は取り消せません。 ／ All of the VM's data, including its disk, will be deleted. This can't be undone.
  - 132　文　仮想マシンのディスクを含むすべてのデータが削除されます。外部の保存先 … にあるディスクも削除します。この操作は取り消せません。 ／ All data, including the virtual machine's disk, will be deleted. The disk at … is deleted too. This can't be undone.
  - 134　文　仮想マシンの設定などが削除されます。外付けドライブが接続されていないため、… にあるディスクは残ります（あとで手作業で削除してください）。この操作は取り消せません。 ／ The virtual machine's settings and other files will be deleted. The external drive isn't connected, so the disk at … stays (delete it manually later). This can't be undone.
  - 136　文　仮想マシンの設定などが削除されます。… にあるディスクは、登録したものと違うため残ります。この操作は取り消せません。 ／ The virtual machine’s settings and other files are deleted. The disk at … stays, because it isn’t the registered one. This can’t be undone.
- `toolbarActions`
  - 153　ラベル　再開 ／ Resume
  - 154　ヘルプ　一時停止した仮想マシンを再開 ／ Resume the paused virtual machine
  - 157　ラベル　一時停止 ／ Pause
  - 158　文字列　メモリの内容を保ったまま、仮想マシンを止める ／ Stop the virtual machine, keeping its memory
  - 161　ラベル　休止 ／ Hibernate
  - 162　文字列　メモリの内容を Mac に保存して電源を切る。次の起動でその状態から再開する ／ Save the memory to this Mac and power off. The next start resumes from there
  - 165　ラベル　停止 ／ Stop
  - 166　ヘルプ　停止 ／ Stop
  - 168　ラベル　再起動 ／ Restart
  - 169　ヘルプ　再起動 ／ Restart
  - 173　文字列　再開 ／ Resume
  - 173　文字列　起動 ／ Start
  - 175　文字列　休止したときの状態から再開 ／ Resume from where it hibernated
  - 175　文字列　起動 ／ Start
  - 179　ラベル　複製 ／ Copy
  - 181　文字列　この仮想マシンを複製 ／ Copy this virtual machine
  - 184　ラベル　名前を変更 ／ Rename
  - 186　文字列　この仮想マシンの名前を変更 ／ Rename this virtual machine
  - 189　ラベル　救出起動 ／ Rescue Boot
  - 191　文字列　SSH で届かない仮想マシンを、HanaLima が画面付きで起動して直す ／ Boot a VM that SSH can’t reach with a screen, to repair it
  - 194　ラベル　削除 ／ Delete
  - 196　文字列　削除を禁止しています。概要タブで外せます。 ／ Deletion is prevented. You can allow it in the Overview tab.
  - 196　文字列　削除 ／ Delete
- 202　文字列　実行中の「…」を強制停止して削除しますか？ ／ Force stop and delete “…”, which is running?
- 203　文字列　「…」を削除しますか？ ／ Delete “…”?

## Tab（Sources/HanaLima/Views/InstanceDetailView.swift:5）

- 18　文字列　概要 ／ Overview
- 19　文字列　コンソール ／ Console
- 20　文字列　設定 ／ Settings
- 21　文字列　スナップ ／ Snapshots
- 22　文字列　障害 ／ Faults
- 23　文字列　基板 ／ Board
- 24　文字列　ログ ／ Log

## BoardTab（Sources/HanaLima/Views/BoardTab.swift:6）
中: BoardEventBar、BoardEventTable、BoardFaultSection、BoardTapeSection、BoardTimeBar、BoardTimeline、BoardWaveformPane、LineGrid、PartRows、SensorRow ／ 元: InstanceDetailView

- `body`
  - 19　文　仮想マシンを起動すると、値を変えたり通信を見たりできます。 ／ Start the virtual machine to change values and watch the communication.
  - 22　文　いまの起動では使えません。この HanaLima から仮想マシンを再起動してください。 ／ Not available since the last start. Restart the virtual machine from this version of HanaLima.
  - 23　文　ドライバーから応答がありません。 ／ The driver isn’t answering.
  - 26　文字列　基板の状態を確認しています… ／ Checking the board…
  - 31　文　一時停止中は値を変えられません。 ／ Values can’t be changed while the virtual machine is paused.
  - 46　文字列　接続後に応答あり ／ Has responded since connecting
  - 46　文字列　まだ応答がありません ／ No response yet
  - 52　区画　USB の基板 ／ USB Board
  - 55　文　実物の部品は、仮想マシンのプログラムが通信したときに応答します。HanaLima からは呼び出しません。 ／ A real part responds when a program in the virtual machine talks to it. HanaLima doesn’t contact it by itself.
  - 60　区画　温度センサー ／ Temperature Sensors
  - 69　区画　定義した部品 ／ Defined Parts
  - 71　文　測定の命令がある部品では、ゲストが次に測定したときに新しい値を読めます。 ／ If a part has a command to measure, the guest reads a new value after it measures again.
  - 76　区画　GPIO の線 ／ GPIO Lines

## I2CWaveform（Sources/HanaLima/Views/BoardTab.swift:350）

- 353　文字列　長いので、一部を省いて記録しました。 ／ It was too long to be recorded in full.
- 354　文字列　理解できない要求を含みます。 ／ It contains a request that can’t be understood.
- 355　文字列　通信の続きが来ませんでした。 ／ The rest of the transfer never came.
- 356　文字列　長さ 0 の読み取りは、実物の信号では表せません。 ／ A read of no bytes can’t be expressed on a real bus.
- 357　文字列　基板で最後まで実行できなかったか、結果が分からないので、対応する信号がありません。 ／ There is no signal to show: the board didn’t carry it out to the end, or the result isn’t known.
- 358　文字列　模擬の部品が長さを理由に断ったので、対応する信号がありません。 ／ The simulated part refused the length, for which there is no signal.

## USBBoard（Sources/HanaLima/Views/BoardTab.swift:363）

- 366　文字列　接続中 ／ Connected
- 367　文字列　見つかりません ／ Not found
- 368　文字列　使えません（ほかのプログラムが使用中か、応答なし） ／ Unusable (in use by another program, or not answering)
- 369　文字列　使えません（対応していない種類の基板か、GPIO の線につないだ端子が別の種類の基板のもの） ／ Unusable (a kind of board that isn’t supported, or the GPIO lines are connected to pins of another kind)

## BoardEventTable（Sources/HanaLima/Views/BoardEventTable.swift）
中: Coordinator ／ 元: BoardTab


## Column（Sources/HanaLima/Views/BoardEventTable.swift:15）

- 20　文字列　時刻 ／ Time
- 21　文字列　部品・線 ／ Part or Line
- 22　文字列　内容 ／ Content
- 23　文字列　意味 ／ Meaning

## BoardRowText（Sources/HanaLima/Views/BoardEventTable.swift:136）

- 145　文字列　… 件を取りこぼしました ／ Missed events: …
- 169　文字列　元の値は … ／ Actual value …
- 170　文字列　障害が無いときの値 ／ without the fault
- 174　文字列　障害を入れた: … ／ Fault added: …
- 178　文字列　障害を解除: … ／ Fault cleared: …
- 182　文字列　方向: … → … ／ Direction: … → …
- 185　文字列　割り込みの条件: … → … ／ Interrupt: … → …
- 188　文字列　割り込みを通知 ／ Interrupt delivered
- 191　文字列　ゲストがリセット ／ Reset by the guest
- 192　文字列　一時停止 ／ Pause
- 193　文字列　再開 ／ Resume
- 194　文字列　ここから記録を再生 ／ Replay begins
- 194　文字列　再生の終わり ／ Replay ends
- 202　文字列　…（部品は …） ／ … (the part has …)
- 211　文字列　理解できない要求 ／ Malformed request
- 214　文字列　…（全 … バイト） ／ … (… bytes in all)
- 216　文字列　データなし ／ no data
- 217　文字列　読み … ／ Read …
- 217　文字列　書き … ／ Write …
- 220　文字列　（失敗） ／  (failed)
- 220　文字列　（障害で失敗） ／  (failed by a fault)
- 221　文字列　（実行せず） ／  (not carried out)
- 222　文字列　（続きが来ない） ／  (no end)
- 226　文字列　ほか … 件 ／ … more
- 232　文字列　温度 … ／ Temperature …
- 233　文字列　補正値 … ／ Offset …
- 234　文字列　上限 … ／ High limit …
- 235　文字列　下限 … ／ Low limit …
- 236　文字列　設定 … ／ Configuration …
- 237　文字列　部品の ID … ／ Device ID …
- 240　文字列　定義に無いレジスター … ／ Register … isn’t in the definition
- 241　文字列　2 バイト以上の書き込みには対応していません ／ Writing more than one byte isn’t supported
- 242　文字列　レジスター不明 ／ Unknown register
- 243　文字列　…、測定時間の設定 … ／ …, integration time set to …
- 244　文字列　定義に無い命令 … ／ Undefined command …
- 245　文字列　測定時間の設定 … は範囲の外です ／ The integration time setting … is out of range
- 246　文字列　読めるのは … バイトだけです ／ Only … bytes can be read
- 248　文字列　測定が終わる前に読みました ／ Read before the measurement was finished
- 248　文字列　測定が終わる前に読みました（前の値 …） ／ Read before the measurement was finished (earlier value: …)
- 250　文字列　まだ測定していません ／ Nothing measured yet

## I2CAnswer（Sources/HanaLima/Views/BoardEventTable.swift:264）

- 267　文字列　（基板が未接続） ／  (board not connected)
- 268　文字列　（基板で扱えない通信） ／  (not possible on the board)
- 269　文字列　（部品がクロックを止めたまま） ／  (the part held the clock)
- 270　文字列　（信号線が 0 のまま） ／  (a line stayed at 0)
- 271　文字列　（結果は不明） ／  (result unknown)

## BoardEvent（Sources/HanaLima/Views/BoardEventTable.swift:276）

- 279　文字列　ゲストの操作 ／ Guest
- 280　文字列　配線の相手の変化 ／ Wire
- 281　文字列　外からの値 ／ From Outside
- 282　文字列　障害による変化 ／ Fault

## GPIODirection（Sources/HanaLima/Views/BoardEventTable.swift:287）

- 290　文字列　未使用 ／ Unused
- 291　文字列　出力 ／ Output
- 292　文字列　入力 ／ Input

## GPIOTrigger（Sources/HanaLima/Views/BoardEventTable.swift:297）

- 300　文字列　なし ／ None
- 301　文字列　0 → 1
- 302　文字列　1 → 0
- 303　文字列　両方の変化 ／ Both edges
- 304　文字列　1 のあいだ ／ While 1
- 305　文字列　0 のあいだ ／ While 0

## BoardFaultSection（Sources/HanaLima/Views/BoardFaultSection.swift:51）
中: BoardFaultSheet ／ 元: BoardTab

- `body`
  - 66　文　実物の部品には、仮想マシンから一度通信すると障害を入れられます。 ／ A fault can be about a real part once the virtual machine has communicated with it.
  - 71　区画　障害 ／ Faults
  - 73　文字列　ゲストに届く値だけを変えます。部品の中の値と、配線の相手の値は変わりません。仮想マシンを停止すると消えます。 ／ Changes only what the guest gets. The values in the part and at the other end of the wire stay as they are. Stopping the virtual machine clears the fault.
  - 74　文字列　記録か再生のあいだは、障害を入れられません。 ／ You can’t add a fault while recording or replaying.
- `row`
  - 84　文字列　消す ／ Dismiss
  - 84　文字列　解除 ／ Clear
  - 86　ボタン　障害を入れる… ／ Add a Fault…
  - 96　文　入っていません。 ／ None.

## BoardFault（Sources/HanaLima/Views/BoardFaultSection.swift:4）

- 7　文字列　通信を失敗させる ／ Transfers fail
- 8　文字列　読み取り値を … に置き換える ／ Read values replaced with …
- 9　文字列　読み取り値のビットを反転する（…） ／ Bits of read values flipped (…)
- 10　文字列　入力を … に固定する ／ Input stuck at …
- 11　文字列　入力を反転する ／ Input inverted
- 12　文字列　変化のたびに … 往復する（… ms 間隔） ／ Each change bounces … times (every … ms)
- 27　文字列　すでに障害が入っています。先に解除してください。 ／ There is a fault already. Clear it first.
- 28　文字列　指定が、この仮想マシンの部品か線に合いません。 ／ This doesn’t fit the parts or lines of this virtual machine.
- 29　文字列　その障害は、もう入っていません。 ／ That fault isn’t there any more.
- 30　文字列　記録か再生のあいだは、障害を入れられません。先に終えてください。 ／ You can’t add a fault while recording or replaying. End that first.

## BoardFaultStatus（Sources/HanaLima/Views/BoardFaultSection.swift:35）

- 40　文字列　解除するまで続きます。 ／ Goes on until you clear it.
- 41　文字列　ゲストがこの線を入力にすると始まります。 ／ Starts when the guest makes this line an input.
- 43　文字列　… 回目の通信から始まります。いま … 回です。 ／ Starts with transfer …. … so far.
- 44　文字列　… 回起きました。解除するまで続きます。 ／ Times struck: …. Goes on until you clear it.
- 45　文字列　… 回起きて、終わりました。 ／ Ended. Times struck: ….
- 45　文字列　… 回のうち、… 回起きました。 ／ Struck … of … times.

## Kind（Sources/HanaLima/Views/BoardFaultSection.swift:109）

- 115　文字列　読み取り値を置き換える ／ Read values replaced
- 116　文字列　読み取り値のビットを反転する ／ Bits of read values flipped
- 117　文字列　通信を失敗させる ／ Transfers fail
- 118　文字列　入力を固定する ／ Input stuck
- 119　文字列　入力を反転する ／ Input inverted
- 120　文字列　変化のたびに行き来する（チャタリング） ／ Each change bounces (contact chatter)

## BoardFaultSheet（Sources/HanaLima/Views/BoardFaultSection.swift:102）
元: BoardFaultSection

- `body`
  - 151　選択　部品 ／ Part
  - 158　文　実物の部品 … ／ Real Part …
  - 163　選択　線 ／ Line
  - 167　選択　種類 ／ Type
  - 171　文字列　ゲストに見せる値（16 進） ／ Value the guest gets (hex)
  - 172　文字列　反転するビット（16 進） ／ Bits to flip (hex)
  - 174　選択　値 ／ Value
  - 180　文字列　往復の回数 ／ Bounces
  - 181　文字列　間隔（ms） ／ Interval (ms)
  - 187　文字列　始める通信（回目） ／ First transfer
  - 188　スイッチ　回数を限る ／ Limit how often
  - 189　文字列　起こす回数 ／ Times
  - 191　文　障害を入れてから数えます。書いてから読む、のようなひとまとまりの通信を 1 回と数えます。 ／ Counted from when you add the fault. A combined transfer, such as a write followed by a read, counts as one.
  - 198　ボタン　キャンセル ／ Cancel
  - 199　ボタン　入れる ／ Add
- 254　文字列　1〜… バイトを、「0C 80」のように入力してください。 ／ Enter 1 to … bytes, such as “0C 80”.
- 256　文字列　この部品からちょうど … バイトを読んで成功した通信が対象です。どのレジスターを読んだかは区別しません。 ／ Affects transfers that successfully read a block of this many bytes from the part: …. The register doesn’t matter. 
- 258　文字列　温度を読むプログラムには、… と見えます。 ／ A program that reads the temperature sees ….
- 259　文字列　この部品への通信を、部品に届けずに失敗させます。同じ通信の中で、それより前の読み書きは実行します。 ／ Transfers to this part fail without reaching it. Reads and writes earlier in the same transfer are carried out.
- 260　文字列　この線を入力として使っているあいだだけ変わります。入れた時点と解除した時点で値が変われば、ゲストに割り込みが届きます。 ／ Only while the guest uses this line as an input. If the value changes when the fault is added or cleared, the guest gets an interrupt.
- 261　文字列　押しボタンの接点のように、値が変わるたびに何度か行き来してから落ち着きます。 ／ As with the contacts of a push button, each change goes back and forth before it settles.

## PartRows（Sources/HanaLima/Views/BoardTab.swift）
中: NumberField ／ 元: BoardTab


## SensorRow（Sources/HanaLima/Views/BoardTab.swift:118）
中: NumberField ／ 元: BoardTab

- `body`
  - 129　文字列　温度 ／ Temperature
  - 130　入力欄　温度 ／ Temperature
  - 139　文　ゲストが書いた補正値 … を足して、… と読めます。 ／ With the offset of … the guest wrote, it reads ….

## LineGrid（Sources/HanaLima/Views/BoardTab.swift:182）
元: BoardTab

- `body`
  - 189　文　名前 ／ Name
  - 190　文　方向 ／ Direction
  - 191　文　値 ／ Value
  - 192　文　外からの値 ／ From Outside
  - 193　文　割り込みの条件 ／ Interrupt
  - 194　文　配線の相手 ／ Wired To
  - 204　文　元の値 … ／ actual …
  - 206　スイッチ　外からの値 ／ From Outside
  - 211　文字列　USB の基板の端子なので、ここからは変えられません。 ／ This line is a pin of the USB board, so it can’t be changed here.
  - 212　文字列　出力が値を決めているので、外からは変えられません。 ／ An output sets the value, so it can’t be changed from outside.
  - 218　ラベル　出力がぶつかっています ／ Two outputs disagree

## BoardEventBar（Sources/HanaLima/Views/BoardTab.swift:228）
元: BoardTab

- `body`
  - 236　選択　表示する通信 ／ Events to Show
  - 237　選択　すべて ／ All
  - 238　文　失敗した通信 ／ Failed Transfers
  - 239　文　障害が変えたもの ／ Changed by Faults
  - 247　文　… 件 ／ …
  - 249　スイッチ　止める ／ Freeze
  - 251　ヘルプ　一覧の表示だけを止めます。通信は記録され続けます。 ／ Stops only the list. Events are still collected.
  - 252　ボタン　最新へ ／ Go to Latest
  - 253　ボタン　消去 ／ Clear
  - 254　メニュー　保存 ／ Save
  - 255　ボタン　すべての出来事（JSON Lines）… ／ All Events (JSON Lines)…
  - 256　ボタン　GPIO の値（VCD）… ／ GPIO Levels (VCD)…
  - 266　ヘルプ　時刻は、起動からの経過時間です。ドライバーが処理した時刻で、ゲストが要求を出した時刻ではありません。 ／ Times count from the start of the virtual machine. They are when the driver handled a request, not when the guest made it.

## BoardTimeBar（Sources/HanaLima/Views/BoardTab.swift:282）
元: BoardTab

- `body`
  - 290　文　選んだ 2 点の差: … ／ Between the two selected: …
  - 292　文　2 つの出来事を選ぶと、時間の差が出ます。 ／ Select two events to see the time between them.
  - 296　文　実物のバスなら、見えている区間の … 以上を使用 ／ A real bus would be busy at least … of the time in view
  - 299　ヘルプ　1 バイトを 9 クロックとして数えた下限です。通信が見えている時間を超えると、その速さの実物では間に合いません。絞り込みに関係なく、すべての通信を数えます。 ／ The least it can be, at 9 clocks a byte. If the transfers take longer than the time in view, a real bus of that speed couldn’t keep up. All transfers count, whatever the filter shows.
  - 301　選択　実物のバスの速さ ／ Speed of a Real Bus
  - 306　ヘルプ　計算に使う速さです。ゲストの通信の速さは変わりません。 ／ Used for the calculation only. The guest’s transfers don’t become faster or slower.
  - 307　ボタン　縮小 ／ Zoom Out
  - 308　ボタン　拡大 ／ Zoom In

## BoardWaveformPane（Sources/HanaLima/Views/BoardTab.swift:320）
中: BoardWaveform ／ 元: BoardTab

- `body`
  - 331　文　計算した波形 ／ Computed Waveform
  - 332　文　測った信号ではありません。実物なら … 以上かかります。 ／ Not a measured signal. A real bus would take at least ….
  - 334　ボタン　VCD に保存… ／ Save as VCD…
  - 345　文　波形は描けません。… ／ There is no waveform. …

## BoardWaveform（Sources/HanaLima/Views/BoardWaveform.swift）
中: Canvas ／ 元: BoardWaveformPane


## BoardTapeSection（Sources/HanaLima/Views/BoardTapeSection.swift:6）
中: BoardComparisonSheet、BoardMismatchView ／ 元: BoardTab

- `body`
  - 23　項目　保存した記録 ／ Saved Recording
  - 24　文　なし ／ None
  - 27　ボタン　記録を始める ／ Start Recording
  - 28　ボタン　再生する ／ Replay
  - 30　ボタン　模擬と比べる… ／ Compare with Simulation…
  - 31　ボタン　書き出す… ／ Export…
  - 32　ボタン　読み込む… ／ Import…
  - 35　項目　記録中 ／ Recording
  - 35　文　… 件 ／ …
  - 37　ボタン　終えて保存 ／ Stop and Save
  - 38　ボタン　破棄 ／ Discard
  - 41　文字列　記録を保存しています… ／ Saving the recording…
  - 43　項目　再生中 ／ Replaying
  - 43　文　… / … 件 ／ … / …
  - 47　ラベル　記録の最後まで、同じ要求が来ました。 ／ Every request matched, up to the end of the recording.
  - 49　ボタン　再生を終える ／ End Replay
  - 55　区画　記録と再生 ／ Record and Replay
  - 58　文　ゲストとのやり取りをすべて記録し、あとで部品の代わりに同じ応答を返します。始める前に、線を使っているゲストのプログラムを終えてください。記録には、ゲストが読み書きした値がそのまま入ります。 ／ Records everything that passes between the guest and the board, to give the same answers later in place of the parts. Before you start, quit the programs in the guest that use the lines. A recording contains the values the guest reads and writes.
  - 59　文　ゲストで試験を実行し、終わったら保存してください。仮想マシンを再起動するか停止すると、記録は失われます。 ／ Run your test in the guest, then save. Restarting or stopping the virtual machine loses the recording.
  - 61　文　ゲストで記録のときと同じ試験を実行してください。センサーの値と外からの値は記録のとおりになり、ここからは変えられません。 ／ Run the same test in the guest as when you recorded. Sensor readings and outside values follow the recording and can’t be changed here.
  - 72　確認　前の記録を置き換えますか？ ／ Replace the Previous Recording?
  - 73　ボタン　記録を始める ／ Start Recording
  - 75　文　新しい記録を保存すると、前の記録は消えます。残すには、先に書き出してください。 ／ Saving a new recording deletes the previous one. To keep it, export it first.

## BoardTapeStatus（Sources/HanaLima/Views/BoardTapeSection.swift:152）

- 155　文字列　ゲストが再起動したので、記録か再生を中止しました。 ／ The guest restarted, which ended the recording or replay.
- 156　文字列　記録が上限（10 万件か 16 MB）を超えたので、中止しました。 ／ The recording exceeded the limit (100,000 entries or 16 MB) and was discarded.

## BoardComparisonSheet（Sources/HanaLima/Views/BoardComparisonSheet.swift:5）
元: BoardTapeSection

- `body`
  - 13　文　記録と模擬の部品の比較 ／ Recording and Simulated Parts
  - 14　文　記録にある要求を、電源を入れた直後の模擬の部品に順に送り、応答を比べます。実物の部品の電源を入れた直後から記録したものを使ってください。 ／ Sends the requests in the recording, in order, to simulated parts that have just been powered on, and compares the answers. Use a recording that begins right after the real part was powered on.
  - 21　ボタン　閉じる ／ Close
- `content`
  - 35　文　記録に、「定義した部品」のアドレスへの通信がありません。 ／ The recording has no transfers to the address of a defined part.
- `section`
  - 43　ラベル　この部品の応答が記録に無いので、… 件の読み書きを比べられません。 ／ The recording has no answers from this part, so its reads and writes can’t be compared: ….
  - 45　ラベル　… 件の読み書きを比べました。定義を直す必要のある違いはありません。 ／ Reads and writes compared: …. Nothing in the definition needs to change.
  - 52　文　… 回。最初は記録の … 件目 ／ Times: …. First at entry … of the recording
  - 55　文　ほかにも違いがあります（… 回）。 ／ There are more differences (times: …).
  - 57　文　ほかの … 件は、部品が応答したか分からないか、直前の要求で応答が違ったので、比べていません。 ／ Not compared: …. It isn’t known whether the part answered, or the answers already differed at the request before.
  - 60　文　部品ごとに違ってよい値の違い: … ／ Differences where parts may vary: …
- 76　文字列　… から … バイト読む ／ Read from … (length …)
- 77　文字列　データを送らずに、アドレスへの応答を確かめる ／ Check for an answer at the address, without data
- 79　文字列　… を読み書きの位置にする ／ Set the position to …
- 80　文字列　… に … バイト書く ／ Write to … (length …)
- 88　文字列　応答の … バイト目… ／ Byte … of the response…
- 89　文字列　… バイト読む ／ Read … bytes
- 90　文字列　データを送らずに、アドレスへの応答を確かめる ／ Check for an answer at the address, without data
- 91　文字列　命令 … を送る ／ Send the command …
- 92　文字列　… バイトをまとめて書く ／ Write … bytes at once
- 98　文字列　記録は …、模擬は … ／ Recorded: …, simulated: …
- 99　文字列　記録は成功、模擬は失敗 ／ Succeeded in the recording, failed in the simulation
- 100　文字列　記録は失敗、模擬は成功 ／ Failed in the recording, succeeded in the simulation

## BoardMismatchView（Sources/HanaLima/Views/BoardTapeSection.swift:83）
元: BoardTapeSection

- `body`
  - 90　文　記録の … 件目と違う要求が来たので、再生を止めました。このあとの要求は断ります。 ／ The replay stopped because a request differed from entry … of the recording. Further requests are refused.
  - 92　文　記録に無い要求が来たので、再生を止めました。このあとの要求は断ります。 ／ The replay stopped because of a request that isn’t in the recording. Further requests are refused.
  - 100　文字列　記録の要求 ／ Recorded Request
  - 101　文字列　今回の要求 ／ This Request
  - 103　文　… 番目のメッセージの、… バイト目から違います。 ／ Message … differs from byte … on.
  - 105　文　… 番目のメッセージが違います。 ／ Message … is different.
  - 108　文字列　記録の要求 ／ Recorded Request
  - 109　文字列　今回の要求 ／ This Request
  - 111　文字列　今回の要求 ／ This Request
  - 112　文　記録では、この要求より先に、配線の相手への要求と外からの変化がありました。 ／ In the recording, a request to the other end of the wire and a change from outside came before this request.
- `row`
  - 117　文字列　なし ／ None
- 123　文字列　… から … バイト読む ／ Read from … (length …)
- 124　文字列　… に … バイト書く ／ Write to … (length …)
- 142　文字列　… の方向を読む ／ Read the direction of …
- 143　文字列　… の方向を「…」にする ／ Set the direction of … to “…”
- 144　文字列　… の値を読む ／ Read the value of …
- 145　文字列　… の値を … にする ／ Set … to …
- 146　文字列　… の割り込みの条件を「…」にする ／ Set the interrupt condition of … to “…”

## BoardTimeline（Sources/HanaLima/Views/BoardTimeline.swift）
中: Canvas ／ 元: BoardTab


## Canvas（Sources/HanaLima/Views/BoardTimeline.swift:20）
元: BoardTimeline

- 32　文字列　クリックすると、いちばん近い出来事を選びます。Shift を押しながらもう 1 つ選ぶと、時間の差が出ます。ピンチか ⌘ とスクロールで拡大します。 ／ Click to select the nearest event. Shift-click another one to see the time between them. Pinch, or scroll with ⌘, to zoom.
- 139　文字列　… 件なし ／ … missed

## ConfigTab（Sources/HanaLima/Views/ConfigTab.swift:9）
中: CodeEditor、ConfigForm、LockedBanner ／ 元: InstanceDetailView

- `body`
  - 58　文字列　読み込めませんでした ／ Couldn't load
- `header`
  - 95　文字列　保存するか元に戻してから切り替えてください ／ Save or revert before switching
  - 102　ボタン　再読み込み ／ Reload
  - 104　ボタン　Finder で表示 ／ Show in Finder
- `footer`
  - 124　文　未保存の変更があります ／ Unsaved changes
  - 127　ボタン　元に戻す ／ Revert
  - 129　ボタン　保存 ／ Save
- 160　文字列　「…」には NIC 0 が付いたままです ／ “…” Still Has NIC 0
- 195　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 199　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 203　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 207　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 211　文字列　… の設定を保存できません ／ Can’t Save the Settings of …

## Mode（Sources/HanaLima/Views/ConfigTab.swift:10）

- 17　文字列　フォーム ／ Form

## ConfigForm（Sources/HanaLima/Views/ConfigTab.swift）
中: AnsibleSection、BoardSection、ClipboardSection、DiskLocationSection、DiskSection、DisposableSection、FaultDiskSection、GuestClockSection、HardwareSection、MountSection、NetworkSection、PortForwardSection、ProvisionSection、WirelessSection ／ 元: ConfigTab


## AnsibleSection（Sources/HanaLima/Views/AnsibleSection.swift:9）
中: AnsibleToolButtons、RemoveButton ／ 元: ConfigForm

- 18　文字列　ansible-playbook を探しています。 ／ Looking for ansible-playbook.
- 19　文字列　ansible-playbook が見つかりません。 ／ ansible-playbook was not found.
- 20　文字列　Playbook を選んでください。 ／ Choose a playbook.
- 21　文字列　起動すると実行できます。 ／ Available once the virtual machine is running.
- 22　文字列　起動の完了を待っています。 ／ Waiting for the start to finish.
- 23　文字列　処理中は実行できません。 ／ Not available while another operation is in progress.
- 24　文字列　一時停止中は実行できません。 ／ Can’t run while paused.
- 25　文字列　この仮想マシンに対して Playbook を実行し、出力を表示します。 ／ Runs the playbook against this virtual machine and shows the output.
- `body`
  - 42　入力欄　追加の引数 ／ Extra Arguments
  - 50　ボタン　実行 ／ Run
  - 56　文　前回: … · 成功 ／ Last run: … · succeeded
  - 59　文　前回: … · 失敗（終了コード …） ／ Last run: … · failed (exit code …)
  - 63　文　前回: … · 中止 ／ Last run: … · canceled
  - 69　区画　Ansible
  - 71　文　HanaLima はインベントリ …（グループ [hanalima]、ホスト lima-<名前>）を書き、ssh を Lima の ssh.config に向けます。実行は Playbook のあるフォルダで ansible-playbook -i … --limit lima-<名前> <Playbook> を行うので、隣の roles/、group_vars/、ansible.cfg が使われます。同じインベントリはターミナルから -i で使えます。Lima のユーザーはパスワードなしで sudo できるので、become: true は設定なしで動きます。Playbook は Ansible の流儀で冪等に書いてください（HanaLima は「一度だけ」の印を付けません）。pyenv の shim を使っている場合、Playbook のフォルダの .python-version が指す Python に ansible が入っている必要があります。 ／ HanaLima writes the inventory … (group [hanalima], host lima-<name>) and points ssh at Lima’s ssh.config. It runs ansible-playbook -i … --limit lima-<name> <playbook> in the playbook’s folder, so the roles/, group_vars/ and ansible.cfg next to it apply. The same inventory can be used from the terminal with -i. Lima’s user has passwordless sudo, so become: true works without any settings. Write playbooks to be idempotent in Ansible’s own way (HanaLima does not mark them as “run once”). With a pyenv shim, the Python named by .python-version in the playbook’s folder must have ansible installed.
- `toolRow`
  - 98　文　ansible-playbook を探しています… ／ Looking for ansible-playbook…
  - 102　ラベル　設定で指定した場所（…）は動かなかったので、見つかったものを使います。 ／ The location set in Settings (…) did not run, so the one found is used instead.
  - 105　項目　ansible-playbook
  - 120　文　ansible-playbook が見つかりません。 ／ ansible-playbook was not found.
  - 125　文　brew install ansible か pip install ansible で入れてください。別の場所にあるときは「場所を指定…」で選べます。 ／ Install it with brew install ansible or pip install ansible. If it is somewhere else, choose it with “Choose Location…”.
- `playbookRow`
  - 134　項目　Playbook
  - 142　文　未選択 ／ Not chosen
  - 144　ボタン　選択… ／ Choose…
  - 147　ヘルプ　Playbook の選択を外します（記録した引数と前回の結果も消えます）。 ／ Clears the playbook (the recorded arguments and the last result are cleared too).
- 158　文字列　選択 ／ Choose
- 159　文字列　この仮想マシンで実行する Playbook（.yml / .yaml）を選んでください。 ／ Choose the playbook (.yml / .yaml) to run on this virtual machine.

## AnsibleToolButtons（Sources/HanaLima/Views/AnsibleSection.swift:168）
元: AnsibleSection、SettingsView

- 172　文字列　場所を指定… ／ Choose Location…
- `body`
  - 177　ボタン　既定に戻す ／ Use Default
  - 182　ヘルプ　Homebrew、pyenv、~/.local/bin などの通常の場所から探し直します。 ／ Looks again in the usual places, such as Homebrew, pyenv and ~/.local/bin.
- 195　文字列　選択 ／ Choose
- 196　文字列　ansible-playbook の実行ファイルを選んでください。 ／ Choose the ansible-playbook executable.

## RemoveButton（Sources/HanaLima/Views/ConfigTab.swift:834）
元: AnsibleSection、DiskSection、MountSection、NetworkEditorSheet、NetworkSection、PortForwardSection、ProvisionSection

- 835　文字列　削除 ／ Delete

## BoardSection（Sources/HanaLima/Views/BoardSection.swift:7）
中: AtomS3WriterSheet、BoardEditorSheet、PinMismatch ／ 元: ConfigForm

- `body`
  - 29　文字列　設定を保存するか、元に戻してから変更してください。 ／ Save or revert the settings before changing this.
  - 30　区画　仮想 I2C・GPIO ／ Virtual I2C and GPIO
  - 34　項目　構成 ／ Contents
  - 36　文　定義のファイルに、この HanaLima では編集できない内容があります。 ／ The definition file has contents that this HanaLima can’t edit.
  - 43　ボタン　編集… ／ Edit…
  - 48　ボタン　外す… ／ Remove…
  - 52　文　Linux の標準のドライバーで使える、模擬の I2C の部品と GPIO の線を付けます。 ／ Adds simulated I2C parts and GPIO lines that work with the standard Linux drivers.
  - 53　ボタン　追加… ／ Add…
  - 79　アラート　「…」から仮想 I2C・GPIO を外しますか？ ／ Remove the virtual I2C and GPIO from “…”?
  - 80　ボタン　キャンセル ／ Cancel
  - 81　ボタン　外す ／ Remove
  - 86　文　部品と GPIO の線の定義と、再生用の記録も削除されます。この操作は取り消せません。 ／ The definitions of the parts and GPIO lines and the recording for replay are deleted too. This can’t be undone.
- `hardware`
  - 96　項目　実物の I2C・GPIO（USB の基板） ／ Real I2C and GPIO (USB Board)
  - 98　ボタン　なし ／ None
  - 103　文　… …（「…」が使用） ／ … … (used by “…”)
  - 108　文　なし ／ None
  - 113　項目　基板（RP2040-Zero）のファームウェア ／ Board Firmware (RP2040-Zero)
  - 114　ボタン　Finder で表示 ／ Show in Finder
  - 119　項目　基板（AtomS3 Lite）のファームウェア ／ Firmware for the Board (AtomS3 Lite)
  - 120　ボタン　書き込む… ／ Write…
  - 123　文　RP2040-Zero の BOOT ボタンを押しながら USB で Mac につなぎ、現れたディスク「RPI-RP2」に、「Finder で表示」のファイルをコピーしてください。 ／ Connect the RP2040-Zero to your Mac with USB while holding its BOOT button, then copy the file from “Show in Finder” to the disk “RPI-RP2” that appears.
  - 129　ラベル　この基板は、いま Mac につながっていません。 ／ This board isn’t connected to the Mac now.
  - 134　文　… を線に使っているので、I2C の通信は基板に届きません。基板を使う仮想マシンは一時停止できません。 ／ … is used as a line, so I2C transfers don’t reach the board. A virtual machine that uses a board can’t be paused.
  - 136　文　「実物を使う」にした部品と、部品を追加していないアドレスへの通信は、基板の実物の部品に届きます。基板を使う仮想マシンは一時停止できません。 ／ Transfers to parts set to “Use Real Part”, and to addresses without a part here, go to the real parts on the board. A virtual machine that uses a board can’t be paused.
  - 137　ラベル　Linux のバージョンによっては、部品の応答を待つプログラムを Ctrl-C や kill で止めると、ゲストのメモリが壊れることがあります。 ／ With some versions of Linux, stopping a program with Ctrl-C or kill while it waits for a part can corrupt the guest’s memory.
  - 142　ラベル　「実物を使う」にした部品があります。USB の基板を選ぶまで、その部品への通信は失敗します。 ／ Some parts are set to “Use Real Part”. Transfers to them fail until you choose a USB board.
  - 146　文　仮想マシンを一度起動すると、USB の基板を選べます。 ／ Start the virtual machine once to choose a USB board.
- 153　文字列　USB の基板を変更できませんでした ／ Couldn’t Change the USB Board
- 173　文字列　I2C の部品：…、GPIO の線：…、配線：… ／ I2C parts: …, GPIO lines: …, wires: …

## AtomS3WriterSheet（Sources/HanaLima/Views/AtomS3WriterSheet.swift:5）
元: BoardSection

- `body`
  - 21　文　AtomS3 Lite へのファームウェアの書き込み ／ Write Firmware to an AtomS3 Lite
  - 26　文　書き込んでいます。終わるまで USB ケーブルを抜かないでください。 ／ Writing. Don’t disconnect the USB cable until it’s done.
  - 29　ラベル　書き込みが完了し、基板が起動しました。 ／ The firmware was written, and the board has started.
  - 30　文　「実物の I2C・GPIO（USB の基板）」で、AtomS3 Lite … を選べます。仮想マシンが動いているときは、停止してから選んでください。 ／ You can now choose the AtomS3 Lite … in “Real I2C and GPIO (USB Board)”. If the virtual machine is running, stop it first.
  - 41　ボタン　キャンセル ／ Cancel
  - 42　ボタン　書き込む ／ Write
  - 44　ボタン　閉じる ／ Close
  - 46　ボタン　閉じる ／ Close
  - 47　ボタン　やり直す ／ Try Again
  - 48　ボタン　閉じる ／ Close
- `choice`
  - 82　文　AtomS3 Lite … のファームウェアを、このアプリに入っているものに書き換えます。ボタンを押す必要はありません。 ／ Replaces the firmware of the AtomS3 Lite … with the one in this app. You don’t need to press a button.
  - 83　文　まだファームウェアを書き込んでいない AtomS3 Lite に書き込むときは、USB で Mac につないでください。 ／ To write to an AtomS3 Lite that doesn’t have the firmware yet, connect it to your Mac with USB.
  - 85　文　リセットボタンを、内部の緑の LED が点くまで長押ししてください。 ／ Hold down its reset button until the green LED inside lights up.
  - 86　文　いまのプログラムは消えます。HanaLima は、元のプログラムを保存しません。 ／ The program on it now will be erased. HanaLima doesn’t keep a copy of it.
  - 87　スイッチ　つないだ機器は AtomS3 Lite で、緑の LED が点くまで長押ししました ／ The connected device is an AtomS3 Lite, and I held its button down until the green LED lit up
  - 88　文　AtomS3 Lite とほかの機器は、自動では見分けられません。見つかった機器: … ／ HanaLima can’t tell an AtomS3 Lite from other devices. Device found: …
  - 91　文　AtomS3 Lite を USB で Mac につないでください。 ／ Connect the AtomS3 Lite to your Mac with USB.
  - 92　文　つないでも表示が変わらないときは、リセットボタンを、内部の緑の LED が点くまで長押ししてください。 ／ If nothing changes here when you connect it, hold down its reset button until the green LED inside lights up.

## AtomS3Writer（Sources/HanaLima/Views/AtomS3WriterSheet.swift:125）

- 128　文字列　この基板は、仮想マシンかほかのアプリが使っています。停止してから、やり直してください。 ／ A virtual machine or another app is using this board. Stop it, then try again.
- 129　文字列　書き込み先を 1 台に決められません。書き込む AtomS3 Lite だけを残し、ほかの ESP32 の機器と基板を外してください。 ／ There is more than one device to write to. Leave only the AtomS3 Lite you want to write to, and disconnect other ESP32 devices and boards.
- 130　文字列　書き込める状態になっていません。リセットボタンを、内部の緑の LED が点くまで長押ししてから、やり直してください。 ／ The device isn’t ready for writing. Hold down its reset button until the green LED inside lights up, then try again.
- 131　文字列　つないだ機器は AtomS3 Lite ではないので、書き込みませんでした。元のプログラムは残っています。 ／ Nothing was written because the connected device isn’t an AtomS3 Lite. Its program is still there.
- 132　文字列　つないだ機器は、ほかのプログラムを書き込めないように設定されています。書き込みませんでした。 ／ The connected device is set up to refuse other programs. Nothing was written.
- 133　文字列　書き込みを始められませんでした。USB ケーブルを挿し直してから、やり直してください。 ／ Couldn’t start writing. Reconnect the USB cable, then try again.
- 134　文字列　書き込みが途中で止まりました。USB ケーブルを挿し直し、リセットボタンを内部の緑の LED が点くまで長押ししてから、やり直してください。 ／ Writing stopped partway. Reconnect the USB cable, hold down the reset button until the green LED inside lights up, then try again.
- 135　文字列　書き込みは完了しましたが、基板の起動を確かめられませんでした。USB ケーブルを挿し直してください。 ／ The firmware was written, but HanaLima couldn’t confirm that the board has started. Reconnect the USB cable.

## PinMismatch（Sources/HanaLima/Views/BoardSection.swift:178）
元: BoardEditorSheet、BoardSection

- `body`
  - 184　ラベル　GPIO の線が … の端子につながっていますが、選んだ基板は … です。端子を選び直すまで、この基板は使えません。 ／ The GPIO lines are connected to pins of the …, but the chosen board is of another kind (…). It can’t be used until you choose other pins.

## BoardEditorSheet（Sources/HanaLima/Views/BoardSection.swift:191）
中: LineEditorRow、PartEditorRows、PinMismatch、SensorEditorRow ／ 元: BoardSection

- `body`
  - 206　文字列　仮想 I2C・GPIO の追加 ／ Add Virtual I2C and GPIO
  - 206　文字列　仮想 I2C・GPIO の編集 ／ Edit Virtual I2C and GPIO
  - 211　ボタン　センサーを追加 ／ Add Sensor
  - 214　区画　温度センサー（TMP117） ／ Temperature Sensors (TMP117)
  - 216　文　温度は起動したときの値です。実行中は「基板」タブで変えられます。 ／ The temperature is the value at startup. While the virtual machine is running, you can change it in the Board tab.
  - 220　メニュー　部品を追加 ／ Add Part
  - 225　ボタン　YAML のファイルから読み込む… ／ Import from YAML File…
  - 229　区画　定義した部品 ／ Defined Parts
  - 231　文　レジスターか命令の表と、測定値を YAML のファイルに書いた部品です。ファイルの中身を写すので、元のファイルを変えたときは読み込み直してください。「実物を使う」にすると、定義を残したまま、そのアドレスへの通信を USB の基板の部品に渡します。基板は、保存したあとに設定タブの「実物の I2C・GPIO（USB の基板）」で選びます。「基板」タブの一覧の「意味」は、実物の部品でも定義から読み取ります。 ／ Parts whose registers or commands, and values, are written in a YAML file. The contents are copied, so import the file again after you change it. “Use Real Part” keeps the definition and sends transfers for that address to the part on the USB board. After saving, choose the board in the Settings tab at “Real I2C and GPIO (USB Board)”. The “Meaning” column in the Board tab goes by the definition for real parts too.
  - 235　ボタン　線を追加 ／ Add Line
  - 239　区画　GPIO の線 ／ GPIO Lines
  - 241　文　配線した 2 本の線は、片方の出力をもう片方で読めます。線を USB の基板の端子につなぐと、実物の部品とやり取りできます。端子は 1 種類の基板から選びます。AtomS3 Lite の G1 を選ぶと、差し込み口を GPIO に使うので、実物の I2C は使えなくなります。基板との接続が切れると、端子の出力は解除されます。並べ替えると、ゲストで使う線の番号が変わります。 ／ When two lines are wired together, the output of one can be read on the other. A line that is connected to a pin of the USB board works with real parts. Choose the pins from one kind of board. G1 of the AtomS3 Lite makes its socket a GPIO input, so real I2C parts can’t be used then. When the connection to the board is lost, its pins stop being outputs. Reordering the lines changes the line numbers that the guest uses.
  - 253　ボタン　キャンセル ／ Cancel
  - 256　文字列　追加 ／ Add
  - 256　文字列　保存 ／ Save
- 287　文字列　「…」を読み込めません。… ／ “…” can’t be imported. …
- 303　文字列　「…」を書き出せません。… ／ “…” can’t be exported. …

## SensorEditorRow（Sources/HanaLima/Views/BoardSection.swift:321）
元: BoardEditorSheet

- `body`
  - 327　文　アドレス ／ Address
  - 328　選択　アドレス ／ Address
  - 335　スイッチ　実物を使う ／ Use Real Part
  - 337　文　温度 ／ Temperature
  - 338　入力欄　温度 ／ Temperature
  - 344　ボタン　センサーを削除 ／ Delete Sensor

## PartEditorRows（Sources/HanaLima/Views/BoardSection.swift:350）
元: BoardEditorSheet

- `body`
  - 370　文　アドレス ／ Address
  - 371　入力欄　アドレス ／ Address
  - 375　ボタン　部品を削除 ／ Remove Part
  - 379　スイッチ　実物を使う ／ Use Real Part
  - 381　ボタン　YAML に書き出す… ／ Export as YAML…

## LineEditorRow（Sources/HanaLima/Views/BoardSection.swift:400）
元: BoardEditorSheet

- `body`
  - 408　入力欄　名前 ／ Name
  - 411　文　配線の相手 ／ Wired To
  - 413　ボタン　なし ／ None
  - 419　区画　… の端子 ／ Pins of the …
  - 432　文　なし ／ None
  - 436　文字列　配線の相手 ／ Wired To
  - 438　ボタン　上へ移動 ／ Move Up
  - 439　ボタン　下へ移動 ／ Move Down
  - 440　ボタン　線を削除 ／ Delete Line

## HardwareSection（Sources/HanaLima/Views/ConfigTab.swift:291）
元: ConfigForm

- `body`
  - 298　区画　ハードウェア ／ Hardware
  - 301　項目　仮想 CPU ／ CPUs
  - 301　文　… コア ／ … cores
  - 304　項目　メモリ ／ Memory
  - 307　項目　ディスク ／ Disk
  - 309　文　ディスクは拡張のみ可能です（縮小はできません）。 ／ Disks can only grow (they can't be shrunk).
  - 313　文　画面（ディスプレイ） ／ Display
  - 315　文字列　起動すると仮想マシンの画面ウィンドウが開きます。概要タブに画面のサムネイルを表示します。 ／ Opens the VM's display window when it starts, and shows a live thumbnail in the Overview tab.
  - 316　文字列　起動すると仮想マシンの画面ウィンドウが開きます（QEMU ではサムネイルは表示できません）。 ／ Opens the VM's display window when it starts (QEMU VMs can't show a thumbnail).
  - 324　選択　仮想化方式 ／ Virtualization
  - 330　文　HanaLima のドライバー（VZ） ／ HanaLima's Driver (VZ)
  - 331　文　VZ（Lima） ／ VZ (Lima)
  - 337　文　どちらも Virtualization.framework で、ディスクと EFI の変数はそのまま引き継ぎます。HanaLima のドライバーでは、画面を閉じて開き直せ、コンソールタブでシリアルコンソールが使え、ターミナルの limactl からも使えます（HanaLima がドライバーを Lima の置き場所に写します）。HanaLima を入れていない Mac では起動できなくなります。 ／ Both run on Virtualization.framework and keep the disk and EFI variables as they are. With HanaLima's driver the screen can be closed and reopened, the Console tab gets a serial console, and the terminal's limactl works too (HanaLima places the driver where Lima looks). A Mac without HanaLima can no longer start it.

## DisposableSection（Sources/HanaLima/Views/ConfigTab.swift:355）
元: ConfigForm

- `body`
  - 368　スイッチ　使い捨てモード ／ Disposable Mode
  - 369　文　起動のたびに今のディスクの複製で動かし、停止したら複製を捨てます。今のディスクは変わりません。 ／ Each start runs on a copy of the current disk, and the copy is discarded at stop. The current disk stays unchanged.
  - 375　ラベル　書き込みを許した共有フォルダと、VM に渡した USB 機器に書いたものは残ります。変更を残したい回は、起動する前にオフにします。 ／ Writes to shared folders that allow writing and to USB devices passed to the virtual machine are kept. To keep the changes of a run, turn this off before starting it.
  - 379　アラート　「…」を使い捨てにしますか？ ／ Make “…” Disposable?
  - 380　ボタン　キャンセル ／ Cancel
  - 381　ボタン　使い捨てにする ／ Make Disposable
  - 383　文　停止と再起動のたびに、ゲストで変えた起動ディスクと EFI の内容を捨てます。残したいファイルは、止める前に Mac へ取り出してください。  止めても残るもの: 書き込みを許した共有フォルダへの書き込み、VM に渡した USB 機器への書き込み、Mac へ取り出したファイル、ネットワークの先に送ったもの。  使い捨ての仮想マシンでは、休止、救出起動、スナップショットを戻す操作、ディスクの移動は使えません。変更を残したい回は、起動する前にオフにします。  設定を保存すると有効になります。 ／ Every stop and restart discards what the guest changed on the boot disk and in the EFI store. Fetch any files you want to keep to your Mac before stopping.  What stays after a stop: writes to shared folders that allow writing, writes to USB devices passed to the virtual machine, files fetched to your Mac, and anything sent over the network.  A disposable virtual machine can’t hibernate, use a rescue boot, restore a snapshot, or move its disk. To keep the changes of a run, turn this off before starting it.  This takes effect when you save the settings.

## GuestClockSection（Sources/HanaLima/Views/ConfigTab.swift:389）
元: ConfigForm

- `body`
  - 402　選択　Mac と同じ ／ Same as the Mac
  - 405　ラベル　時計の速さ ／ Clock Speed
  - 406　文　ゲストの時計だけを遅くします。計算やディスク、ネットワークの速さは変わらないので、ゲストからは速く見えます。 ／ Slows down only the guest’s clock. Its CPU, disk and network run as fast as before, so they look faster from inside the guest.
  - 410　スイッチ　起動時の日時を指定する ／ Set the Date at Start
  - 411　文　起動するたびに、ゲストの時計が指定した日時から進みます。2038 年問題の確認などに使えます。Mac の時計は変わりません。 ／ Each time the virtual machine starts, the guest’s clock runs on from the date you choose. Use it to look for year 2038 problems, for example. The Mac’s clock doesn’t change.
  - 418　文　日時（UTC） ／ Date (UTC)
  - 419　文　Mac の現地時刻では … です。 ／ … in the Mac’s local time.
  - 423　文　過ぎた日時からは起動できません。これから先の日時を選んでください。 ／ The guest can’t start at a date that has passed. Choose a later one.
  - 430　文字列　起動と停止にも時間がかかります。 ／ Starting and stopping take longer too.
  - 431　文字列　起動と停止にも時間がかかります。時刻合わせは止まり、ゲストの日時は Mac より遅れていきます。日時のずれで、HTTPS の証明書の確認に失敗することがあります。 ／ Starting and stopping take longer too. Time synchronization is off, so the guest’s date falls behind the Mac’s. HTTPS certificate checks can fail because of the wrong date.
  - 435　ラベル　時刻合わせは止まります。先の日時では、HTTPS の証明書が期限切れと判定されます。この起動で書いたファイルやログには先の日時が残るので、使い捨てモードか複製した仮想マシンで試してください。ゲストの OS が作られてから 15 年より先の日時では起動できません（Ubuntu 26.04 では 2041 年 9 月ごろまで）。 ／ Time synchronization stops. At a later date, HTTPS certificates look expired. Files and logs written during such a boot keep the later date, so try this in disposable mode or in a copy of the virtual machine. The guest can’t start at a date more than 15 years after its OS was built (about September 2041 for Ubuntu 26.04).

## FaultDiskSection（Sources/HanaLima/Views/ConfigTab.swift:444）
中: FaultDiskDetails ／ 元: ConfigForm

- `body`
  - 456　文字列　設定を保存するか、元に戻してからディスクを変更してください。 ／ Save or revert the settings before changing the disk.
  - 458　区画　障害を入れられるディスク ／ Fault Disk
  - 461　ボタン　外す ／ Remove
  - 465　項目　サイズ ／ Size
  - 468　ボタン　作成して付ける ／ Create and Attach
  - 474　文　外したディスク（…） ／ Detached disk (…)
  - 478　文　壊れたセクタの登録数：… ／ Bad sector entries: …
  - 480　文　表を読めません ／ Can’t read the table
  - 484　ボタン　付ける ／ Attach
  - 486　ボタン　削除… ／ Delete…
  - 493　文　別のディスクを付けるには、先に今のディスクを外してください。 ／ To attach another disk, detach the current one first.
  - 497　アラート　外したディスクを削除しますか？ ／ Delete the Detached Disk?
  - 500　ボタン　キャンセル ／ Cancel
  - 501　ボタン　削除 ／ Delete
  - 504　文　「…」のデータと壊れたセクタの設定がすべて削除されます。この操作は取り消せません。 ／ All data and bad sector settings on “…” will be deleted. You can’t undo this action.

## FaultDiskDetails（Sources/HanaLima/Views/FaultTab.swift:6）
中: CopyableText ／ 元: FaultDiskSection、FaultTab

- `body`
  - 13　項目　サイズ ／ Size
  - 14　項目　ゲストでの名前 ／ Name in the Guest

## FaultScenarioDraft（Sources/HanaLima/Views/FaultTab.swift:463）

- 468　文字列　壊れたセクタを足す · … · … ／ Add bad sectors · … · …
- 472　文字列　…（… バイト目から末尾まで） ／ … (from byte … to the end)
- 473　文字列　…（… バイト目から … バイト） ／ … (… bytes from byte …)
- 475　文字列　壊れたセクタを足す · … · … · セクタは開始のときに調べる ／ Add bad sectors · … · … · sectors checked at the start
- 484　文字列　… 個の範囲、… セクタ ／ … ranges, … sectors
- 486　文字列　セクタ …〜…（… 個） ／ Sectors …–… (…)

## FaultScenario（Sources/HanaLima/Views/FaultTab.swift:502）

- 494　文字列　壊れたセクタを足す · … · … ／ Add bad sectors · … · …
- 495　文字列　… 秒待つ ／ Wait … s
- 505　文字列　YAML を読めません: … ／ Can’t read the YAML: …
- 506　文字列　手順は 1〜64 個にしてください（いまは … 個）。 ／ Use 1 to 64 steps (now …).
- 507　文字列　手順 …: … ／ Step …: …
- 508　文字列　手順 …: waitSeconds は 1〜3,600 にしてください。 ／ Step …: waitSeconds must be 1–3,600.
- 509　文字列　手順 …: 電源断は最後の手順にだけ置けます。 ／ Step …: a power cut can only be the last step.
- 511　文字列　手順 …: ゲストがフラッシュを使わないため、電源断とフラッシュ回数の条件は使えません。 ／ Step …: the guest doesn’t use flushes, so a power cut and a flush-count trigger aren’t available.

## FaultScenarioRun（Sources/HanaLima/Views/FaultTab.swift:516）

- 519　文字列　すべての手順を終えました ／ All steps finished
- 520　文字列　電源断で終わりました ／ Ended with a power cut
- 521　文字列　中止しました ／ Cancelled
- 522　文字列　30 分以内に発動の条件を満たさず、終わりました ／ Ended: the trigger wasn’t met within 30 minutes
- 523　文字列　仮想マシンの停止で終わりました ／ Ended: the virtual machine stopped
- 524　文字列　ゲストの再起動で終わりました ／ Ended: the guest restarted
- 525　文字列　手順を始められず、終わりました ／ Ended: a step couldn’t start

## DiskFaultSpec（Sources/HanaLima/Views/FaultTab.swift:530）

- 533　文字列　I/O エラー ／ I/O Error
- 534　文字列　応答の停止 ／ Hang
- 535　文字列　電源断 ／ Power Cut
- 536　文字列　遅延 ／ Delay

## FaultArmForm（Sources/HanaLima/Views/FaultTab.swift:541）

- 544　文字列　今すぐ発動 ／ Now
- 545　文字列　書き込みの成功回数 ／ Successful Writes
- 546　文字列　フラッシュの成功回数 ／ Successful Flushes

## CopyableText（Sources/HanaLima/Views/OverviewTab.swift:186）
元: FaultCutDetailView、FaultCutRows、FaultDiskDetails、OverviewTab

- `body`
  - 203　ヘルプ　コピー ／ Copy

## ClipboardSection（Sources/HanaLima/Views/ConfigTab.swift:511）
元: ConfigForm

- `body`
  - 522　スイッチ　Mac のクリップボードを共有 ／ Share the Mac’s Clipboard
  - 523　文　画面のデスクトップ（GNOME など）で、Mac とゲストのあいだでテキストをコピー・貼り付けできます。ゲストに spice-vdagent が要ります（プロビジョニングの例「デスクトップのゲスト」）。テキストのコンソールでは働きません。次の起動から有効です。 ／ Copy and paste text between the Mac and the guest’s desktop (GNOME and the like). The guest needs spice-vdagent (the provisioning example “Desktop guest”). It has no effect on a text console. Takes effect at the next start.
  - 526　ラベル　動いているあいだ、ゲストは Mac のクリップボードを読み、書き換えられます。 ／ While it runs, the guest can read and replace the Mac’s clipboard.
  - 529　ラベル　隔離した仮想マシンです。怪しいソフトウェアを試すなら、オフのままにしてください。 ／ This virtual machine is isolated. If you try suspicious software in it, leave this off.
  - 533　文　画面がオフなので働きません。 ／ This has no effect while the display is off.
  - 537　文　休止中に変えると、保存した状態から再開できなくなります（捨てて起動することになります）。 ／ Changing this while the VM is hibernated keeps it from resuming the saved state (it will have to be discarded to start).

## NetworkSection（Sources/HanaLima/Views/ConfigTab.swift:549）
中: RemoveButton ／ 元: ConfigForm

- `body`
  - 559　スイッチ　NIC 0: Lima のユーザーモード NAT ／ NIC 0: Lima's User-Mode NAT
  - 561　文字列　外しています（隔離）。仮想マシンから届くのは、下に追加した NIC の先だけです。SSH は vsock を通ります（systemd 256 以降のゲストはそのまま。Alpine や古い systemd のゲストは、usernet を付けて一度起動すると HanaLima が socat を入れて同じ経路を作ります）。 ／ Off (isolated). The VM reaches only what the NICs added below lead to. SSH goes over vsock (built into guests with systemd 256 or later; for Alpine and older systemd, boot once with usernet on and HanaLima installs socat to provide the same route).
  - 562　文字列　Lima と同じ、インターネットと Mac の 127.0.0.1 に届く NIC です。外すと、仮想マシンをホストから切り離せます（HanaLima のドライバーだけの機能）。 ／ The same NIC Lima gives every VM, reaching the internet and the Mac's 127.0.0.1. Turn it off to cut the VM off from the host (HanaLima's driver only).
  - 565　ラベル　隔離中は、起動のたびに HanaLima のドライバーが Lima のホスト側の名前解決（hostResolver）と containerd（nerdctl）を無効にし、eth0 を待たずに起動させます。この lima.yaml の設定は変えません（NIC 0 を戻すとそのまま効きます）。 ／ While isolated, at every start HanaLima's driver turns off Lima's host-side name resolution (hostResolver) and containerd (nerdctl), and lets the boot go on without waiting for eth0. Those settings in lima.yaml are left as they are (they apply again once NIC 0 is back).
  - 569　項目　NIC 0
  - 569　文　ユーザーモード NAT（常に有効） ／ User-mode NAT (always on)
  - 575　選択　NIC …
  - 582　文　自動 ／ Automatic
  - 582　入力欄　MAC アドレス ／ MAC Address
  - 592　ラベル　socket_vmnet のネットワーク（…）と HanaLima の仮想ネットワーク（…）を同時に使います。HanaLima では動作を確認済みですが、macOS の不具合（FB25122122）のため、起動時に確認を表示します。 ／ Uses socket_vmnet networks (…) and HanaLima virtual networks (…) together. This works in HanaLima, but because of a macOS bug (FB25122122) you'll be asked to confirm when starting.
  - 596　メニュー　NIC を追加 ／ Add NIC
  - 604　区画　ネットワーク ／ Networks
  - 607　文字列　HanaLima の仮想ネットワーク（NAT・ホストオンリー・ブリッジ）と vzNAT は管理者権限なしで使えます。lima:shared / host / bridged は Lima の従来方式（socket_vmnet）です。 ／ HanaLima's virtual networks (NAT, host-only, bridged) and vzNAT work without administrator rights. lima:shared, host and bridged are Lima's classic networks (socket_vmnet).
  - 608　文字列　HanaLima の仮想ネットワーク（NAT・ホストオンリー・ブリッジ）と vzNAT は管理者権限なしで使えます。 ／ HanaLima's virtual networks (NAT, host-only, bridged) and vzNAT work without administrator rights.
- 634　文字列　vzNAT（NAT・高速） ／ vzNAT (NAT, fast)
- 639　文字列　ホストオンリー … ／ Host-only …
- 640　文字列　ブリッジ … ／ Bridge …
- 641　文字列　VM 間ネットワーク … ／ VM-to-VM network …
- 644　文字列　lima:…（…） ／ lima:… (…)
- 650　文字列　削除したネットワーク「…」 ／ Deleted network “…”
- 659　文字列　vzNAT は VZ でのみ使えます。 ／ vzNAT is available only for VZ.
- 662　文字列　networks.yaml に「…」が定義されていません。 ／ “…” is not defined in networks.yaml.
- 665　文字列　socket_vmnet が未インストールのため、このままでは起動に失敗します。HanaLima の仮想ネットワークに切り替えるか、Lima の手順で socket_vmnet を導入してください。 ／ socket_vmnet isn't installed, so this virtual machine won't start. Switch to a HanaLima virtual network, or install socket_vmnet by following Lima's instructions.
- 670　文字列　このネットワークは削除されています。この NIC を外してください。 ／ This network was deleted. Remove this NIC.
- 673　文字列　ソケット … が見つかりません。 ／ Socket … not found.

## MountSection（Sources/HanaLima/Views/ConfigTab.swift:682）
中: RemoveButton ／ 元: ConfigForm

- `body`
  - 688　文　共有フォルダはありません ／ No shared folders
  - 693　入力欄　ホストのフォルダ ／ Host Folder
  - 695　ボタン　選択… ／ Choose…
  - 700　文　ホストと同じパス ／ Same as host
  - 700　入力欄　ゲスト側のパス ／ Path in Guest
  - 702　スイッチ　ゲストからの書き込みを許可 ／ Allow Writes from Guest
  - 705　ボタン　共有フォルダを追加 ／ Add Shared Folder
  - 710　区画　共有フォルダ ／ Shared Folders
- 719　文字列　選択 ／ Choose

## PortForwardSection（Sources/HanaLima/Views/ConfigTab.swift:729）
中: RemoveButton ／ 元: ConfigForm

- `body`
  - 735　文　明示的なポートフォワードはありません（ゲストで待ち受けたポートは自動で転送されます） ／ No explicit port forwards (ports the guest listens on are forwarded automatically)
  - 746　ヘルプ　この規則は YAML モードで編集してください ／ Edit this rule in YAML mode
  - 748　文　127.0.0.1
  - 748　入力欄　ホスト IP ／ Host IP
  - 750　文　:
  - 751　入力欄　ホスト ／ Host
  - 752　文　同じ ／ Same
  - 755　入力欄　ゲスト ／ Guest
  - 758　選択　既定 ／ Default
  - 759　文　TCP
  - 760　文　UDP
  - 761　文　TCP+UDP
  - 771　ボタン　ポートフォワードを追加 ／ Add Port Forward
  - 776　区画　ポートフォワード（ホスト → ゲスト） ／ Port Forwards (Host → Guest)

## DiskSection（Sources/HanaLima/Views/ConfigTab.swift:781）
中: CreateDiskSheet、RemoveButton ／ 元: ConfigForm

- `body`
  - 789　文　追加ディスクはありません ／ No additional disks
  - 801　ラベル　見つかりません ／ Not found
  - 805　文字列　取り外す ／ Detach
  - 808　メニュー　ディスクを接続 ／ Attach Disk
  - 813　ボタン　…（…） ／ … (…)
  - 818　ボタン　新しいディスクを作成… ／ Create New Disk…
  - 823　区画　追加ディスク ／ Additional Disks
  - 825　文　ゲストでは /mnt/lima-<ディスク名> に自動でマウントされます。取り外してもディスクのデータは残ります。 ／ Mounted automatically at /mnt/lima-<disk name> in the guest. Detaching keeps the disk's data.

## DiskLocationSection（Sources/HanaLima/Views/DiskLocationViews.swift:32）
中: MoveDiskSheet ／ 元: ConfigForm

- `body`
  - 45　項目　保存場所 ／ Location
  - 48　文　この Mac（内蔵ディスク） ／ This Mac (internal disk)
  - 56　文　見つかりません（…） ／ Not found (…)
  - 58　文　登録したディスクと違います（…） ／ Not the registered disk (…)
  - 62　ラベル　「…」のディスクと同じファイルを指しています。 ／ Points to the same file as the disk of “…”.
  - 66　項目　使用量 ／ Usage
  - 72　文　使い捨ての仮想マシンのディスクは移動できません（使い捨て用の複製をディスクの隣に作るため）。 ／ A disposable virtual machine’s disk can’t be moved (its working copy is made next to the disk).
  - 74　文　スナップショットがあるあいだは移動できません（スナップショットはディスクと同じドライブに置くため）。 ／ Can’t be moved while it has snapshots (they are kept on the same drive as the disk).
  - 76　文　仮想マシンを停止すると移動できます。 ／ Stop the virtual machine to move its disk.
  - 81　ボタン　外付けドライブなどへ移動… ／ Move to Another Drive…
  - 84　ボタン　ディスクを独立させる ／ Give Disk Its Own Copy
  - 86　ボタン　この Mac に戻す… ／ Move Back to This Mac…
  - 90　ボタン　このディスクを使う… ／ Use This Disk…
  - 94　区画　ディスクの保存場所 ／ Disk Location
  - 99　文　一時的に使う仮想マシンなら、ディスク（いちばん大きなファイル）を外付けドライブに置いて、Mac の空き容量を節約できます。移動したあとも、これまでどおり起動・編集できます。 ／ For a temporary virtual machine, keep its disk (the largest file) on an external drive to save space on your Mac. It still starts and can be edited as before.
  - 101　文　「ディスクを独立させる」は、同じドライブの上に APFS のクローン（書き込むまで中身を共有するコピー）を作るので、すぐに終わり、容量もほとんど使いません。「この Mac に戻す」でも、この仮想マシン専用のディスクになります。 ／ Give Disk Its Own Copy makes an APFS clone on the same drive (a copy that shares its contents until either side writes), so it finishes at once and takes almost no space. Move Back to This Mac also gives this virtual machine a disk of its own.
  - 103　文　ディスクは外付けドライブなどにあります。そのドライブを外しているあいだは起動できません。仮想マシンを削除すると、このディスクも削除します。 ／ The disk is on another drive. While that drive is disconnected, this virtual machine can't start. Deleting the virtual machine deletes this disk too.
  - 105　文　ディスクのあるドライブが接続されていません。接続すると、そのまま使えます。 ／ The drive holding the disk isn't connected. Connect it to use this virtual machine again.
  - 107　文　つながっているドライブにあるのは、ここへ移したディスクではないようです。同じ名前の別のドライブがつながっているか、ドライブの中身が変えられた可能性があります。確かめるまで起動できません。 ／ What is on the connected drive doesn’t seem to be the disk that was moved there. Another drive with the same name may be connected, or the drive’s contents may have been changed. The virtual machine can’t start until you check it.
  - 116　確認　このディスクを「…」のディスクとして使いますか？ ／ Use This Disk for “…”?
  - 117　ボタン　使う ／ Use
  - 119　文　… を、この仮想マシンのディスクとして登録し直します。ドライブを自分で複製したか、中身を戻したなど、心当たりがあるときだけ使ってください。中身が変えられたディスクを起動すると、変えられたプログラムが仮想マシンの中で動きます。 ／ Registers … again as this virtual machine’s disk. Use it only if you know why it differs, for example because you copied the drive or restored its contents yourself. If someone changed the disk, starting it runs the changed programs in the virtual machine.
  - 121　確認　ディスクをこの Mac に戻しますか？ ／ Move the disk back to this Mac?
  - 122　ボタン　戻す ／ Move Back
- 141　文字列　ディスク（…）を Mac の内蔵ディスクにコピーします。外付けドライブ上のディスクは「…」のものなので残します。内蔵の空き: …。 ／ The disk (…) will be copied to the Mac’s internal disk. The disk on the external drive belongs to “…” and stays. Free internal space: ….
- 144　文字列　ディスク（…）を Mac の内蔵ディスクにコピーし、終わったら外付けドライブ上のディスクを削除します。内蔵の空き: …。 ／ The disk (…) is copied to the Mac's internal disk, then the copy on the other drive is deleted. Free on the internal disk: ….
- 145　文字列　内蔵ディスクの空きが足りません（必要 …、空き …）。 ／ Not enough space on the internal disk (… needed, … free).

## MoveDiskSheet（Sources/HanaLima/Views/DiskLocationViews.swift:255）
中: ExternalFolderPicker ／ 元: DiskLocationSection

- `body`
  - 279　文　「…」のディスクを移動 ／ Move the Disk of “…”
  - 280　文　仮想マシンのディスク（いちばん大きなファイル、今 …）だけを、選んだ場所へ移します。設定やログは ~/.lima に残り、移したあとも、これまでどおり起動・編集できます。 ／ Only the virtual machine's disk (its largest file, now …) moves to the place you choose. Settings and logs stay in ~/.lima, and it still starts and can be edited as before.
  - 286　区画　移す前に ／ Before You Move
  - 287　ラベル　そのドライブを外しているあいだは、この仮想マシンは起動できません。 ／ While that drive is disconnected, this virtual machine can't start.
  - 288　ラベル　仮想マシンを削除すると、移動先のディスクも一緒に削除します。 ／ Deleting the virtual machine deletes the moved disk too.
  - 289　ラベル　あとから「この Mac に戻す」で、いつでも内蔵ディスクに戻せます。 ／ You can bring it back to the internal disk anytime with Move Back to This Mac.
  - 291　ラベル　この仮想マシンは、ログイン時に自動で起動する設定です。ログインの時点でドライブが接続されていないと、起動に失敗します。 ／ This virtual machine starts at login. If the drive isn't connected when you log in, it fails to start.
  - 301　ボタン　キャンセル ／ Cancel
  - 303　ボタン　移動 ／ Move

## ProvisionSection（Sources/HanaLima/Views/ProvisionSection.swift:46）
中: ProvisionEditorSheet、ProvisionExamplesSheet、RemoveButton、ScriptRunSheet ／ 元: ConfigForm

- 63　文字列　起動すると実行できます。 ／ Available once the virtual machine is running.
- 64　文字列　起動の完了を待っています。 ／ Waiting for the start to finish.
- 65　文字列　処理中は実行できません。 ／ Not available while another operation is in progress.
- 66　文字列　一時停止中は実行できません。 ／ Can’t run while paused.
- 67　文字列　この項目を今すぐ一度だけ実行し、出力を表示します（保存はしません）。 ／ Runs this entry once now and shows the output (nothing is saved).
- `body`
  - 73　文　プロビジョニングはありません ／ No provisioning
  - 84　文　1 回 ／ Once
  - 88　ヘルプ　一度だけ実行する項目です（印が残ると、以後の起動では何もしません）。 ／ Runs once: after its stamp is left, later starts do nothing.
  - 99　ボタン　今すぐ実行… ／ Run Now…
  - 104　文字列　表示… ／ View…
  - 104　文字列　編集… ／ Edit…
  - 106　文　YAML で編集 ／ Edit as YAML
  - 108　ヘルプ　この項目は YAML モードで編集してください ／ Edit this entry in YAML mode
  - 114　メニュー　プロビジョニングを追加 ／ Add Provisioning
  - 119　ボタン　例から追加… ／ Add from Examples…
  - 123　文　「今すぐ実行」は、保存せずにその項目を実行中の仮想マシンで一度だけ実行し、出力を表示します。起動のたびに実行したいものは保存してください。 ／ “Run Now” runs the entry once in the running virtual machine without saving, and shows its output. Save the entries you want to run at every start.
  - 129　区画　プロビジョニング ／ Provisioning
  - 131　文　仮想マシンを起動するたびに実行されます（初回だけではありません）。何度実行しても同じ結果になるように書くか、編集画面で「一度だけ実行する」を選んでください。変更は次回の起動から反映されます。 ／ Runs every time the virtual machine starts (not only the first time). Write scripts so that running them again gives the same result, or choose “Run only once” in the editor. Changes take effect from the next start.

## ProvisionConfig（Sources/HanaLima/Views/ProvisionSection.swift:4）

- 7　文字列　システム（root で実行） ／ System (runs as root)
- 8　文字列　ユーザー（一般ユーザーで実行） ／ User (runs as a regular user)
- 9　文字列　起動初期（boot） ／ Early Boot (boot)
- 10　文字列　依存パッケージ（dependency） ／ Dependencies (dependency)
- 11　文字列　ファイルの配置（data） ／ Place a File (data)
- 12　文字列　ファイルの編集（yq） ／ Edit a File (yq)
- 13　文字列　Ansible（非推奨） ／ Ansible (deprecated)
- 38　文字列　# /bin/sh で実行されます（#! は不要）  ／ # Runs with /bin/sh (no #! needed) 

## ProvisionExample（Sources/HanaLima/Views/ProvisionSection.swift:291）

- 294　文字列　基本ツール一式 ／ Basic Tools
- 295　文字列　自分の dotfiles・公開鍵 ／ Your Dotfiles and Public Key
- 296　文字列　コンテナのエンジン（Docker Engine） ／ Container Engine (Docker Engine)
- 297　文字列　XDP の開発環境 ／ XDP Development
- 298　文字列　日本向けの設定 ／ Japan Settings
- 299　文字列　自動更新の停止 ／ No Automatic Updates
- 300　文字列　スワップファイル ／ Swap File
- 301　文字列　開発言語（Go、Node.js、Python、Rust） ／ Development Languages (Go, Node.js, Python, Rust)
- 302　文字列　パッケージをすべて更新（一度だけ） ／ Upgrade All Packages (Once)
- 303　文字列　コンソールに自動ログイン（画面・シリアル） ／ Log In Automatically on the Consoles (Screen and Serial)
- 304　文字列　出口を絞るゲートウェイ（ゲスト専用ネットワークの経路役） ／ Gateway with an allow list (the router of a guest-only network)
- 305　文字列　デスクトップのゲスト（クリップボードの共有とカーソル） ／ Desktop guest (clipboard sharing and pointer)
- 306　文字列　無線 LAN のアクセスポイント ／ Wi-Fi Access Point
- 307　文字列　無線 LAN の端末 ／ Wi-Fi Client
- 314　文字列　git、curl、wget、jq、vim、htop、tmux、unzip を入れます。apt・dnf・apk を見分けます。 ／ Installs git, curl, wget, jq, vim, htop, tmux and unzip, with apt, dnf or apk as available.
- 316　文字列　シェルの設定（~/.config/hanalima/shell.sh）を置き、~/.profile と ~/.bashrc から読み込みます。公開鍵（KEY）と dotfiles のリポジトリ（REPO）は、追加したあと「ユーザー」の項目を編集して書き入れてください。公開鍵は authorized_keys に追記するので、Lima の鍵は残ります。 ／ Places your shell settings in ~/.config/hanalima/shell.sh and reads them from ~/.profile and ~/.bashrc. After adding, edit the User entry to fill in your public key (KEY) and dotfiles repository (REPO). The key is added to authorized_keys, so Lima’s own key stays.
- 318　文字列　Docker Engine を公式の手順で入れ、ユーザーを docker グループに入れます（root で動く構成。グループは次のログインから有効）。rootless で使うなら、作成時に Lima の docker テンプレートを選びます。 ／ Installs Docker Engine the official way and adds the user to the docker group (Docker runs as root; the group takes effect at the next login). For rootless Docker, choose Lima’s docker template when creating the virtual machine.
- 320　文字列　clang、llvm、libbpf、libxdp、xdp-tools、bpftool、カーネルのヘッダーを入れ、XDP のプログラムをビルドして読み込めるようにします（カーネルはそのまま）。VM のネットワークでは、汎用モード（xdpgeneric）から試してください。 ／ Installs clang, llvm, libbpf, libxdp, xdp-tools, bpftool and the kernel headers, so you can build and load XDP programs (the kernel stays as it is). On the virtual machine’s network, start with generic mode (xdpgeneric).
- 322　文字列　タイムゾーンを Asia/Tokyo にし、ja_JP.UTF-8 のロケールを用意します（apt は locales と locale-gen、dnf は glibc-langpack-ja）。システムの既定の LANG は変えないので、使うときはシェルで LANG=ja_JP.UTF-8 を設定します。Alpine にはロケールが無いので、タイムゾーンだけを設定します。 ／ Sets the time zone to Asia/Tokyo and makes the ja_JP.UTF-8 locale available (locales and locale-gen on apt, glibc-langpack-ja on dnf). The system default LANG is left alone; set LANG=ja_JP.UTF-8 in your shell when you want it. Alpine has no locales, so only the time zone is set there.
- 324　文字列　パッケージの自動更新を止めます（apt は apt-daily のタイマーと unattended-upgrades、dnf は dnf-automatic と makecache のタイマーを mask）。起動直後の更新に CPU やロックを取られなくなります。更新は自分の手で行います。 ／ Stops automatic package updates (masks the apt-daily timers and unattended-upgrades on apt, the dnf-automatic and makecache timers on dnf), so an update after boot never takes the CPU or the package lock. You update by hand.
- 326　文字列　2 GiB のスワップファイル /swapfile を作り、/etc/fstab に登録して毎回の起動で有効にします（Fedora の btrfs では copy-on-write を外し、Alpine では swap サービスを boot に加えます）。メモリの少ない VM でビルドが落ちるのを防ぎます。 ／ Creates a 2 GiB swap file, /swapfile, and lists it in /etc/fstab so it is active at every boot (copy-on-write is turned off on Fedora's btrfs; on Alpine the swap service is added to the boot runlevel). Keeps builds from failing in a VM with little memory.
- 328　文字列　次の起動で一度だけ、入っているパッケージをすべて更新します（apt は full-upgrade と autoremove、dnf は upgrade、apk は upgrade）。「一度だけ実行する」の例で、済むと印を残して以後は何もしません。もう一度更新したいときは、項目の編集画面で「もう一度実行」を押します。 ／ Upgrades every installed package once, at the next start (full-upgrade and autoremove on apt, upgrade on dnf and apk). An example of “Run only once”: when done it leaves its stamp and later starts do nothing. To upgrade again, press “Run Again” in the entry’s editor.
- 330　文字列　システムには Go（go.dev の公式ビルド、/usr/local/go）と Node.js・npm（ディストリビューションのパッケージ）を、ユーザーのホームには uv（Python）と rustup（Rust、minimal プロファイル）を公式のインストーラーで入れます。uv と cargo の PATH は次のログインから有効です。 ／ Installs Go (the official build from go.dev, in /usr/local/go) and Node.js with npm (the distribution's packages) on the system, and uv (Python) and rustup (Rust, minimal profile) in your home with their official installers. uv and cargo are on the PATH from the next login.
- 332　文字列　画面のコンソール（tty1）とシリアルコンソール（hvc0）に、パスワードなしでユーザーをログインさせます（systemd は getty@tty1 と serial-getty@hvc0 のドロップイン、Alpine は agetty を入れて inittab を書き換え）。Lima はユーザーのパスワードをロックするので、これが無いと「救出起動」の画面や、HanaLima のドライバーの仮想マシンのコンソールタブの「シリアル」からログインできません。画面やシリアルを開ける人は誰でもこのユーザーのシェル（sudo 可）を使えます。Lima の鍵で SSH できるのと同じ範囲です。 ／ Logs the user in without a password on the screen console (tty1) and the serial console (hvc0): drop-ins for getty@tty1 and serial-getty@hvc0 on systemd, agetty and a rewritten inittab on Alpine. Lima locks the user's password, so without this you can't log in from the rescue boot's screen or from the “Serial” console of a VM on HanaLima's driver. Anyone who can open the screen or the serial gets this user's shell (with sudo), the same as anyone with Lima's SSH key.
- 334　文字列　デスクトップ（GNOME など）を入れた仮想マシンのための準備です。spice-vdagent を入れ、クリップボードの共有がオンなら spice-vdagentd を動かします（apt・dnf）。休止から戻ったあとも共有が続くよう、セッション側の spice-vdagent を起こし直す設定を置きます。GNOME のマウスのカーソルが画面に出ないので、ハードウェアのカーソルを切ります（/etc/environment.d、次のログインから）。設定タブの「Mac のクリップボードを共有」と組み合わせて使います。デスクトップ自体は入れません。 ／ Prepares a virtual machine with a desktop (GNOME and the like). Installs spice-vdagent and, while clipboard sharing is on, runs spice-vdagentd (apt, dnf). Restarts the session’s spice-vdagent so sharing continues after a resume from hibernation. GNOME’s pointer doesn’t appear on the screen, so it turns off the hardware cursor (/etc/environment.d, from the next login). Use it together with “Share the Mac’s Clipboard” in the Settings tab. It doesn’t install a desktop.
- 336　文字列　模擬の無線 LAN につないだ仮想マシンを、アクセスポイントにします。hostapd を入れて、2.4 GHz と 5 GHz の電波を同じ名前で出し、つながった端末に 10.77.0.0/24 のアドレスを配ります。SSID、パスワード、周波数帯ごとの規格（または停止）は、追加される項目 /etc/hanalima/wifi-ap.conf で変えます。UPLINK にゲスト専用ネットワークの NIC を書くと、同じ名前のアクセスポイントを何台でも有線でつなげ、端末がそのあいだを移れます（アドレスはそのネットワークが配ります）。FAST_ROAMING で 802.11r も使えます。このファイルは起動のたびに書き直されるので、ゲストの中では変えないでください。端末からインターネットへの中継はしません。無線 LAN につないでいない仮想マシンでは、設定ファイルを置くだけです。 ／ Makes a VM in a simulated Wi-Fi network the access point. Installs hostapd, which transmits at 2.4 GHz and 5 GHz under one name, and gives connected clients addresses in 10.77.0.0/24. Set the SSID, password and the standard of each band (or turn a band off) in the added entry /etc/hanalima/wifi-ap.conf. To join any number of access points with one name by wire, so that clients can move between them, set UPLINK to the NIC of a guest-only network, which then gives the clients their addresses. FAST_ROAMING adds 802.11r. The file is written again at every start, so don’t change it in the guest. It doesn’t route the clients to the Internet. In a VM without a simulated Wi-Fi NIC, it only places the settings file.
- 338　文字列　模擬の無線 LAN につないだ仮想マシンを、端末にします。wpa_supplicant を入れて wlan0 で自動でつなぎ、アドレスを DHCP で受け取ります。SSID とパスワードは、追加される項目 /etc/hanalima/wifi.conf で、アクセスポイントに合わせます。同じ項目で、端末が使える周波数帯と規格の上限、つながったままよりよい電波を探すかどうかとその間隔、802.11r を使うかも決められます。どの電波を選ぶかは、ゲストの Linux が決めます。このファイルは起動のたびに書き直されるので、ゲストの中では変えないでください。インターネットへの経路は変えません。無線 LAN につないでいない仮想マシンでは、設定ファイルを置くだけです。 ／ Makes a VM in a simulated Wi-Fi network a client. Installs wpa_supplicant, which connects wlan0 automatically, and gets an address by DHCP. Set the same SSID and password as the access point’s in the added entry /etc/hanalima/wifi.conf. The same entry sets the bands and the newest standard the client can use, whether and how often it looks for a better signal while connected, and whether it uses 802.11r. Linux in the guest decides which signal it uses. The file is written again at every start, so don’t change it in the guest. The route to the Internet doesn’t change. In a VM without a simulated Wi-Fi NIC, it only places the settings file.
- 340　文字列　この VM を、ゲスト専用ネットワークの経路役にします。ネットワークの「ルーター」にこの VM のアドレスを指定すると、後ろの VM はこの VM を通って外に出て（この VM 自身の経路への NAT）、DNS もこの VM に聞きます。通せる先も、引ける名前も、/etc/hanalima/gateway.conf の許可リストだけです。ホスト名は、後ろの VM がこの VM で名前を引いたときに覚えます（dnsmasq の nftset）。その下の名前も許すときは「*.example.com」のように書きます。アドレスや CIDR はそのまま、「*」はすべて通します。落としたパケットは「hanalima-gateway」の前置きでログに残ります。nftables と dnsmasq を入れます。リストを変えたら「今すぐ実行」か再起動で反映します。 ／ Makes this VM the router of a guest-only network. Name this VM's address as the network's “Router”, and the VMs behind it go out through it (NAT to this VM's own route) and ask it for DNS. Only the allow list in /etc/hanalima/gateway.conf gets through, and only its names resolve: host names are learned when a VM behind resolves them here (dnsmasq's nftset), “*.example.com” takes the names below along, addresses and CIDRs pass as written, and “*” allows everything. Dropped packets are logged with the prefix “hanalima-gateway”. Installs nftables and dnsmasq. After editing the list, “Run now” or a reboot applies it.

## ProvisionEditorSheet（Sources/HanaLima/Views/ProvisionSection.swift:165）
中: CodeEditor ／ 元: ProvisionSection

- 200　文字列　ゲスト内の絶対パスを指定してください。 ／ Enter an absolute path in the guest.
- 202　文字列　スクリプトを入力してください。 ／ Enter a script.
- `body`
  - 209　選択　種類 ／ Type
  - 218　文　/etc/example.conf
  - 218　入力欄　パス ／ Path
  - 222　文　内容 ／ Content
  - 230　スイッチ　一度だけ実行する（次の起動で 1 回） ／ Run only once (at the next start)
  - 233　ボタン　もう一度実行 ／ Run Again
  - 234　ヘルプ　次の起動でもう一度実行します（新しい印を付けます）。 ／ Runs once more at the next start (with a new stamp).
  - 238　文　成功すると印（…/<id>.done）を残し、以後の起動では何もしません。失敗したときは印を残さず、次の起動で再試行します。「今すぐ実行」でも印を残します。 ／ On success it leaves a stamp (…/<id>.done) and later starts do nothing. On failure no stamp is left, so the next start retries. “Run Now” leaves the stamp too.
  - 244　スイッチ　Lima 標準のパッケージ導入を行わない（skipDefaultDependencyResolution） ／ Skip Lima's own package installation (skipDefaultDependencyResolution)
  - 249　文　使えるテンプレート変数: {{.Home}}  {{.Name}}  {{.Hostname}}  {{.UID}}  {{.User}}  {{.Param.キー}} ／ Template variables: {{.Home}}  {{.Name}}  {{.Hostname}}  {{.UID}}  {{.User}}  {{.Param.Key}}
  - 259　文　仮想マシンの実行中は変更できません。 ／ Can't be changed while the virtual machine is running.
  - 261　ボタン　閉じる ／ Close
  - 264　ボタン　キャンセル ／ Cancel
  - 266　文字列　追加 ／ Add
  - 266　文字列　完了 ／ Done
- 281　文字列　root 権限で実行されるスクリプトです。パッケージのインストールや設定ファイルの変更に使います。 ／ A script that runs as root. Use it to install packages or change configuration files.
- 282　文字列　一般ユーザー（Mac と同じユーザー名）で実行されるスクリプトです。 ／ A script that runs as a regular user (same user name as on your Mac).
- 283　文字列　起動のごく初期（cloud-init の bootcmd）に /bin/sh で実行されます。 ／ Runs with /bin/sh very early in boot (cloud-init bootcmd).
- 284　文字列　Lima が依存パッケージを導入する前に実行されます。リポジトリの追加などに使います。 ／ Runs before Lima installs its dependencies. Use it to add package repositories, for example.
- 285　文字列　ゲストにファイルを書き込みます（実行はしません）。所有者は root:root、権限は 644 が既定です。 ／ Writes a file into the guest (not executed). Owner defaults to root:root and permissions to 644.

## ProvisionExamplesSheet（Sources/HanaLima/Views/ProvisionSection.swift:346）
元: ProvisionSection

- `body`
  - 385　ボタン　追加 ／ Add
  - 391　ボタン　今すぐ実行 ／ Run Now
  - 396　文字列　保存せずに、実行中の仮想マシンで一度だけ実行します。 ／ Runs once in the running virtual machine, without saving.
  - 397　文字列　起動して準備ができると実行できます。 ／ Available once the virtual machine has started and is ready.
  - 404　区画　プロビジョニングの例 ／ Provisioning Examples
  - 406　文　「追加」は起動のたびに実行する項目として入れます（済んでいれば何もしません。設定を保存すると次の起動から）。「今すぐ実行」は保存せずに一度だけ実行し、出力を表示します。 ／ “Add” inserts the example as entries that run at every start (they do nothing when already done; from the next start once you save). “Run Now” runs it once without saving, and shows the output.
  - 414　ボタン　閉じる ／ Close

## WirelessSection（Sources/HanaLima/Wireless/WirelessSection.swift:8）
中: WirelessWindowButton ／ 元: ConfigForm

- `body`
  - 14　文字列　設定を保存するか、元に戻してから変更してください。 ／ Save or revert the settings before changing this.
  - 16　区画　無線 LAN（模擬） ／ Wi-Fi (Simulated)
  - 17　項目　接続先 ／ Interface
  - 19　ボタン　なし ／ None
  - 25　文　定義のない無線 LAN ／ Missing Wi-Fi network
  - 25　文　なし ／ None
  - 33　文　ゲストには、無線の NIC（wlan0）として見えます。アクセスポイントと端末の設定は、下の「プロビジョニング」の例から追加できます（Ubuntu 26.04）。 ／ The guest sees a wireless NIC (wlan0). Add the setup for an access point or a client from the examples under Provisioning below (Ubuntu 26.04).
  - 35　文　サイドバーの「ネットワーク」で無線 LAN を作ると、ここで選べます。 ／ Create a Wi-Fi network under Networks in the sidebar to choose it here.

## WirelessWindowButton（Sources/HanaLima/Wireless/WirelessSection.swift:48）
元: WirelessListSection、WirelessSection

- `body`
  - 53　ボタン　電波を調整… ／ Adjust Signal…

## LockedBanner（Sources/HanaLima/Views/ConfigTab.swift:220）
元: ConfigTab

- `body`
  - 227　文　仮想マシンの実行中は設定を変更できません。 ／ Settings can't be changed while the VM is running.
  - 230　ボタン　停止 ／ Stop

## ConsoleTab（Sources/HanaLima/Views/ConsoleTab.swift:213）
中: ShellTabStrip、TerminalHost ／ 元: InstanceDetailView

- `body`
  - 233　ラベル　一時停止中です ／ Paused
  - 235　文　再開すると、コンソールを使えます。 ／ Resume the virtual machine to use the console.
  - 237　ボタン　再開 ／ Resume
  - 247　ラベル　起動処理中です ／ Booting
  - 249　文　SSH の準備ができると自動で接続します。 ／ Connects automatically when SSH is ready.
  - 251　ボタン　今すぐ接続 ／ Connect Now
  - 264　選択　シェル ／ Shell
  - 265　文　シリアル ／ Serial
  - 268　ヘルプ　シリアル: ゲストのコンソール（hvc0）。設定タブの「コンソールに自動ログイン」の例を入れた仮想マシンならログインできます。 ／ Serial: the guest's console (hvc0). You can log in on a VM that has the “Log In Automatically on the Consoles” example from the Settings tab.
  - 271　ボタン　切断 ／ Disconnect
  - 274　ボタン　中止 ／ Cancel
  - 276　ボタン　再接続 ／ Reconnect
  - 301　ラベル　仮想マシンは停止しています ／ The VM Is Stopped
  - 303　文　起動するとここでシェルを使えます。 ／ Start the VM to use a shell here.
  - 305　ボタン　起動 ／ Start
- 319　文字列　シリアルコンソール（hvc0） ／ Serial console (hvc0)
- 323　文字列　接続を再試行しています（… 回目の失敗）… ／ Retrying the connection (failed … times)…
- 325　文字列　シェルは終了しました（終了コード …） ／ The shell exited (exit code …)

## TerminalSessions（Sources/HanaLima/Views/ConsoleTab.swift）
中: VMConsole


## VMConsole（Sources/HanaLima/Views/ConsoleTab.swift）
中: TerminalSession ／ 元: TerminalSessions


## TerminalSession（Sources/HanaLima/Views/ConsoleTab.swift:11）
中: GuestTerminalView ／ 元: VMConsole

- 84　文字列　 [HanaLima] 端末を開けませんでした。  ／  [HanaLima] Couldn’t open a terminal. 
- 113　文字列　 [HanaLima] 接続できませんでした。3 秒後に再試行します（…/…）…  ／  [HanaLima] Couldn't connect. Retrying in 3 seconds (…/…)… 

## ShellTabStrip（Sources/HanaLima/Views/ConsoleTab.swift:330）
元: ConsoleTab

- `body`
  - 357　ヘルプ　新しいシェルのタブ（⌘T） ／ New Shell Tab (⌘T)
  - 361　文　タブは … つまでです ／ Up to … tabs
  - 364　ヘルプ　1 台の仮想マシンで開けるシェルのタブは … つまでです。もっと要るときは、タブの中で tmux などを使ってください。 ／ A virtual machine can have up to … shell tabs. For more, use tmux or a similar tool inside a tab.
- `tab`
  - 384　文　シェル … ／ Shell …
  - 385　文　シェル … ／ Shell …
  - 391　ヘルプ　タブを閉じる ／ Close Tab
- 404　文字列　シェル … ／ Shell …
- 405　文字列　シェル …（切断しています） ／ Shell … (Disconnected)
- 407　文字列　切断しています ／ Disconnected

## FaultTab（Sources/HanaLima/Views/FaultTab.swift:20）
中: BadSectorSection、FaultArmSection、FaultCutSection、FaultCutSheetView、FaultDiskDetails、FaultEventRow、FaultImageSection、FaultScenarioStatusSection、FaultStatusSection ／ 元: InstanceDetailView

- `body`
  - 54　区画　障害を入れられるディスク ／ Fault Disk
  - 63　区画　記録 ／ Events
  - 65　文　まだ記録はありません。 ／ No events yet.
- `liveDisk`
  - 81　区画　障害を入れられるディスク ／ Fault Disk
  - 84　文　今はディスクの状態を読み取れません。 ／ Can’t read the disk’s state right now.
  - 86　文　古いドライバーで動いています。この HanaLima から仮想マシンを再起動してください。 ／ It’s running on an older driver. Restart the virtual machine from this HanaLima.
  - 88　文　今回の起動ではディスクが付いていません。 ／ The disk isn’t attached in this boot.
  - 90　項目　ゲストのフラッシュ ／ Guest Flushes
  - 91　文字列　有効 ／ On
  - 91　文字列　無効 ／ Off
  - 93　文字列　ディスクの状態を確認しています… ／ Checking the disk…
  - 103　文　仮想マシンを再開すると障害を予約できます。 ／ Resume the virtual machine to arm a fault.
  - 110　区画　直近の結果 ／ Last Result

## BadSectorSection（Sources/HanaLima/Views/BadSectorSection.swift:4）
中: AddBadSectorSheet、BadSectorRow ／ 元: FaultTab

- `body`
  - 18　区画　壊れたセクタ ／ Bad Sectors
  - 22　文　壊れたセクタは登録されていません。 ／ No bad sectors are configured.
  - 28　ボタン　削除 ／ Delete
  - 34　ボタン　追加… ／ Add…
  - 36　ボタン　すべて削除… ／ Delete All…
  - 42　文字列　ディスクの状態を確認しています… ／ Checking the disk…
  - 44　文　セクタ番号は、障害を入れられるディスクの先頭を 0 として 512 バイト単位で数えます。時間の障害を「解除」しても、壊れたセクタの設定は残ります。 ／ Sectors are numbered from 0 at the start of the fault disk. Each sector is 512 bytes. Clicking “Clear” under “Timed Faults” keeps your bad sector settings.
  - 50　アラート　壊れたセクタの設定をすべて削除しますか？ ／ Delete all bad sector settings?
  - 53　ボタン　キャンセル ／ Cancel
  - 54　ボタン　すべて削除 ／ Delete All
- 61　文字列　今回の起動ではディスクが付いていません。 ／ The disk isn’t attached in this boot.

## BadSectorAccess（Sources/HanaLima/Views/BadSectorSection.swift:70）

- 74　文字列　一時停止中は削除だけできます。追加するには仮想マシンを再開してください。 ／ You can only delete entries while the virtual machine is paused. Resume it to add entries.
- 75　文字列　処理中は壊れたセクタの設定を変更できません。 ／ You can’t change bad sector settings while an operation is in progress.
- 76　文字列　ドライバーと通信できないため、壊れたセクタの設定を変更できません。 ／ You can’t change bad sector settings while the driver is unreachable.

## BadSectorEntry（Sources/HanaLima/Views/BadSectorSection.swift:81）

- 84　文字列　読めない ／ Unreadable
- 85　文字列　書いても残らない ／ Writes Are Lost
- 86　文字列　書き直すと直る ／ Repair on Write

## AddBadSectorSheet（Sources/HanaLima/Views/BadSectorSection.swift:96）
中: ExtentList ／ 元: BadSectorSection

- `fileFields`
  - 100　入力欄　ゲストのパス ／ Guest Path
  - 101　ボタン　調べる ／ Look Up
  - 112　項目　大きさ ／ Size
  - 112　文　… バイト ／ … bytes
  - 113　項目　置き場所 ／ Location
  - 115　文　パーティション …（開始セクタ …） ／ Partition … (starts at sector …)
  - 117　文　ディスク全体 ／ Whole disk
  - 121　入力欄　位置（バイト） ／ Offset (bytes)
  - 122　入力欄　長さ（バイト） ／ Length (bytes)
  - 123　ボタン　ファイル全体 ／ Whole File
  - 130　項目　ディスクのセクタ ／ Disk Sectors
  - 131　文　… セクタ · 範囲数 … ／ … sectors · … ranges
  - 136　文　… 〜 …（… セクタ） ／ …–… (… sectors)
- 255　文字列　位置には 0 以上の整数を、長さには 1 以上の整数を入力してください。 ／ Enter a whole number of 0 or more for the offset, and 1 or more for the length.
- 265　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 269　文字列　開始セクタには 0 以上の整数を、セクタ数には 1 以上の整数を入力してください。 ／ Enter a whole number of 0 or more for the first sector and 1 or more for the number of sectors.
- 277　文字列　ディスクの範囲の外です。 ／ The range is outside the disk.
- 278　文字列　登録済みの範囲と重なっています。 ／ The range overlaps a registered range.
- 280　文字列　「書き直すと直る」の範囲が多すぎます。合わせて約 8 MiB（16,384 セクタ）までにしてください。 ／ There are too many “Repair on Write” ranges. Keep them to about 8 MiB (16,384 sectors) in total.
- `body`
  - 296　文　壊れたセクタを追加 ／ Add Bad Sectors
  - 298　選択　壊れ方 ／ Failure Mode
  - 303　選択　指定のしかた ／ Specify By
  - 304　選択　セクタの番号 ／ Sector Numbers
  - 305　文　ゲストのファイル ／ Guest File
  - 309　入力欄　開始セクタ ／ First Sector
  - 310　入力欄　セクタ数 ／ Number of Sectors
  - 312　項目　終了セクタ ／ Last Sector
  - 312　文　…
  - 313　項目　サイズ ／ Size
  - 313　文　… バイト ／ … bytes
  - 320　文　ゲストのログインユーザーのまま、障害を入れられるディスクの ext4 のファイルを調べます。登録するのはディスクのセクタなので、ファイルを消したり書き直したりすると、同じセクタを使う別のファイルに障害が出ることがあります。ゲストのページキャッシュに残っている内容は読めてしまうので、確かめるときは直接 I/O で読むか、キャッシュを捨ててください。 ／ The file is looked up as the guest’s login user, and must be on ext4 on the fault disk. What is added are disk sectors: if the file is deleted or rewritten, another file using the same sectors may hit the fault. Data still in the guest’s page cache can be read, so read with direct I/O or drop the caches when checking.
  - 324　文　「書き直すと直る」は、合わせて約 8 MiB（16,384 セクタ）まで登録できます。書き込みが成功すると、そのセクタの設定は削除されます。フラッシュの前に電源が切れると、設定は戻らず、書き込んだデータは失われます。 ／ “Repair on Write” ranges can total about 8 MiB (16,384 sectors). A successful write removes the bad sector setting for that sector. If power is cut before a flush, the new data is lost and the setting stays removed.
  - 331　ボタン　キャンセル ／ Cancel
  - 336　ボタン　追加 ／ Add

## ExtentList（Sources/HanaLima/Views/BadSectorSection.swift:182）
元: AddBadSectorSheet

- `body`
  - 187　文　ファイルの配置 ／ File Layout
  - 192　文　ほかに … 個 ／ … more
- 198　文字列　ファイルのセクタ … から … 個 ／ … file sectors from …
- 200　文字列　 → ディスクのセクタ … ／  → disk sector …
- 201　文字列　 → 置き場所が未定 ／  → not yet placed
- 202　文字列　 → 未書き込み ／  → not yet written
- 203　文字列　 → 共有・圧縮・暗号化など ／  → shared, compressed, encrypted or similar

## BadSectorRow（Sources/HanaLima/Views/BadSectorSection.swift:208）
元: BadSectorSection

- `body`
  - 217　文　開始セクタ … · 残り … セクタ · 範囲数 … ／ First sector: … · Sectors remaining: … · Ranges: …
  - 221　文　今回の起動で当たった回数：… ／ Hits this run: …

## FaultCutSection（Sources/HanaLima/Views/FaultCutViews.swift:12）
元: FaultTab

- `body`
  - 22　区画　電源断の詳細 ／ Power Cut Details
  - 24　文　「ブロックごとに記録する」をオンにした電源断の詳細が、ここに並びます。 ／ Details of power cuts with “Record each block” turned on appear here.
  - 33　文　取り込み ／ Imported
  - 39　ボタン　詳細を見る ／ Show Details
  - 44　文　… 件 · … ／ … records · …
  - 47　ボタン　取り込む… ／ Import…
  - 48　ボタン　比較する ／ Compare
  - 51　文　2 件を選ぶと比較できます。詳細には、書き込みのあった場所と保存判定だけが入り、データの中身は入りません。仮想マシンを削除すると、詳細も消えます。 ／ Select two to compare them. The details hold only where writes were and what became of them, not the data. Deleting the virtual machine deletes them too.

## FaultCutMismatch（Sources/HanaLima/Views/FaultCutViews.swift:352）

- 356　文字列　記録にあって今回ない更新が … セクタ、記録になくて今回ある更新が … セクタありました。 ／ Of the record’s sectors, … weren’t written this time, and … sectors not in the record were.
- 357　文字列　指定したファイルのブロックのうち、更新のないものが … 個、一部のセクタだけが更新されたものが … 個ありました。 ／ Of the file’s blocks named, … had no write and … were only partly written.
- 358　文字列　指定したブロックのうち、更新のないものが … 個ありました。 ／ … of the blocks named had no write.
- 360　文字列　電源断を見送りました。 ／ The power cut was called off. 

## FaultSummary（Sources/HanaLima/Views/FaultCutViews.swift:364）

- 367　文字列　ブロック …（セクタ …〜…） ／ block … (sectors …–…)
- 368　文字列　ほか … 個 ／ … more
- 374　文字列　遅延 … ms ／ delay … ms
- 382　文字列　すべて捨てる ／ Discard All
- 383　文字列　… % を残す（seed値 …） ／ keeps …% (seed …)
- 385　文字列　… % を残す（seed値 …、… の … ブロックはファイル内の位置で判定） ／ keeps …% (seed …; … blocks of … picked by their place in the file)
- 386　文字列　指定した … ブロックを捨てる ／ drops the … blocks named
- 387　文字列　記録から再試験 ／ replays a record
- 390　文字列　フラッシュに嘘をつく · … ／ Lies about flushes · …
- 396　文字列　すぐに発動 ／ right away
- 397　文字列　書き込み … 回で発動 ／ after … writes
- 398　文字列　フラッシュ … 回で発動 ／ after … flushes
- 401　文字列　… · … · … 秒 ／ … · … · … s

## FaultImageSection（Sources/HanaLima/Views/FaultCutViews.swift:59）
元: FaultTab

- `body`
  - 71　区画　電源断直後のディスク ／ Disks as Power Cuts Left Them
  - 78　ボタン　この状態から試験用ディスクを作る… ／ Create a Test Disk from This State…
  - 79　ボタン　削除… ／ Delete…
  - 83　文　ID は電源断の詳細と同じです。容量には、元のディスクと共有している分も入ります。ゲストのデータが入っています。仮想マシンを削除すると、これらも消えます。 ／ The ID is that of the power cut’s details. The size includes what is shared with the original disk. These hold the guest’s data. Deleting the virtual machine deletes them too.
  - 86　アラート　この状態から試験用ディスクを作りますか？ ／ Create a Test Disk from This State?
  - 88　ボタン　キャンセル ／ Cancel
  - 89　ボタン　作成して付ける ／ Create and Attach
  - 92　文字列　電源断直後と同じ内容の、新しいディスクが付きます。今のディスクは外れ、設定タブに残ります。壊れたセクタは引き継ぎません。ゲストでの名前が変わります。 ／ A new disk with the same contents as right after the power cut is attached. The current disk is detached and stays in the Settings tab. Bad sectors aren’t carried over. The name in the guest changes.
  - 93　文字列　電源断直後と同じ内容の、新しいディスクが付きます。壊れたセクタは引き継ぎません。ゲストでの名前は、付けたあとに表示します。 ／ A new disk with the same contents as right after the power cut is attached. Bad sectors aren’t carried over. Its name in the guest is shown once it is attached.
  - 95　確認　このディスクを削除しますか？ ／ Delete This Disk?
  - 97　ボタン　削除 ／ Delete
  - 99　文　元に戻せません。このディスクから作った試験用ディスクは残ります。 ／ You can’t undo this. Test disks created from this disk stay.

## FaultCutSheetView（Sources/HanaLima/Views/FaultCutViews.swift:105）
中: FaultCutCompareView、FaultCutDetailView ／ 元: FaultTab

- `body`
  - 120　ボタン　閉じる ／ Close

## FaultCutDetailView（Sources/HanaLima/Views/FaultCutViews.swift:128）
中: CopyableText、FaultCutRows、FaultCutRunRow ／ 元: FaultCutSheetView

- `body`
  - 145　区画　ブロックごとの判定 ／ Decision for Each Block
  - 146　文　候補なし ／ No candidates
  - 167　ボタン　削除… ／ Delete…
  - 168　ボタン　詳細を書き出す… ／ Export Details…
  - 170　スイッチ　電源断直後のディスクを残す ／ Keep the disk as the power cut left it
  - 171　ボタン　この記録で再試験する… ／ Replay This Record…
  - 179　確認　この詳細を削除しますか？ ／ Delete These Details?
  - 180　ボタン　削除 ／ Delete
  - 185　文　元に戻せません。この詳細での比較と再試験はできなくなります。 ／ You can’t undo this. These details can no longer be compared or replayed.
- `summary`
  - 192　区画　電源断の詳細 ／ Power Cut Details
  - 193　項目　日時 ／ Date
  - 194　文字列　取り込み ／ Imported
  - 194　文字列　この仮想マシンでの実行 ／ Run on this virtual machine
  - 194　項目　出所 ／ Origin
  - 195　文　履歴との対応を確認できません。 ／ No matching event is in the history.
  - 196　項目　記録の ID ／ Capture ID
  - 197　項目　ディスク ／ Disk
  - 198　項目　指定 ／ Fault
  - 199　項目　予約した時点の未保存の書き込み ／ Unsaved writes when armed
  - 199　文　… バイト ／ … bytes
  - 200　項目　予約からの上限による書き戻し ／ Write-Backs at the Cache Limit Since Arming
  - 200　文　… 回 ／ … times
  - 201　項目　嘘をついたフラッシュ ／ Flushes Lied About
  - 201　文　… 回 ／ … times
  - 203　文　再試験の元の記録とは、予約した時点の未保存の書き込み（元は … バイト）、上限による書き戻し（元は … 回）、壊れたセクタの表の更新番号（元は …、今回は …）のどれかが違います。 ／ This differs from the record it replayed in one of these: unsaved writes when armed (… bytes in that record), write-backs for a full cache (… in that record), or the revision of the bad-sector table (… in that record, … now).
  - 209　文　破棄した書き込み … バイト ／ Dropped writes: … bytes

## FaultCutRunRow（Sources/HanaLima/Views/FaultCutViews.swift:288）
元: FaultCutCompareView、FaultCutDetailView

- `body`
  - 297　文字列　ブロック … ／ Block …
  - 302　文　A: …
  - 303　文　B: …
  - 312　文　A: … · B: …
- 323　文字列　候補にない ／ not a candidate
- 326　文字列　判定なし ／ no decision
- 327　文字列　書き戻した ／ written back
- 327　文字列　書き戻しに選んだ ／ picked to be written
- 328　文字列　破棄した ／ dropped
- 328　文字列　破棄に選んだ ／ picked to be dropped
- 330　文字列　…（… セクタ） ／ … (… sectors)
- 338　文字列　セクタ … ／ Sectors …

## FaultCutRows（Sources/HanaLima/Views/FaultTab.swift:552）
中: CopyableText ／ 元: FaultCutDetailView、FaultEventRow

- `body`
  - 556　文　キャッシュに残っていた書き込み … バイト（… ブロック） ／ … bytes of writes were in the cache (… blocks)
  - 558　文　書き戻した書き込みはありません。 ／ No writes were written back.
  - 559　文　書き戻した書き込み … バイト（… ブロック） ／ … bytes of writes written back (… blocks)
  - 560　文　書き戻しに失敗しました。ファイルに残った量は分かりません。 ／ The write-back failed. How much reached the file is unknown.
  - 563　文　電源断の前の書き戻しに失敗していたため、ファイルに残った量は分かりません。 ／ A write-back failed before the power cut, so how much reached the file is unknown.
  - 566　文　選んで書き戻すまで … ms ／ … ms to pick and write back
  - 568　項目　候補の比較用の値 ／ Digest of the Candidates
  - 569　項目　書き戻しに選んだものの比較用の値 ／ Digest of the Blocks Picked for Write-Back

## FaultCutCompareView（Sources/HanaLima/Views/FaultCutViews.swift:215）
中: FaultCutRunRow ／ 元: FaultCutSheetView

- `body`
  - 227　区画　比較 ／ Comparison
  - 228　項目　試験 A ／ Test A
  - 229　項目　試験 B ／ Test B
  - 230　項目　候補の一致度 ／ Shared candidates
  - 231　文字列　候補なし ／ No candidates
  - 233　項目　共通する候補での判定の一致率 ／ Same decision among shared candidates
  - 234　文字列　比較できません ／ Not comparable
  - 237　文　別のディスクの記録です。番号が同じでも、同じデータとは限りません。 ／ These records are of different disks. Equal numbers don’t necessarily mean the same data.
  - 240　文　書き戻しに失敗した記録があります。書き戻しに選んだものは比べられますが、ファイルに残ったかは分かりません。 ／ A write-back failed. What was picked to be written can be compared, but whether it reached the file is unknown.
  - 245　区画　違いのあるブロック ／ Different Blocks
  - 246　文　違いはありません。 ／ There are no differences.
  - 250　区画　同じブロック ／ Same Blocks
  - 265　文字列　ディスクの容量が違うため、比較できません。 ／ The disks’ capacities differ, so these can’t be compared.
- 283　文字列　…（… / … セクタ） ／ … (… / … sectors)

## FaultStatusSection（Sources/HanaLima/Views/FaultTab.swift:116）
元: FaultTab

- 123　文字列　障害なし ／ No Fault
- 124　文字列　予約中 ／ Armed
- 125　文字列　発動中 ／ Active
- 126　文字列　電源断 ／ Power Cut
- `body`
  - 131　区画　時間の障害 ／ Timed Faults
  - 139　ボタン　解除 ／ Clear
  - 144　文　書き込みがあと … 回成功すると発動します。 ／ Fires after … more successful writes.
  - 145　文　フラッシュがあと … 回成功すると発動します。 ／ Fires after … more successful flushes.
  - 150　文字列　予約の残り時間 ／ Time Left to Fire
  - 150　文字列　障害の残り時間 ／ Time Left
  - 151　文　… 秒 ／ … s
  - 155　項目　待たせている要求 ／ Waiting Requests
  - 155　文　… 件 ／ …
  - 158　項目　嘘をついたフラッシュ ／ Flushes Lied About
  - 158　文　… 回 ／ … times
  - 160　項目　予約からの上限による書き戻し ／ Write-Backs at the Cache Limit Since Arming
  - 160　文　… 回 ／ … times
  - 165　文　フラッシュに嘘をついたあと、キャッシュ全体の書き戻しがまだ成功していません。嘘のないフラッシュか、キャッシュの上限による書き戻しが成功すると、その時点のキャッシュの内容がファイルに保存されます。 ／ Since a flush was lied about, no write-back of the whole cache has succeeded yet. When a flush that isn’t lied about, or a write-back at the cache limit, succeeds, the cache’s contents at that moment are saved to the file.
  - 168　項目　キャッシュに残っている書き込み ／ Writes in the Cache
  - 168　文　… バイト ／ … bytes
  - 169　項目　キャッシュの上限による書き戻し ／ Write-Backs at the Cache Limit
  - 169　文　… 回 ／ … times

## FaultArmSection（Sources/HanaLima/Views/FaultTab.swift:174）
中: FaultScenarioForm ／ 元: FaultTab

- `body`
  - 191　区画　障害の指定 ／ Fault
  - 192　選択　指定のしかた ／ Specify By
  - 193　選択　1 件 ／ One Fault
  - 194　文　シナリオ ／ Scenario
- `singleFault`
  - 221　選択　種類 ／ Type
  - 230　選択　発動の条件 ／ Trigger
  - 237　項目　成功回数 ／ Successes
  - 237　文　… 回 ／ … times
  - 239　文　ゲストからの要求を数えます。30 分以内に条件を満たさなければ予約は取り消されます。 ／ Counts requests from the guest. If the condition isn’t met within 30 minutes, the fault is canceled.
  - 244　入力欄　遅延（ミリ秒） ／ Delay (ms)
  - 247　文　遅延には 1〜10,000 の整数（半角）を入力してください。 ／ Enter a whole number from 1 to 10,000 for the delay.
  - 249　文　読み込み、書き込み、フラッシュを、要求ごとにこの時間だけ待たせてから処理します（1〜10,000 ミリ秒）。待ち時間は要求ごとなので、並んだ要求の分は積み重なりません。障害が終わると、待っている要求はすぐに処理されます。 ／ Each read, write and flush waits this long before it is processed (1–10,000 ms). The wait is per request, so queued requests don’t add up. When the fault ends, waiting requests are processed at once.
  - 254　項目　継続時間 ／ Duration
  - 254　文　… 秒 ／ … s
  - 258　文　ゲストがフラッシュを使わないため、電源断とフラッシュ回数の条件は選べません。 ／ The guest doesn’t use flushes, so a power cut and the flush count condition aren’t available.
  - 263　文字列　発動 ／ Fire
  - 263　文字列　予約 ／ Arm
  - 268　文　処理中は障害を予約したり発動したりできません。 ／ Can’t arm or fire a fault while another operation is running.
- `lieFields`
  - 276　スイッチ　フラッシュに嘘をつく ／ Lie About Flushes
  - 278　選択　電源断で残す書き込み ／ Writes Kept at the Power Cut
  - 279　選択　すべて捨てる ／ Discard All
  - 280　文　一部を残す ／ Keep Some
  - 281　文　破棄するブロックを指定する ／ Drop the blocks named
  - 285　項目　残す割合 ／ Share to Keep
  - 285　文　… %
  - 287　入力欄　乱数の seed値 ／ Random Seed
  - 290　文　seed値には 0〜4294967295 の整数（半角）を入力してください。 ／ Enter a whole number from 0 to 4294967295 for the seed.
  - 294　入力欄　破棄するブロック ／ Blocks to drop
  - 296　文　…で更新された部分だけを破棄します。ほかの更新は書き戻します。更新のないブロックが 1 つでもあれば、電源断を見送ります。 ／ Drops only what was written in: …. Everything else is written back. If any of these blocks has no write, the power cut is called off.
  - 299　文　4 KiB のブロックの番号を、「,」で区切って半角の整数で入力してください（1〜1,024 個、重複なし）。ディスクの先頭のブロックが 0 です。 ／ Enter 4 KiB block numbers separated by commas (1 to 1,024 of them, none twice). The first block of the disk is 0.
  - 303　文　電源断を予約してから発動するまで、ゲストのフラッシュに成功と答え、書き込みをファイルに書き戻しません。一部を残すときは、4 KiB のブロックごとに、seed値とブロックの番号で残すかを決めます。割合と seed値が同じなら、電源断のときにキャッシュにある同じブロックについて、同じ判断になります。予約中でも、次の書き込みでキャッシュが上限（64 MiB）を超えるときは、その書き込みの前にキャッシュ全体がファイルに書き戻されます。 ／ From arming the power cut until it happens, the disk reports the guest’s flushes as successful but doesn’t write the writes back to the file. To keep some, each 4 KiB block is kept or dropped by the seed and the block number. With the same share and seed, a block in the cache at the power cut gets the same decision. Even while armed, when the next write would take the cache over its limit (64 MiB), the whole cache is written back to the file before that write.
- `recordFields`
  - 310　スイッチ　ブロックごとに記録する ／ Record each block
  - 312　スイッチ　電源断直後のディスクを残す ／ Keep the disk as the power cut left it
  - 313　文　復旧処理が動く前の、このディスクの複製を残します。ゲストのデータが入ります。同じ内容のディスクを、あとから何度でも作れます。 ／ Keeps a clone of this disk from before any recovery runs. It holds the guest’s data. You can create disks with the same contents from it as often as you like.
  - 316　文　フラッシュに嘘をつかずにフラッシュの回数で発動すると、直前のフラッシュで書き戻しが済むため、候補は 0 件になります。 ／ When a power cut fires after a number of flushes without lying, the flush just before has written everything back, so there are 0 candidates.

## FaultScenarioForm（Sources/HanaLima/Views/FaultTab.swift:323）
元: FaultArmSection

- `body`
  - 364　文字列　シナリオ ／ Scenario
  - 366　ボタン　ファイルから読み込む… ／ Load from File…
  - 370　文　ゲストのファイルを調べています… ／ Checking guest files…
  - 371　ボタン　中止 ／ Cancel
  - 373　ボタン　開始 ／ Start
  - 385　文字列　手順 … ／ Step …
  - 388　文　最後の手順の電源断で、仮想マシン全体が強制停止されます。開始するときに確かめます。 ／ The power cut in the last step force-stops the whole virtual machine. You’ll be asked to confirm when you start.
  - 392　文　足した壊れたセクタは、シナリオが終わっても残ります。ゲストのファイルは、開始のときと、確かめて開始するときの 2 回調べます。 ／ Bad sectors that are added remain after the scenario ends. Guest files are checked twice: when you click Start and when you confirm.
  - 398　文　手順を上から順に実行します。障害の手順は、発動して継続時間が過ぎると次へ進みます。30 分以内に発動しなければ、そこで終わります。waitSeconds は障害を入れずに待つ手順です（1〜3,600 秒）。電源断は最後の手順にだけ置けます。 ／ Steps run from the top. A fault step moves on once it has fired and its duration has passed; if it doesn’t fire within 30 minutes, the scenario ends there. A waitSeconds step waits without a fault (1–3,600 seconds). A power cut can only be the last step.
  - 401　文　処理中はシナリオを開始できません。 ／ You can’t start a scenario while an operation is in progress.
- 417　文字列　32 KiB 以下の UTF-8 のテキストファイルを選んでください。 ／ Choose a UTF-8 text file of 32 KiB or less.

## FaultScenarioStatusSection（Sources/HanaLima/Views/FaultTab.swift:428）
元: FaultTab

- `body`
  - 434　区画　シナリオ ／ Scenario
  - 439　文　手順 … / … ／ Step … of …
  - 443　ボタン　シナリオを中止 ／ Cancel Scenario
  - 447　項目　待ちの残り時間 ／ Wait Remaining
  - 447　文　… 秒 ／ … s
  - 451　項目　終わった時点の手順 ／ Step at End
  - 451　文　… / …
  - 457　文　一時停止のあいだは次の手順に進みません。 ／ While the VM is paused, the scenario doesn’t move to the next step.

## FaultEventRow（Sources/HanaLima/Views/FaultTab.swift:573）
中: FaultCutRows ／ 元: FaultTab

- 582　文字列　予約 ／ Arm
- 583　文字列　発動 ／ Fire
- 584　文字列　解除 ／ Clear
- 585　文字列　期限切れ ／ Expired
- 586　文字列　リセットで終了 ／ Ended by Reset
- 587　文字列　電源断 ／ Power Cut
- 588　文字列　Mac の I/O エラー ／ I/O error on the Mac
- 589　文字列　壊れたセクタを追加 ／ Add Bad Sectors
- 590　文字列　壊れたセクタを削除 ／ Delete Bad Sectors
- 591　文字列　壊れたセクタをすべて削除 ／ Delete All Bad Sectors
- 592　文字列　書き直しですべて修復 ／ All Sectors Repaired on Write
- 593　文字列　壊れたセクタの表を保存できませんでした ／ Couldn’t save the bad sector table
- 594　文字列　壊れたセクタに初めて当たった ／ First Bad Sector Hit
- 595　文字列　シナリオを開始 ／ Start Scenario
- 596　文字列　シナリオの終了 ／ Scenario ended
- 597　文字列　電源断直後のディスクを残した ／ Kept the disk as the power cut left it
- 597　文字列　電源断直後のディスクを残せませんでした ／ Couldn’t keep the disk as the power cut left it
- `body`
  - 611　文　… · 嘘をついたフラッシュ … 回 ／ … · … flushes lied about
  - 613　文　予約からの上限による書き戻し … 回 ／ … write-backs at the cache limit since arming
  - 621　文　破棄した書き込み … バイト · キャッシュの上限による書き戻し … 回 ／ … bytes of writes discarded · … write-backs at the cache limit
  - 624　文　破棄した書き込みの量は不明 · キャッシュの上限による書き戻し … 回 ／ Discarded writes: unknown · … write-backs at the cache limit
  - 629　文　最後に実際に同期したフラッシュの要求番号は … です。 ／ The last flush actually synced was request ….
  - 631　文　この起動で実際に同期したフラッシュはありません。 ／ No flush has actually been synced since the VM started.
  - 634　文　最後に成功したフラッシュの要求番号は … です。 ／ The last successful flush was request ….
  - 641　ボタン　詳細を見る ／ Show Details
  - 643　文　詳細なし ／ No details
  - 648　文　ブロックごとの詳細を保存できませんでした: … ／ The details of each block couldn’t be saved: …
  - 653　文　シナリオ: …（手順 … / …） ／ Scenario: … (step … of …)
  - 655　文　シナリオの手順 … / … ／ Scenario step … of …
  - 657　文　シナリオ（… 手順） ／ Scenario (… steps)
  - 660　文　このシナリオの終わりを確かめられません（ドライバーが途中で終了したとみられます）。 ／ This scenario’s end can’t be confirmed (the driver probably ended before it finished).
  - 666　文　… … セクタ · 表のリビジョン … ／ … … sectors · table revision …
  - 672　文　遅延させた要求 … 件 ／ Delayed requests: …
  - 674　文　要求 … 件 · 書き込み成功 … 件 · フラッシュ成功 … 件 · エラー … 件 · 保留 … 件 ／ … requests · … writes · … flushes · … errors · … held

## OperationBanner（Sources/HanaLima/Views/InstanceDetailView.swift:208）
中: DownloadProgressView ／ 元: InstanceDetailView

- `body`
  - 226　ボタン　中止 ／ Cancel
  - 227　文字列　読み込みを中止します。仮想マシンは作られません。 ／ Stops the import. No virtual machine is created.
  - 228　文字列　移動を中止します。元のディスクはそのまま残ります。 ／ Stops the move. The original disk stays as it is.
  - 236　ボタン　中止 ／ Cancel
  - 237　ヘルプ　書き出しを中止します。書きかけのファイルは残りません。 ／ Stops the export. The partly written file isn’t kept.
  - 242　文　…に失敗: … ／ … failed: …
  - 248　ボタン　起動し直す ／ Start Over
  - 250　ボタン　ログを見る ／ Show Log
  - 251　ボタン　閉じる ／ Close

## DownloadProgressView（Sources/HanaLima/Views/InstanceDetailView.swift:425）
元: OperationBanner

- `body`
  - 430　文　ダウンロード中: … ／ Downloading: …
- 449　文字列　…/秒 ／ …/s
- 452　文字列　残り 約 … ／ About … left

## BootTroubleBanner（Sources/HanaLima/Views/InstanceDetailView.swift:265）
元: InstanceDetailView

- `body`
  - 275　ボタン　停止 ／ Stop
  - 277　ボタン　起動し直す ／ Start Over
  - 280　ボタン　画面を開く ／ Open Screen
  - 283　ボタン　ログを見る ／ Show Log
- 289　文字列　起動の途中で仮想マシンが止まりました。 ／ The virtual machine stopped while it was starting.
- 290　文字列　起動が進んでいないようです。1 つ目の CPU だけが動き続け、ディスクを読んでいません。そのまま待つこともできます。 ／ The start doesn’t seem to get on: only the first CPU keeps running, and nothing is read from the disk. You can also keep waiting.
- 293　文字列　起動メニューで選択を待っているときも、この表示になります。 ／ This also appears while a boot menu waits for a choice.
- 296　文字列　AI による構築の途中です。停止したあと、構築をやり直してもらってください。 ／ An AI is building this setup. After stopping the virtual machine, ask it to run the build again.

## BootNoticeBanner（Sources/HanaLima/Views/InstanceDetailView.swift:303）
元: InstanceDetailView

- `body`
  - 313　ボタン　ログを見る ／ Show Log
  - 315　ボタン　画面を開く ／ Open Screen
  - 317　ボタン　停止 ／ Stop
  - 321　文字列　起動しましたが、一部を確かめられませんでした。使えない機能があるかもしれません。 ／ The virtual machine started, but some checks failed. Some features may not work.
  - 323　ボタン　ログを見る ／ Show Log
  - 324　ボタン　閉じる ／ Close
- 333　文字列　仮想マシンは動いています。準備完了をまだ確かめられません。処理が続いていれば、止めずに待てます。 ／ The virtual machine is running. HanaLima can’t confirm yet that it is ready. If it is still working, you can wait without stopping it.
- 335　文字列　仮想マシンは動いています。準備完了をまだ確かめられません。処理が続いていれば、止めずに待てます。 いま確かめていること: …（…/…） ／ The virtual machine is running. HanaLima can’t confirm yet that it is ready. If it is still working, you can wait without stopping it. Being checked now: … (…/…)

## InstanceNoticeBanner（Sources/HanaLima/Views/InstanceDetailView.swift:340）
元: InstanceDetailView

- `body`
  - 349　文字列　休止中です。起動すると、休止したときの状態から再開します。 ／ Hibernated. Starting it resumes from where it hibernated.
  - 350　ボタン　保存した状態を捨てる… ／ Discard Saved State…
  - 355　文字列　まだ OS が入っていません。インストーラーの ISO（…）から OS を入れると、仮想マシンとして使えるようになります。 ／ No OS yet. Install one from the installer ISO (…) and this becomes a usable virtual machine.
  - 356　ボタン　インストーラーを開く ／ Open Installer
  - 361　文字列　隔離の準備中: 最初の起動だけ NIC 0（Lima のユーザーモード NAT）を付けます。最初の起動が終わったあとに停止すると自動で外れ、次の起動から隔離されます。 ／ Preparing isolation: NIC 0 (Lima's user-mode NAT) is attached for the first boot only. It comes off automatically when the VM stops after that boot has finished, and the next start is isolated.
  - 366　文字列　この仮想マシンのディスクは「…」と同じファイルです（limactl clone でコピーした仮想マシンなど）。起動すると「…」のディスクを書き換えるため、起動できません。 ／ This virtual machine’s disk is the same file as that of “…” (for example, a VM copied with limactl clone). It can’t start, because it would write to the disk of “…”.
  - 367　ボタン　ディスクを独立させる ／ Give Disk Its Own Copy
  - 372　文字列　ディスクの保存先 … が見つかりません。外付けドライブを接続してください。 ／ The disk's location … can't be found. Connect the external drive.
  - 377　文字列　… にあるディスクは、この仮想マシンのものとして登録したディスクと違います。確かめるまで起動できません。「設定」タブの「ディスクの保存場所」を見てください。 ／ The disk at … isn’t the one registered for this virtual machine. It can’t start until you check it: see Disk Location in the Settings tab.
  - 382　文字列　NIC が、削除したネットワーク … を指しています。このままでは起動できません。 ／ A NIC points to the deleted network …, so this virtual machine can't start.
  - 383　文字列　NIC を外して再起動 ／ Remove NIC and Restart
  - 383　文字列　NIC を外す ／ Remove NIC
  - 393　文字列　ネットワーク … のヘルパーが古いバージョンのまま動いています（仮想マシンが接続している間は入れ替えられません）。再起動すると新しいバージョンに切り替わり、保存した設定を読めるようになります。 ／ The helper of network … is still the older build (it can't be replaced while a VM is connected). Restarting switches to the new one, which can read the saved settings.
  - 394　文字列　ネットワーク … の設定を変更しました。再起動すると新しい設定で通信します。 ／ The settings of network … changed. Restart to use the new settings.
  - 395　ボタン　再起動 ／ Restart

## DropTargetOverlay（Sources/HanaLima/Views/InstanceDetailView.swift:459）
元: InstanceDetailView

- `body`
  - 472　文　「…」へ送る ／ Send to “…”

## LogTab（Sources/HanaLima/Views/LogTab.swift:7）
中: FollowedLog、LogLinesView ／ 元: InstanceDetailView

- `controls`
  - 90　スイッチ　デバッグ ／ Debug
  - 92　ヘルプ　debug レベルのメッセージも表示します ／ Also show debug-level messages
  - 102　入力欄　検索 ／ Search
  - 107　ボタン　Finder で表示 ／ Show in Finder
  - 108　ボタン　コンソールで開く ／ Open in Console
  - 120　文字列　最後のコマンド: …（実行中） ／ Last command: … (running)
  - 120　文字列　最後のコマンド: … ／ Last command: …
- 155　文字列　「…」を含む行はありません。 ／ No lines contain “…”.
- 157　文字列　このセッションで実行したコマンドはまだありません。 ／ No commands have run in this session yet.
- 158　文字列　イベントはまだありません。 ／ No events yet.
- 159　文字列　起動の記録はまだありません。 ／ No boot record yet.
- 160　文字列　ホストエージェントのログはまだありません。 ／ No host agent log yet.
- 162　文字列　シリアルコンソールのログはありません。 ／ There is no serial console log.
- 163　文字列　… は空です。ゲストによっては、このコンソールに何も出力しません。 ／ … is empty. Some guests don't write anything to this console.

## Source（Sources/HanaLima/Views/LogTab.swift:13）

- 24　文字列　コマンド出力 ／ Command Output
- 25　文字列　イベント ／ Events
- 26　文字列　起動の記録 ／ Boot Record
- 27　文字列　ホストエージェント ／ Host Agent
- 28　文字列　シリアルコンソール ／ Serial Console

## OverviewTab（Sources/HanaLima/Views/OverviewTab.swift:6）
中: AutostartToggle、CopyableText、FileTransferSection、OriginSection、PerformanceSection、ProtectionToggle、ScreenThumbnail、StatusDot、USBSection、WirelessReceptionSection ／ 元: InstanceDetailView

- 15　文字列　削除したネットワーク「…」 ／ Deleted network “…”
- 23　文字列　…（固定） ／ … (fixed)
- 29　文字列　192.168.5.0/24 (標準) ／ 192.168.5.0/24 (standard)
- 29　文字列　なし（隔離） ／ None (isolated)
- 36　文字列　画面には Mac のクリップボードから貼り付けできません。長いコマンドは、コンソールタブのシェルに貼り付けてください。 ／ The screen can’t take a paste from the Mac’s clipboard. Paste long commands into the shell in the Console tab.
- 39　文字列　Mac のクリップボードを共有しています。デスクトップでは貼り付けられます（ゲストに spice-vdagent が要ります）。テキストのコンソールには貼り付けられないので、長いコマンドはコンソールタブのシェルか「シリアル」に貼り付けてください。 ／ The Mac’s clipboard is shared, so you can paste on the desktop (the guest needs spice-vdagent). A text console can’t take a paste: paste long commands into the shell or “Serial” in the Console tab.
- 41　文字列　画面には Mac のクリップボードから貼り付けできません。デスクトップのゲストなら、設定タブで共有できます。長いコマンドは、コンソールタブのシェルか「シリアル」に貼り付けてください。 ／ The screen can’t take a paste from the Mac’s clipboard. A desktop guest can share it from the Settings tab. Paste long commands into the shell or “Serial” in the Console tab.
- `body`
  - 46　区画　状態 ／ Status
  - 47　項目　状態 ／ Status
  - 55　項目　メッセージ ／ Message
  - 59　文　オン ／ On
  - 61　ラベル　使い捨てモード ／ Disposable Mode
  - 62　文字列　停止すると、この起動での変更を捨てます。 ／ Stopping discards the changes made since it started.
  - 63　文字列　次の起動は、今のディスクの複製で動きます。変更は停止で捨てます。 ／ The next start runs on a copy of the current disk. Changes are discarded at stop.
  - 68　項目　時計の速さ ／ Clock Speed
  - 71　項目　起動時の日時 ／ Date at Start
  - 73　文字列　ログイン時に自動で起動 ／ Start at Login
  - 84　区画　画面 ／ Screen
  - 88　ボタン　画面を開く ／ Open Screen
  - 89　ヘルプ　仮想マシンの画面ウィンドウを前に出します（閉じていても開き直せます）。 ／ Brings the VM's screen window to the front (it can be reopened after being closed).
  - 93　文　起動すると、ここに仮想マシンの画面が表示されます。 ／ The VM's screen appears here when it's running.
  - 102　区画　ハードウェア ／ Hardware
  - 103　項目　仮想 CPU ／ CPUs
  - 103　文　—
  - 103　文字列　… コア ／ … cores
  - 103　文字列　—
  - 104　項目　メモリ ／ Memory
  - 105　項目　ディスク ／ Disk
  - 110　文　…（外部: …） ／ … (external: …)
  - 112　文　…（外部・見つかりません） ／ … (external, not found)
  - 114　文　…（外部・登録したディスクと違います） ／ … (external, not the registered disk)
  - 118　項目　追加ディスク ／ Additional Disks
  - 120　項目　仮想化方式 ／ Virtualization
  - 121　項目　アーキテクチャ ／ Architecture
  - 132　区画　ネットワーク ／ Networks
  - 133　項目　ユーザーモード ／ User-mode
  - 135　文　隔離中は、ホスト側の名前解決（hostResolver）と containerd（nerdctl）をドライバーが無効にします。lima.yaml の設定はそのままです。 ／ While isolated, the driver turns off host-side name resolution (hostResolver) and containerd (nerdctl). The settings in lima.yaml stay as they are.
  - 139　項目　NIC …
  - 143　文　インターフェース: … ／ Interface: …
  - 146　文　IP: …
  - 150　文　MAC: …
  - 156　項目　無線 LAN ／ Wi-Fi
  - 156　文字列　定義のない無線 LAN ／ Missing Wi-Fi network
  - 160　区画　接続 ／ Connection
  - 161　項目　ホスト名 ／ Hostname
  - 163　項目　SSH
  - 166　項目　SSH ポート ／ SSH Port
  - 168　項目　シェル ／ Shell
  - 171　区画　その他 ／ Other
  - 172　項目　ディレクトリ ／ Directory
  - 178　項目　Lima バージョン ／ Lima Version

## ScreenThumbnail（Sources/HanaLima/Views/OverviewTab.swift:210）
元: OverviewTab

- `body`
  - 229　ラベル　一時停止中 ／ Paused
- 265　文字列　画面を取得できません。仮想マシンの画面ウィンドウが開いていることを確認してください。 ／ Can't capture the screen. Make sure the VM's display window is open.
- 266　文字列　画面を更新できません（画面ウィンドウが閉じられた可能性があります）。 ／ Can't update the screen (the display window may have been closed).

## USBSection（Sources/HanaLima/Views/OverviewTab.swift:273）
元: OverviewTab

- `body`
  - 279　区画　USB 機器 ／ USB Devices
  - 283　文　前のバージョンの HanaLima で起動しています。次の起動から、振り分けに従って受け取ります。 ／ Started by an earlier version of HanaLima. From its next start, it receives devices according to the routing.
  - 285　文　いまは USB 機器を受け取っていません。起動の途中のほか、USB のコントローラーの無い構成で休止から再開したときや、USB に対応していない HanaLima やドライバーで起動したときにこうなります。この HanaLima から止めて起動し直すと受け取ります。 ／ Not receiving USB devices. This happens while the VM is starting, after it resumes from hibernation without a USB controller, or when a HanaLima or driver without USB support started it. Stop it and start it from this HanaLima to receive devices.
  - 287　文　受け取っている機器はありません。 ／ Not receiving any devices.
  - 298　文　規則の無い機器は、この仮想マシンが受け取ります。 ／ This VM receives devices without a rule.
  - 300　ボタン　振り分けを編集… ／ Edit Routing…

## OriginSection（Sources/HanaLima/Views/OverviewTab.swift:314）
中: GuestOSRow ／ 元: OverviewTab

- `body`
  - 323　区画　由来とメモ ／ Origin and Note
  - 325　項目　コピー元 ／ Copied From
  - 330　文　…（削除済み） ／ … (deleted)
  - 333　文　のスナップショット「…」 ／ (snapshot “…”)
  - 339　項目　作成元 ／ Created From
  - 341　文　インストーラーの ISO（…） ／ Installer ISO (…)
  - 347　文　（作成時は …） ／ (… when created)
  - 357　項目　作成日時 ／ Created
  - 360　項目　この仮想マシンのコピー ／ Copies of This VM
  - 370　文　この仮想マシンの用途や状態 ／ What this virtual machine is for, or its state
  - 370　入力欄　メモ ／ Note

## GuestOSRow（Sources/HanaLima/Views/OverviewTab.swift:385）
元: OriginSection

- `body`
  - 391　項目　OS
  - 395　文　（… に確認） ／ (checked …)
  - 398　文字列　未確認 ／ Not checked
  - 398　文字列　未確認（起動すると確認します） ／ Not checked (checked when the VM starts)
  - 403　ボタン　確認する ／ Check Now
  - 405　ヘルプ　ゲストの中で OS の名前とバージョンを読み直します。 ／ Reads the OS name and version again in the guest.

## FileTransferSection（Sources/HanaLima/Views/OverviewTab.swift:413）
元: OverviewTab

- `body`
  - 419　区画　ファイル ／ Files
  - 422　ラベル　ゲストへ送る… ／ Send to Guest…
  - 425　ラベル　ゲストから取り出す… ／ Fetch from Guest…
  - 429　文字列　Finder からこの画面にドロップしても送れます。 ／ You can also drop a file or folder from Finder onto this view.

## PerformanceSection（Sources/HanaLima/Views/PerformanceSection.swift:8）
元: OverviewTab

- 16　文字列　ゲストの中のメモリの使用量は、Linux のゲストでだけ測れます。 ／ Memory use inside the guest can be measured only for Linux guests.
- 17　文字列　一時停止中は、ゲストの中のメモリの使用量を測れません。 ／ Memory use inside the guest can’t be measured while the virtual machine is paused.
- 18　文字列　ゲストの中のメモリの使用量を測っています… ／ Measuring memory use inside the guest…
- `body`
  - 22　区画　性能 ／ Performance
  - 24　スイッチ　CPU・メモリ・ディスクを測る ／ Measure CPU, Memory and Disk
  - 25　文　オンのあいだ、実行中の仮想マシンの概要を開くと測ります。Linux のゲストでは、メモリを読む小さなスクリプトをゲストの中で動かします。 ／ While this is on, a running virtual machine is measured when its overview is open. In Linux guests, a small script that reads memory use runs inside the guest.
- `graphs`
  - 40　文　CPU
  - 42　文字列　時刻 ／ Time
  - 42　文字列　CPU
  - 42　文字列　区間 ／ Run
  - 50　文　メモリ（ゲストの中） ／ Memory (Inside the Guest)
  - 54　文字列　時刻 ／ Time
  - 54　文字列　メモリ ／ Memory
  - 54　文字列　区間 ／ Run
  - 56　文字列　時刻 ／ Time
  - 56　文字列　メモリ ／ Memory
  - 56　文字列　区間 ／ Run
  - 66　文　ディスク ／ Disk
  - 67　文　読み込み …/秒・書き込み …/秒 ／ Read …/s · Write …/s
  - 70　文字列　時刻 ／ Time
  - 70　文字列　速さ ／ Rate
  - 71　文字列　区間 ／ Run
  - 72　文字列　読み込み ／ Read
  - 72　文字列　種類 ／ Type
  - 73　文字列　時刻 ／ Time
  - 73　文字列　速さ ／ Rate
  - 74　文字列　区間 ／ Run
  - 75　文字列　書き込み ／ Write
  - 75　文字列　種類 ／ Type
  - 82　項目　Mac で使っているメモリ ／ Memory Used on This Mac
  - 85　文　CPU は、割り当てた仮想 CPU をすべて使い切ったときを 100 とした割合です。CPU とディスクは、Mac の側で測った値です。「Mac で使っているメモリ」は、ゲストが一度使ったメモリを含み、ゲストが解放しても減りません。 ／ CPU is a percentage, where 100 means all of the VM’s virtual CPUs are busy. CPU and disk are measured on the Mac. “Memory Used on This Mac” includes memory the guest has used once, and doesn’t go down when the guest frees it.

## ProtectionToggle（Sources/HanaLima/Views/SettingsView.swift:98）
元: OverviewTab

- `body`
  - 115　文　削除を禁止 ／ Prevent Deletion
  - 116　文　HanaLima とターミナルの limactl delete で削除できなくなります。 ／ Neither HanaLima nor limactl delete in Terminal can delete it.

## WirelessReceptionSection（Sources/HanaLima/Wireless/WirelessViews.swift:57）
中: WirelessClientsSection、WirelessState ／ 元: OverviewTab

- `body`
  - 70　区画　無線 LAN: … ／ Wi-Fi: …
- `station`
  - 92　文　ほかに届いている電波 ／ Other signals that reach it
- `row`
  - 101　文　受信 … dBm ／ Signal … dBm
  - 105　文　接続中 ／ Connected

## WirelessClientsSection（Sources/HanaLima/Wireless/WirelessViews.swift:6）
元: WirelessReceptionSection、WirelessWindow

- `body`
  - 12　文　つながっている端末はありません ／ No clients connected
  - 15　文　規格は不明 ／ Standard unknown
  - 22　文　ヘルパーが動き始める前からつながっている端末の規格は、つなぎ直すまで分かりません。 ／ The standard of a client that connected before the helper started stays unknown until it connects again.

## WirelessState（Sources/HanaLima/Wireless/WirelessViews.swift:36）
元: WirelessReceptionSection、WirelessWindow

- `body`
  - 44　文　無線の NIC が動いていません ／ Wireless NIC not running
  - 48　文　接続先のアクセスポイントの電波が止まっています ／ Its access point has stopped transmitting
  - 49　文　アクセスポイントへの接続を試しています ／ Trying to connect to an access point
  - 50　文　アクセスポイントに未接続 ／ Not connected to an access point

## SnapshotTab（Sources/HanaLima/Views/SnapshotTab.swift:7）
中: CreateSnapshotSheet、DiskSnapshotContent、StopFirstBar ／ 元: InstanceDetailView

- `body`
  - 23　文字列　登録したディスクと違います ／ Not the Registered Disk
- `content`
  - 39　文字列　タグ ／ Tag
  - 40　文字列　作成日時 ／ Created
  - 44　文　—
  - 47　文字列　メモリの状態 ／ Memory State
  - 49　文　—
  - 50　文　なし（ディスクのみ） ／ None (disk only)
  - 57　ボタン　この状態に復元… ／ Restore to This State…
  - 58　ボタン　この状態から新しい仮想マシン… ／ New Virtual Machine from This State…
  - 62　ボタン　削除… ／ Delete…
  - 67　文字列　スナップショットはありません ／ No Snapshots
  - 68　文　停止中に「作成」を押すと、その時点のディスクの状態を保存します。 ／ While the VM is stopped, click Create to save the disk's current state.
  - 73　文　起動ディスクの状態を保存します。追加ディスクは対象外です。 ／ Saves the boot disk's state. Additional disks are not included.
  - 76　ボタン　復元… ／ Restore…
  - 78　ボタン　削除… ／ Delete…
  - 80　ボタン　作成… ／ Create…
  - 92　確認　「…」の状態に復元しますか？ ／ Restore to “…”?
  - 94　ボタン　復元 ／ Restore
  - 98　文　起動ディスクが、このスナップショットを作成した時点の内容に戻ります。それ以降の変更は失われます。 ／ The boot disk goes back to its state when this snapshot was taken. Later changes are lost.
  - 100　確認　スナップショット「…」を削除しますか？ ／ Delete snapshot “…”?
  - 102　ボタン　削除 ／ Delete
  - 106　文　この操作は取り消せません。 ／ This can't be undone.

## CreateSnapshotSheet（Sources/HanaLima/Views/SnapshotTab.swift:111）
元: SnapshotTab

- 119　文字列　英数字と . _ - で 64 文字以内にしてください（先頭は英数字）。 ／ Use up to 64 letters, digits, . _ or -, starting with a letter or digit.
- 120　文字列　同じタグのスナップショットがあります。 ／ A snapshot with this tag already exists.
- `body`
  - 127　入力欄　タグ ／ Tag
  - 133　文　「…」の起動ディスクの現在の状態を保存します。 ／ Saves the current state of “…”'s boot disk.
  - 140　ボタン　キャンセル ／ Cancel
  - 142　ボタン　作成 ／ Create

## StopFirstBar（Sources/HanaLima/Views/SnapshotTab.swift:156）
元: DiskSnapshotContent、SnapshotTab

- `body`
  - 162　ラベル　スナップショットの作成・復元・削除は、仮想マシンを停止してから行えます。 ／ Stop the VM to create, restore or delete snapshots.
  - 164　ボタン　停止 ／ Stop

## DiskSnapshotContent（Sources/HanaLima/Views/SnapshotTab.swift:174）
中: CreateDiskSnapshotSheet、StopFirstBar ／ 元: SnapshotTab

- `body`
  - 197　文字列　ディスクのある外付けドライブが接続されていません ／ The External Drive with the Disk Isn’t Connected
  - 198　文　スナップショットはディスクと同じドライブにあります。ドライブを接続すると表示します。 ／ Snapshots are kept on the same drive as the disk. Connect the drive to see them.
- `content`
  - 211　文字列　名前 ／ Name
  - 212　文字列　作成日時 ／ Created
  - 218　ボタン　この状態に戻す… ／ Restore to This State…
  - 219　ボタン　この状態から新しい仮想マシン… ／ New Virtual Machine from This State…
  - 222　ボタン　削除… ／ Delete…
  - 227　文字列　スナップショットはありません ／ No Snapshots
  - 228　文　停止中に「作成」を押すと、今の状態を保存します。あとで、いつでもこの仮想マシンをその状態に戻せます。 ／ While stopped, click Create to save the current state. You can restore this virtual machine to it at any time.
  - 237　文　起動ディスクと EFI の状態を APFS のクローンで保存します（すぐに終わり、容量はその後に変わった分だけ使います）。設定と追加ディスクは含みません。別の仮想マシンとして並べて使うなら「複製」を使います。 ／ Saves the boot disk and EFI state as APFS clones (instant; they take space only as the disk changes afterwards). Settings and additional disks aren’t included. To use another virtual machine side by side, use Copy instead.
  - 244　ボタン　戻す… ／ Restore…
  - 246　文字列　使い捨てモードをオフにしてから戻します。 ／ Turn disposable mode off to restore a snapshot.
  - 247　ボタン　新しい仮想マシン… ／ New Virtual Machine…
  - 249　ヘルプ　このスナップショットの状態から、新しい仮想マシンを作ります。 ／ Makes a new virtual machine in the state of this snapshot.
  - 250　ボタン　削除… ／ Delete…
  - 252　ボタン　作成… ／ Create…
  - 263　確認　「…」の状態に戻しますか？ ／ Restore to “…”?
  - 265　ボタン　戻す ／ Move Back
  - 269　文　起動ディスクが、このスナップショットを作成した時点の内容に戻ります。それ以降の変更は失われます（残したいなら、先にスナップショットを作成してください）。スナップショット自体は残ります。 ／ The boot disk returns to its contents when this snapshot was made. Changes since then are lost (to keep them, make a snapshot first). The snapshot itself stays.
  - 271　確認　スナップショット「…」を削除しますか？ ／ Delete snapshot “…”?
  - 273　ボタン　削除 ／ Delete
  - 277　文　この操作は取り消せません。 ／ This can't be undone.

## CreateDiskSnapshotSheet（Sources/HanaLima/Views/SnapshotTab.swift:286）
元: DiskSnapshotContent

- `body`
  - 295　文　例: アップデート前 ／ e.g. Before update
  - 295　入力欄　名前 ／ Name
  - 296　文　「…」の起動ディスクの今の状態を保存します。 ／ Saves the current state of the boot disk of “…”.
  - 303　ボタン　キャンセル ／ Cancel
  - 305　ボタン　作成 ／ Create

## NetworkListView（Sources/HanaLima/Views/NetworkListView.swift:7）
中: BuiltinRow、NetworkEditorSheet、NetworkMapView、NetworkRow、WirelessListSection ／ 元: ContentView

- `body`
  - 21　タイトル　ネットワーク ／ Networks
  - 22　文字列　… 個の仮想ネットワーク ／ … virtual networks
  - 25　選択　表示 ／ View
  - 26　ラベル　一覧 ／ List
  - 27　ラベル　構成図 ／ Map
  - 30　ヘルプ　一覧と構成図を切り替える ／ Switch between the list and the map
  - 35　ラベル　新規ネットワーク ／ New Network
  - 36　ヘルプ　新規ネットワーク ／ New Network
  - 37　ラベル　編集 ／ Edit
  - 38　ヘルプ　編集 ／ Edit
  - 40　ラベル　削除 ／ Delete
  - 41　ヘルプ　削除 ／ Delete
- `list`
  - 55　文　仮想ネットワークはまだありません。＋ で作成できます。 ／ No virtual networks yet. Create one with +.
  - 64　区画　HanaLima 仮想ネットワーク ／ HanaLima Virtual Networks
  - 66　文　macOS の vmnet を使い、ブリッジも含めて管理者権限なしで動作します。仮想マシンの「設定 → ネットワーク」で NIC を追加して接続します。 ／ Built on macOS vmnet; works without administrator rights, bridges included. Connect a VM by adding a NIC in its Settings → Network.
  - 73　文字列　ユーザーモード NAT ／ User-mode NAT
  - 73　文字列　192.168.5.0/24・全 VM に常に存在・ホストからゲスト IP へは届かない ／ 192.168.5.0/24 · on every VM · the host can't reach guest IPs
  - 75　文字列　VZ 専用の NAT・サブネット指定不可（通常 192.168.64.0/24） ／ NAT for VZ only · fixed subnet (usually 192.168.64.0/24)
  - 84　区画　組み込みのネットワーク（参考） ／ Built-in Networks (for Reference)
  - 88　文字列　lima:shared・host・bridged は Lima の従来方式（socket_vmnet、root で動作）です。新しく作るなら、root の要らない HanaLima の仮想ネットワークをどうぞ。 ／ lima:shared, host and bridged are Lima's classic networks (socket_vmnet, running as root). For new ones, try HanaLima's virtual networks: no root needed.
  - 89　文字列　lima:shared・host・bridged（Lima の従来方式）は、Lima の手順で socket_vmnet を入れると使えます。HanaLima の仮想ネットワークなら不要です。 ／ lima:shared, host and bridged (Lima's classic networks) work once socket_vmnet is installed by Lima's instructions. HanaLima's virtual networks don't need it.
  - 93　文字列　Lima のドキュメント（vmnet） ／ Lima Documentation (vmnet)
  - 101　確認　ネットワーク「…」を削除しますか？ ／ Delete network “…”?
  - 103　ボタン　削除 ／ Delete
  - 108　文　次の仮想マシンがこのネットワークを使っています: …。削除すると、実行中のものはこのネットワークで通信できなくなり、次の起動前にこの NIC を外すことになります（起動するときに外すかどうかを尋ねます）。 ／ These virtual machines use this network: …. After deleting it, running ones lose this network, and the NIC must be removed before their next start (HanaLima asks when you start them).
  - 110　文　この操作は取り消せません。 ／ This can't be undone.
- `menu`
  - 126　ボタン　編集… ／ Edit…
  - 127　ボタン　ログを表示 ／ Show Log
  - 131　ボタン　削除… ／ Delete…
- 136　文字列　socket_vmnet の NAT・… ／ socket_vmnet NAT · …
- 137　文字列　socket_vmnet のホストオンリー・… ／ socket_vmnet host-only · …
- 138　文字列　socket_vmnet のブリッジ・… ／ socket_vmnet bridge · …
- 139　文字列　VM 間ネットワーク（root 不要）・… ／ VM-to-VM network (no root) · …

## NetworkRow（Sources/HanaLima/Views/NetworkListView.swift:145）
中: StateBadge、StatusDot ／ 元: NetworkListView

- 150　文字列　詳細はログを確認してください ／ See the log for details
- 152　文字列　macOS がこのサブネットを使用中として扱っているため、ネットワークを作成できません。サブネットを変更するか、Mac を再起動してください。（…） ／ macOS considers this subnet in use, so the network can't be created. Change the subnet or restart your Mac. (…)
- `body`
  - 173　文　… の LAN に接続・IP は LAN の DHCP から ／ Joins the LAN on … · IP from the LAN's DHCP
  - 175　文　Mac は参加しない・HanaLima は DHCP と DNS を配らない ／ The Mac is not on it · HanaLima serves no DHCP or DNS
  - 177　文　…・VM 同士のみ・ルーター … ／ … · VMs only · router …
  - 179　文　…・VM 同士のみ（Mac は参加しない） ／ … · VMs only (the Mac is not on it)
  - 181　文　…・ゲートウェイ … ／ … · gateway …
  - 191　文　…（固定） ／ … (fixed)
  - 201　文　別名 … → … ／ Alias … → …
  - 201　文字列　リースなし ／ No lease

## StateBadge（Sources/HanaLima/Views/NetworkListView.swift:222）
中: StatusDot ／ 元: NetworkRow

- 235　文字列　稼働中（… 台接続） ／ Running (… attached)
- 235　文字列　稼働中 ／ Running
- 236　文字列　エラー ／ Error
- 237　文字列　待機中 ／ Idle
- 238　文字列　未登録 ／ Not registered

## NetworkEditorSheet（Sources/HanaLima/Views/NetworkListView.swift:277）
中: RemoveButton ／ 元: NetworkListView

- `reservationSection`
  - 317　文　固定 IP はありません ／ No fixed IPs
  - 321　文　52:55:55:xx:xx:xx
  - 321　入力欄　MAC アドレス ／ MAC Address
  - 325　入力欄　IP アドレス ／ IP Address
  - 328　文　VM 名など ／ e.g. VM name
  - 328　入力欄　メモ ／ Note
  - 334　メニュー　固定 IP を追加 ／ Add Fixed IP
  - 336　ボタン　…（…） ／ … (…)
  - 341　ボタン　MAC アドレスを手動で入力 ／ Enter MAC Address Manually
  - 348　区画　固定 IP（DHCP 予約） ／ Fixed IPs (DHCP Reservations)
  - 350　文　指定した MAC アドレスの NIC に常に同じ IP を割り当てます。VM の一覧には、このネットワークに接続している VM が表示されます。反映には VM の再起動が必要です。 ／ Always gives the NIC with this MAC address the same IP. The menu lists VMs attached to this network. Restart the VM to apply.
- `aliasSection`
  - 374　文　別名はありません ／ No aliases
  - 378　入力欄　名前 ／ Name
  - 381　文　52:55:55:xx:xx:xx
  - 381　入力欄　MAC アドレス ／ MAC Address
  - 386　ボタン　…（…） ／ … (…)
  - 394　ヘルプ　この MAC アドレスを選ぶ ／ Choose this MAC address
  - 403　メニュー　別名を追加 ／ Add Alias
  - 405　ボタン　…（…） ／ … (…)
  - 408　ボタン　MAC アドレスを手動で入力 ／ Enter MAC Address Manually
  - 414　区画　DNS の別名 ／ DNS Aliases
  - 416　文　このネットワークの DNS（DHCP サーバーのアドレス）に聞いた VM や機器に、その MAC アドレスがいま借りているアドレスを答えます。借りていないときはアドレスなしと答え、ほかのサーバーに聞き直させる答えは返しません。「.hanalima」を付けた名前でも引けます。別名だけの変更は、ヘルパーを止めずに反映します。 ／ VMs and devices that ask this network’s DNS (the DHCP server’s address) get the address the MAC address currently leases. While it leases none, the answer has no address, never one that sends the client on to another server. The names also resolve with “.hanalima” appended. Changes to the aliases alone take effect without stopping the helper.
- 424　文字列　リースなし ／ No lease
- `addressSection`
  - 430　区画　アドレス ／ Address
  - 431　文字列　DHCP サーバーのアドレス ／ DHCP Server Address
  - 431　文字列　ゲートウェイ（ホスト側） ／ Gateway (Host Side)
  - 433　選択　プレフィックス長 ／ Prefix Length
  - 435　文　/…（…） ／ /… (…)
  - 439　文　ほかの VM の経路になる VM のアドレス ／ Address of the VM that routes for the others
  - 439　入力欄　ルーター（任意） ／ Router (optional)
  - 443　項目　DHCP で配る範囲 ／ DHCP Range
  - 445　入力欄　開始 ／ Start
  - 447　入力欄　終了 ／ End
  - 452　文　固定 IP（DHCP 予約）のない VM に配る範囲です。両方とも空欄ならサブネット全体から配ります。固定 IP は範囲の外にも指定できます。 ／ Addresses for VMs without a fixed IP (DHCP reservation). Leave both blank to use the whole subnet. Fixed IPs can lie outside the range.
  - 457　項目　サブネット ／ Subnet
  - 458　項目　DHCP
  - 461　文字列　範囲の中から VM に自動で割り当てます。DNS はこのサーバー（VM の名前と DNS の別名だけに答えます）。経路は配りません。 ／ Assigns VMs addresses from the range. DNS is this server (answers VM names and DNS aliases only). No route is handed out.
  - 462　文字列　範囲の中から VM に自動で割り当てます。既定の経路としてルーターを、DNS としてこのサーバーとルーターを配ります。 ／ Assigns VMs addresses from the range. Hands out the router as the default route, and this server and the router as DNS.
  - 465　文字列　このアドレス以外を VM に自動で割り当てます。DNS はこのサーバー（VM の名前と DNS の別名だけに答えます）。経路は配りません。 ／ Addresses other than this one are handed out to VMs automatically. This server is the DNS (it answers only the VMs’ names and the DNS aliases). No route is handed out.
  - 466　文字列　このアドレスとルーター以外を VM に自動で割り当てます。既定の経路としてルーターを、DNS としてこのサーバーとルーターを配ります。 ／ Addresses other than this one and the router are handed out to VMs automatically. The router is handed out as the default route, and this server and the router as the DNS servers.
  - 468　文　ゲートウェイ以外のアドレスを VM に自動で割り当てます ／ Assigns the other addresses to VMs automatically
- `body`
  - 482　文　dev
  - 482　入力欄　名前 ／ Name
  - 485　文　名前は VM の設定から参照されるため変更できません。 ／ The name can't be changed because VM settings refer to it.
  - 488　選択　種類 ／ Type
  - 489　選択　NAT（外部に接続できる） ／ NAT (can reach the outside)
  - 490　文　ホストオンリー（ホストと VM のみ） ／ Host-only (host and VMs only)
  - 491　文　ブリッジ（LAN に直接接続） ／ Bridged (directly on the LAN)
  - 492　文　ゲスト専用（VM 同士のみ・Mac は参加しない） ／ Guest-Only (VMs only; the Mac is not on it)
  - 493　文　ゲスト専用・L2（DHCP と DNS を配らない） ／ Guest-Only L2 (no DHCP or DNS)
  - 496　文　ゲスト専用と同じく、HanaLima のヘルパーが VM のあいだでフレームを中継しますが、DHCP にも DNS にも答えません。アドレスは、このネットワークにつないだ VM の DHCP サーバーか、VM に渡した USB の Ethernet アダプターの先の実機（ルーターなど）が配ります。ゲストで手で設定してもかまいません。パケットの記録と障害はゲスト専用と同じく使えます。 ／ Like Guest-Only, HanaLima's helper relays frames between the VMs, but it answers neither DHCP nor DNS. Addresses come from a DHCP server on a VM attached to this network, or from a device (a router, say) behind a USB Ethernet adapter passed to a VM. Setting them by hand in the guests works too. Packet capture and faults work as on Guest-Only.
  - 499　文　vmnet を使わず、HanaLima のヘルパーが VM のあいだでフレームを中継します。Mac にはインターフェースが生えず、DHCP は経路を配りません（下の「ルーター」に VM を指定したときだけ、その VM を経路にします）。VM から外に出る経路は、この NIC にはありません（Lima の標準の NIC 0 は別。VM を丸ごと切り離すなら、HanaLima のドライバーの隔離プロファイルと組み合わせます）。 ／ No vmnet: HanaLima's helper relays frames between the VMs itself. The Mac gets no interface, and the DHCP hands out no route (unless “Router” below names a VM, which then becomes the route). This NIC leads nowhere outside (Lima's standard NIC 0 is separate; to cut a VM off entirely, combine this with the isolation profile of HanaLima's driver).
  - 502　文　任意 ／ Optional
  - 502　入力欄　説明 ／ Description
  - 522　文　保存できませんでした（変更前の設定に戻しました）: … ／ Couldn't save, so the previous settings were restored: …
  - 532　ラベル　DNS の別名だけを変えたので、ヘルパーを止めずに読み直させます。仮想マシンの再起動は要りません。 ／ Only the DNS aliases changed, so the helper reloads them while it keeps running. The virtual machines don’t need restarting.
  - 542　ラベル　保存するとネットワークが作り直されます。実行中の仮想マシン（…）は、再起動するまでこのネットワークで通信できなくなります。保存したあと、再起動を案内します。 ／ Saving recreates the network. Running virtual machines (…) can't use it until they restart; HanaLima will offer the restart after you save.
  - 548　ラベル　このネットワークを使う仮想マシン（…）は、次の起動から新しい設定を使います。 ／ Virtual machines on this network (…) use the new settings from their next start.
  - 560　文　ネットワークを作り直しています… ／ Recreating the network…
  - 563　ボタン　キャンセル ／ Cancel
  - 565　文字列　作成 ／ Create
  - 565　文字列　保存 ／ Save
- 597　文字列　…（現在は見つかりません） ／ … (not found now)
- `bridgeSection`
  - 604　選択　接続先 ／ Interface
  - 606　文字列　…（…） ／ … (…)
  - 609　項目　IP アドレス ／ IP Address
  - 609　文　LAN の DHCP サーバーから取得します ／ From the LAN's DHCP server
  - 611　区画　ブリッジ ／ Bridge
  - 613　文　VM は Mac と同じ LAN に、別の機器として参加します。固定 IP は LAN のルーターか VM の中で設定してください。 ／ The VM joins the same LAN as your Mac, as a separate device. Set fixed IPs on your router or inside the VM.

## NetworkMapView（Sources/HanaLima/Views/NetworkMapView.swift:8）
中: MapCheckSheet、MapInspector、MapRowView ／ 元: NetworkListView

- `body`
  - 25　文　仮想マシンはまだありません。 ／ No virtual machines yet.
  - 50　ラベル　疎通を確かめる ／ Check Traffic
  - 52　ヘルプ　実行中の仮想マシンの中から ping して、つながりを確かめる ／ Ping from inside the running virtual machines to check the connections
- `busHeaders`
  - 91　ラベル　記録中 ／ Recording
  - 94　ラベル　ミラー中 ／ Mirroring
  - 97　ラベル　障害 … ／ Faults …
  - 101　ボタン　このネットワークを確かめる… ／ Check This Network…
- `footer`
  - 119　文字列　確かめています: …（…/…） ／ Checking … (…/…)
  - 119　文字列　確かめています ／ Checking
  - 122　ボタン　中止 ／ Cancel
  - 124　文　縦の線がネットワークで、点のある所でつながっています。点の印は、ゲストの中から ping した結果です（届いた・確かめられず）。確かめられなくても、届かないとは限りません。 ／ Vertical lines are networks; a dot is a connection. Marks on dots are pings from inside the guests (reached or unconfirmed). Unconfirmed doesn’t mean unreachable.
- 144　文字列　届いた …・確かめられず … ／ Reached … · unconfirmed …

## MapText（Sources/HanaLima/Views/NetworkMapView.swift:458）

- 461　文字列　NAT
- 462　文字列　ホストオンリー ／ Host-only
- 463　文字列　ブリッジ … ／ Bridge …
- 464　文字列　ゲスト専用 ／ Guest-only
- 465　文字列　ゲスト専用（L2） ／ Guest-only (L2)
- 467　文字列　削除したネットワーク ／ Deleted network
- 468　文字列　ソケット ／ Socket
- 474　文字列　Mac 経由で外へ ／ Out through the Mac
- 475　文字列　外へは出ない ／ No way out
- 476　文字列　LAN そのもの ／ The LAN itself
- 478　文字列　ルーター … 経由 ／ Through router …
- 479　文字列　ルーター …（VM なし） ／ Router … (no VM)
- 480　文字列　外へは出ない ／ No way out
- 481　文字列　つないだ VM や機器による ／ Depends on the VMs and devices on it
- 484　文字列　外へは出ない ／ No way out
- 485　文字列　LAN そのもの ／ The LAN itself
- 486　文字列　Mac 経由で外へ ／ Out through the Mac
- 494　文字列　… 固定 ／ … fixed
- 499　文字列　NIC 0 から ／ From NIC 0
- 500　文字列　vzNAT から ／ From vzNAT
- 504　文字列　Mac（…）へ ／ To the Mac (…)
- 505　文字列　ルーター（…）へ ／ To the router (…)
- 506　文字列　…（…）へ ／ To … (…)
- 507　文字列　外（…）へ ／ To the outside (…)
- 514　文字列　LAN の DHCP が配る（HanaLima からは見えない） ／ From the LAN’s DHCP (not visible to HanaLima)
- 515　文字列　セグメントの DHCP か手で設定（HanaLima からは見えない） ／ From the segment’s DHCP or set by hand (not visible to HanaLima)
- 518　文字列　不明 ／ Unknown
- 518　文字列　停止中 ／ Stopping
- 523　文字列　ホスト ／ Host
- 525　文字列　ドライバー ／ Driver
- 526　文字列　ルーター ／ Router

## FaultText（Sources/HanaLima/Views/NetworkMapView.swift:982）

- 984　文字列　遮断 ／ Block
- 989　文字列　遅延 … ms ／ delay … ms
- 990　文字列　損失 … % ／ loss … %
- 991　文字列　・ ／  · 
- 996　文字列　残り …:… ／ …:… left
- 1000　文字列　… 秒 ／ … s
- 1000　文字列　… 分 ／ … min

## ObservationText（Sources/HanaLima/Views/NetworkMapView.swift:1034）

- 1036　文字列　… フレーム・… ／ … frames · …
- 1043　文字列　接続 … ／ Connection …
- 1057　文字列　止めた ／ stopped
- 1058　文字列　大きさの上限 ／ size limit
- 1059　文字列　時間の上限 ／ time limit
- 1060　文字列　ヘルパーが終了した ／ helper exited

## MapRowView（Sources/HanaLima/Views/NetworkMapView.swift:181）
中: CheckMark ／ 元: NetworkMapView

- `body`
  - 220　文字列　障害 ／ Faults
  - 245　ボタン　この VM を確かめる… ／ Check This VM…
- `box`
  - 266　文字列　この Mac ／ This Mac
- `badges`
  - 279　文字列　NIC 0 → 外 ／ NIC 0 → out
  - 280　文字列　vzNAT → 外 ／ vzNAT → out
  - 281　文字列　NIC 0 なし ／ No NIC 0

## CheckMark（Sources/HanaLima/Views/NetworkMapView.swift:532）
元: MapRowView

- `body`
  - 545　文字列　届いた ／ Reached
  - 547　文字列　確かめられず ／ Unconfirmed
  - 549　文　…/…
  - 551　文字列　… 個中 … 個の NIC で届いた ／ Reached from … of … NICs
- `mark`
  - 560　文字列　…（古い） ／ … (stale)

## MapInspector（Sources/HanaLima/Views/NetworkMapView.swift:309）
中: FaultControl、PortCountersView、SegmentObservationView ／ 元: NetworkMapView

- `rowDetails`
  - 332　文字列　この Mac ／ This Mac
  - 335　項目　名前 ／ Name
  - 336　文　NIC 0（Lima のユーザーモード）: Mac の 127.0.0.1、LAN、インターネットに届きます。 ／ NIC 0 (Lima’s user-mode network) reaches the Mac’s 127.0.0.1, the LAN and the internet.
  - 337　文　NIC 0 なし（隔離）。 ／ No NIC 0 (isolated).
  - 338　文　vzNAT: Mac 経由でインターネットへ。 ／ vzNAT: to the internet through the Mac.
  - 342　文字列　… に確かめた結果（そのあと構成か状態が変わったので古い） ／ Checked at … (stale: the setup or state changed since)
  - 343　文字列　… に確かめた結果 ／ Checked at …
  - 356　項目　MAC
  - 357　項目　IP
  - 360　項目　DNS の名前 ／ DNS Name
  - 362　文　このネットワークのルーターです。 ／ This VM is the network’s router.
  - 365　文　NIC（…） ／ NICs (…)
  - 370　項目　MAC
  - 372　項目　IP
  - 386　項目　同じネットワーク ／ Same Network
  - 389　文　HanaLima や Lima のネットワークにはつながっていません。 ／ Not on any HanaLima or Lima network.
- 398　文字列　…（ゲストの答え） ／ … (reported by the guest)
- `checkResults`
  - 417　項目　ゲストのアドレス ／ Guest’s Address
  - 423　文字列　届いた ／ Reached
  - 423　文字列　確かめられず ／ Unconfirmed
  - 430　文　… に確かめた ／ Checked at …
- `busDetails`
  - 440　項目　種類 ／ Type
  - 441　項目　外へ ／ Way Out
  - 442　項目　サブネット ／ Subnet
  - 444　項目　DHCP・DNS ／ DHCP and DNS
  - 445　項目　Mac のアドレス ／ Mac’s Address
  - 447　項目　ルーター ／ Router
  - 447　文字列　…（…） ／ … (…)
  - 448　文字列　参加している ／ On it
  - 448　文字列　参加していない ／ Not on it
  - 448　項目　Mac
  - 450　項目　仮想マシン ／ Virtual Machines

## SegmentObservationView（Sources/HanaLima/Views/NetworkMapView.swift:630）
中: DHCPHistoryView、PortCountersView、SegmentFaultsView、SegmentMirrorView ／ 元: MapInspector

- `body`
  - 638　文　ネットワークの側から見た流れ ／ Traffic as the Network Sees It
  - 641　文　ヘルパーから新しい数が届いていません（止まったか、応えていません）。 ／ No new counts from the helper (it stopped or isn’t responding).
  - 642　項目　netd の応答 ／ Answered by netd
  - 643　項目　全員へ送った ／ Sent to all
  - 644　項目　届け先なし ／ Nobody to deliver to
  - 651　文　つながっている仮想マシンはありません。 ／ No virtual machine is connected.
  - 654　開閉　切断した接続（…） ／ Disconnected (…)
  - 669　文　DHCP のやり取りの記録には、ヘルパーの新しいバージョンが要ります。つながっている仮想マシンをすべて止めると入れ替わります。 ／ Recording DHCP exchanges needs a newer helper. It is replaced once every virtual machine on the network is stopped.
  - 682　文　このネットワークのヘルパーは古いバージョンで、数を出せません。つながっている仮想マシンをすべて止めると、新しいバージョンに入れ替わります。 ／ This network’s helper is an older build and has no counters. It is replaced once all virtual machines on the network stop.
  - 685　文　ヘルパーは動いていません。仮想マシンがつながると数え始めます。 ／ The helper isn’t running. It starts counting when a virtual machine connects.
- `capture`
  - 696　ボタン　Wireshark への表示を止める ／ Stop Showing in Wireshark
  - 699　ラベル　パケットを記録中 ／ Recording packets
  - 700　文　… フレーム・…・記録から落とした … ／ … frames · … · … not recorded
  - 703　ボタン　記録を止める ／ Stop Recording
  - 705　ボタン　Wireshark への表示を止める ／ Stop Showing in Wireshark
  - 707　ボタン　Wireshark で見る ／ View in Wireshark
  - 712　文　Wireshark でその場で見るには、Wireshark.app が要ります。 ／ Viewing it live needs Wireshark.app.
  - 715　文　記録の最初から、Wireshark に流します。 ／ Streams the capture into Wireshark from its start.
  - 720　文　パケットの記録には、ヘルパーの新しいバージョンが要ります。つながっている仮想マシンをすべて止めると入れ替わります。 ／ Recording packets needs a newer helper. It is replaced once all virtual machines on the network stop.
  - 723　ボタン　パケットを記録… ／ Record Packets…
  - 724　確認　ネットワーク「…」のパケットを記録しますか？ ／ Record packets on “…”?
  - 725　ボタン　記録を始める ／ Start Recording
  - 727　文　このネットワークを流れるすべてのフレームを、中身ごと pcap のファイルに残します。パスワードなどが含まれることがあります。64 MiB か 5 分で止まります。ファイルは ~/Library/Application Support/HanaLima/Captures に、あなただけが読める形で置きます。 ／ Every frame on this network is saved, contents included, to a pcap file; it may contain passwords and the like. Recording stops at 64 MiB or after 5 minutes. The file goes to ~/Library/Application Support/HanaLima/Captures, readable only by you.
  - 730　文　前の記録: … フレーム・…（…） ／ Last recording: … frames · … (…)
  - 733　ボタン　開く ／ Open
  - 734　ボタン　Finder で表示 ／ Show in Finder

## SegmentMirrorView（Sources/HanaLima/Views/NetworkMapView.swift:744）
元: SegmentObservationView

- `body`
  - 756　ラベル　ミラー中: … ／ Mirroring to …
  - 757　文　このネットワークのすべてのフレームの写しを、この NIC へ送っています。この NIC から送ったフレームは、どこにも届きません。 ／ A copy of every frame on this network goes to this NIC. Frames this NIC sends go nowhere.
  - 759　ボタン　ミラーを止める ／ Stop Mirror
  - 762　メニュー　ミラーを始める… ／ Start Mirror…
  - 771　確認　「…」をミラーにしますか？ ／ Make “…” the mirror?
  - 773　ボタン　ミラーを始める ／ Start Mirror
  - 777　文　このネットワークを流れるすべてのフレームの写しを、中身ごとこの NIC に送ります。パスワードなどが含まれることがあります。ミラーのあいだ、この NIC は受け取るだけになり、送ったフレームはどこにも届きません。管理には別の NIC を使い、ゲストではパケットを取り込む道具を無差別モードで動かしてください。 ／ A copy of every frame on this network, contents included, goes to this NIC. It may contain passwords and other secrets. While it is the mirror, this NIC only receives; frames it sends go nowhere. Use another NIC to manage the guest, and run the capture tool in the guest in promiscuous mode.
  - 779　文　1 台の仮想マシンの NIC に、このネットワークのすべてのフレームの写しを送ります。その仮想マシンの中の Wireshark などで、流れをその場で解析できます。 ／ Sends a copy of every frame on this network to one virtual machine’s NIC, so Wireshark or a similar tool in that virtual machine can analyze the traffic as it happens.
- 785　文字列　接続 … ／ Connection …
- 794　文字列　接続 …（仮想マシンを確かめられません…） ／ Connection … (virtual machine not verified…)
- 797　文字列　…（接続 …） ／ … (connection …)

## DHCPHistoryView（Sources/HanaLima/Views/NetworkMapView.swift:851）
元: SegmentObservationView

- `body`
  - 857　開閉　DHCP のやり取り（…） ／ DHCP Exchanges (…)
  - 859　文　netd が作った応答です。相手に届いたことまでは示しません。端末ごとに最近の … 件を、… 台まで残します。 ／ These are the replies netd built; they don’t show that a reply arrived. The last … exchanges are kept for each of up to … devices.
  - 862　文　ヘルパーが起動してから、まだやり取りはありません。 ／ No exchanges since the helper started.
- 884　文字列　（応答なし） ／ (no reply)

## SegmentFaultsView（Sources/HanaLima/Views/NetworkMapView.swift:889）
中: FaultLine、FaultSheet ／ 元: SegmentObservationView

- `body`
  - 898　文　障害 ／ Faults
  - 900　文　障害を入れるには、ヘルパーの新しいバージョンが要ります。つながっている仮想マシンをすべて止めると入れ替わります。 ／ Faults need a newer version of the helper. It is replaced when every connected virtual machine stops.
  - 907　ボタン　すべて外す ／ Remove All
  - 909　ボタン　セグメント全体に障害を入れる… ／ Add a Fault to the Whole Segment…
  - 911　文　仮想マシンひとつに入れるときは、その仮想マシンを選びます。 ／ To add one to a single virtual machine, select that virtual machine.
- 917　文字列　セグメント全体 ／ Whole segment

## FaultLine（Sources/HanaLima/Views/NetworkMapView.swift:802）
元: FaultControl、SegmentFaultsView

- `body`
  - 817　文字列　ヘルパーから更新が届かず、確かめられません ／ No updates from the helper; can’t confirm
  - 823　ボタン　外す ／ Remove

## FaultSheet（Sources/HanaLima/Views/NetworkMapView.swift:923）
元: FaultControl、SegmentFaultsView

- `body`
  - 943　文字列　ネットワーク「…」全体に障害を入れる ／ Add a Fault to the Whole Network “…”
  - 944　文字列　「…」の NIC（…）に障害を入れる ／ Add a Fault to the NIC of “…” (…)
  - 946　選択　種類 ／ Type
  - 947　選択　遅延と損失 ／ Delay and Loss
  - 953　入力欄　遅延（ミリ秒、0〜5000） ／ Delay (ms, 0–5000)
  - 954　入力欄　損失（パーセント、0〜100） ／ Loss (percent, 0–100)
  - 956　選択　期限 ／ Duration
  - 963　ボタン　キャンセル ／ Cancel
  - 964　ボタン　障害を入れる ／ Add Fault
- 974　文字列　すべての仮想マシンの通信を、両方向とも止めます。拒否の応答は返さず、黙って捨てます。 ／ Stops all traffic of every virtual machine, in both directions. Frames are dropped silently, with no rejection sent back.
- 975　文字列　「…」の通信を、両方向とも止めます。拒否の応答は返さず、黙って捨てます。 ／ Stops all traffic of “…”, in both directions. Frames are dropped silently, with no rejection sent back.
- 976　文字列　すべての仮想マシンへ届くフレームにかかります。行きも帰りも遅れるので、ping の往復は遅延の 2 倍延びます。 ／ Applies to frames delivered to every virtual machine. Both ways are delayed, so a ping round trip grows by twice the delay.
- 977　文字列　「…」へ届くフレームにかかります（ping の往復は遅延の分だけ延びます）。 ／ Applies to frames delivered to “…” (a ping round trip grows by the delay).
- 978　文字列　netd の DHCP・ARP・DNS の応答も対象です。遮断でもゲストのリンクは上がったままです。期限が来ると外れ、アプリを終了しても期限までは続きます。パケットの記録には障害の前のフレームが残るので、落としたフレームも記録にあり、遅延は時刻に出ません。 ／ netd's own DHCP, ARP and DNS replies are affected too. While blocked, the guest's link stays up. The fault ends at its deadline and lasts until then even if you quit the app. Packet captures record frames before the fault, so dropped frames still appear and the delay doesn't show in their times.

## PortCountersView（Sources/HanaLima/Views/NetworkMapView.swift:1005）
元: MapInspector、SegmentObservationView

- `body`
  - 1011　文　切断した接続 ／ Disconnected
  - 1012　文　古い数（ヘルパーから更新が届いていません） ／ Old counts (no update from the helper)
  - 1015　文字列　ゲストから ／ From guest
  - 1016　文字列　ゲストへ ／ To guest
  - 1017　文　落とした（キューが満杯）… ／ Dropped (queue full) …
  - 1018　文　落とした（切断）… ／ Dropped (disconnecting) …
  - 1019　文　壊れたフレーム … ／ Malformed frames …
  - 1020　文　落とした（損失）… ／ Dropped (loss) …
  - 1021　文　落とした（障害の遮断）… ／ Dropped (blocked by a fault) …
  - 1022　文　落とした（遅延の列があふれた）… ／ Dropped (delay line full) …
  - 1023　文　遅延の列 … フレーム・… ／ Delay line … frames, …
- `line`
  - 1029　文字列　（毎秒 … フレーム・…） ／  (… frames · … per second)
  - 1030　文　… … フレーム・…… ／ … … frames · ……

## FaultControl（Sources/HanaLima/Views/NetworkMapView.swift:829）
中: FaultLine、FaultSheet ／ 元: MapInspector

- `body`
  - 840　文字列　セグメント全体 ／ Whole segment
  - 842　ボタン　障害を入れる… ／ Add a Fault…

## MapCheckSheet（Sources/HanaLima/Views/NetworkMapView.swift:565）
元: NetworkMapView

- `body`
  - 577　文　実行中の仮想マシンの中から、NIC ごとに ping します（Mac のアドレス、ルーター、同じネットワークの仮想マシン 1 台）。1 台ずつ順に実行し、その間はその仮想マシンの起動・停止はできません。届かなかった ping は「確かめられず」で、届かないことの証明ではありません。 ／ Pings from inside each running virtual machine, per NIC: the Mac’s address, the router, and one other virtual machine on the network. They run one at a time, and a virtual machine can’t be started or stopped while it runs. A ping without a reply is shown as unconfirmed; it doesn’t prove the address unreachable.
  - 580　区画　対象 ／ Virtual Machines
  - 581　文　確かめられる仮想マシンがありません。 ／ No virtual machine can be checked now.
  - 584　文字列　飛ばす（…） ／ Skipped (…)
  - 589　文　例: 1.1.1.1 ／ 1.1.1.1
  - 589　入力欄　外の IPv4 アドレス（任意） ／ Outside IPv4 Address (Optional)
  - 592　文　入れたときだけ、NIC 0・vzNAT とルーターの後ろから、このアドレスに ping します。HanaLima が外の宛先を決めることはしません。 ／ Only when you enter one, VMs ping it through NIC 0, vzNAT and from behind a router. HanaLima doesn’t pick an outside address itself.
  - 601　ボタン　キャンセル ／ Cancel
  - 602　ボタン　確かめる ／ Check
- 617　文字列　疎通を確かめる ／ Check Traffic
- 618　文字列　「…」の疎通を確かめる ／ Check Traffic of “…”
- 619　文字列　ネットワーク「…」の疎通を確かめる ／ Check Traffic on “…”
- 625　文字列　IPv4 アドレスを数字で入れてください（名前は使えません）。 ／ Enter a numeric IPv4 address (names don’t work here).

## WirelessListSection（Sources/HanaLima/Wireless/WirelessListSection.swift:7）
中: StatusDot、WirelessWindowButton ／ 元: NetworkListView

- `body`
  - 22　ラベル　定義を読み取れません（…） ／ Can’t read the definition (…)
  - 24　ボタン　削除… ／ Delete…
  - 27　ボタン　無線 LAN を作成… ／ New Wi-Fi Network…
  - 30　区画　無線 LAN（模擬） ／ Wi-Fi (Simulated)
  - 32　文　仮想マシンに模擬の無線の NIC を付け、電波の弱さを変えて試せます。Mac や実物の無線 LAN にはつながりません。HanaLima のドライバーの Linux の仮想マシンで、「設定 → 無線 LAN」から接続します。 ／ Gives VMs a simulated wireless NIC, with a signal that you can weaken. It isn’t connected to the Mac or to real Wi-Fi. Connect a Linux VM that uses HanaLima’s driver in its Settings → Wi-Fi.
  - 35　文字列　無線 LAN を作成 ／ New Wi-Fi Network
  - 35　文字列　無線 LAN の名前を変更 ／ Rename Wi-Fi Network
  - 36　入力欄　名前 ／ Name
  - 37　ボタン　キャンセル ／ Cancel
  - 38　文字列　作成 ／ Create
  - 38　文字列　変更 ／ Change
  - 41　文　HanaLima の中で見分けるための名前です。SSID は、アクセスポイントにする仮想マシンの中で決めます。 ／ This name is only for telling networks apart in HanaLima. The SSID is set inside the VM that acts as the access point.
  - 43　確認　無線 LAN「…」を削除しますか？ ／ Delete the Wi-Fi network “…”?
  - 45　ボタン　削除 ／ Delete
  - 47　文　保存した減衰の値と、シナリオの記録も削除されます。この操作は取り消せません。 ／ The saved losses and the records of scenarios are deleted too. This can’t be undone.
- `row`
  - 71　文　アクセスポイント ／ Access point
  - 79　メニュー　その他の操作 ／ More Actions
  - 84　ヘルプ　その他の操作 ／ More Actions
- `menu`
  - 92　ボタン　電波を調整… ／ Adjust Signal…
  - 93　ボタン　名前を変更… ／ Rename…
  - 94　ボタン　ログを表示 ／ Show Log
  - 96　ボタン　削除… ／ Delete…
- 108　文字列　無線 LAN を作成できませんでした ／ Couldn’t Create the Wi-Fi Network
- 110　文字列　無線 LAN の名前を変更できませんでした ／ Couldn’t Rename the Wi-Fi Network

## RenameInstanceSheet（Sources/HanaLima/Views/RenameInstanceSheet.swift:5）
元: ContentView

- `body`
  - 15　文　「…」の名前を変更 ／ Rename “…”
  - 16　入力欄　新しい名前 ／ New Name
  - 21　区画　名前の変更で変わること ／ What Renaming Changes
  - 22　ラベル　ホスト名は、次の起動で lima-… になります。ゲスト専用ネットワークの DNS、Ansible、スクリプトの中で古い名前を使っていれば、書き換えてください。 ／ The host name becomes lima-… at the next start. If the old name is used in guest-only network DNS, Ansible or scripts, update it there.
  - 24　ラベル　MAC アドレスを指定していない NIC には、今の MAC アドレスを書き込みます。固定 IP（DHCP の予約）はそのまま使えます。 ／ NICs without a set MAC address get their current one written in, so fixed IPs (DHCP reservations) keep working.
  - 26　ラベル　スナップショット、グループ、メモ、ログイン時の自動起動は引き継ぎます。 ／ Snapshots, the group, the note and start at login are kept.
  - 35　ボタン　キャンセル ／ Cancel
  - 37　ボタン　名前を変更 ／ Rename

## SidebarView（Sources/HanaLima/Views/SidebarView.swift:5）
中: SidebarOutline ／ 元: ContentView

- `body`
  - 15　ボタン　新規仮想マシン… ／ New VM…
  - 16　ボタン　新規グループ ／ New Group
  - 18　ラベル　新規仮想マシン ／ New VM
  - 24　ヘルプ　新規仮想マシン (⇧⌘N) ／ New VM (⇧⌘N)
  - 27　文　Lima …

## SidebarOutline（Sources/HanaLima/Views/SidebarView.swift:40）
中: Coordinator、CountRow、GroupCount、SidebarNode、SidebarOutlineView、VMSidebarRow ／ 元: SidebarView

- 83　文字列　サイドバー ／ Sidebar

## VMSidebarRow（Sources/HanaLima/Views/SidebarView.swift）
中: GroupMoveMenu、InstanceActionsMenu、SidebarRow ／ 元: Coordinator、SidebarOutline


## GroupMoveMenu（Sources/HanaLima/Views/SidebarView.swift:517）
元: VMSidebarRow

- `body`
  - 523　メニュー　グループへ移動 ／ Move to Group
  - 529　ボタン　新規グループ… ／ New Group…
  - 532　ボタン　グループから外す ／ Remove from Group

## SidebarRow（Sources/HanaLima/Views/SidebarView.swift:572）
中: StatusDot ／ 元: VMSidebarRow

- `body`
  - 592　ヘルプ　ディスクの障害を予約中です。 ／ A disk fault is armed.
  - 596　ヘルプ　ディスクの障害が発動中です。 ／ A disk fault is active.
- 611　文字列　… · ダウンロード …% ／ … · Downloading …%
- 615　文字列　作成中… ／ Creating…
- 618　文字列　インストール待ち ／ Install pending
- 620　文字列　ディスクを共有 ／ Shares a disk
- 622　文字列　ディスクが見つからない ／ Disk Not Found
- 624　文字列　ディスクが違う ／ Wrong disk
- 626　文字列　NIC の接続先なし ／ NIC Has No Network
- 628　文字列　再起動が必要 ／ Needs Restart
- 630　文字列　使い捨て ／ Disposable

## Coordinator（Sources/HanaLima/Views/SidebarView.swift:100）
中: CountRow、GroupCount、SidebarNode、VMSidebarRow ／ 元: SidebarOutline

- 118　文字列　仮想マシン ／ Virtual Machines
- 119　文字列　ストレージ ／ Storage
- 120　文字列　ネットワーク ／ Networks
- 121　文字列　周辺機器 ／ Devices
- 233　文　ディスク ／ Disk
- 235　ラベル　使用量 ／ Usage
- 237　文　仮想ネットワーク ／ Virtual Networks
- 240　ラベル　USB 機器 ／ USB Devices
- 350　メニュー項目　名前を変更 ／ Rename
- 355　メニュー項目　グループを解除 ／ Ungroup
- 369　メニュー項目　新規グループ ／ New Group

## GroupCount（Sources/HanaLima/Views/SidebarView.swift:537）
元: Coordinator、SidebarOutline

- `body`
  - 544　文　…/…
  - 547　ヘルプ　実行中の台数／全体の台数 ／ Running / total

## CountRow（Sources/HanaLima/Views/SidebarView.swift:552）
元: Coordinator、SidebarOutline

- `body`
  - 564　文　…

## StorageView（Sources/HanaLima/Views/StorageView.swift:6）
中: RevealButton、RevealIcon、UsageBadge ／ 元: ContentView

- `body`
  - 21　文字列　容量を計算しています… ／ Calculating sizes…
  - 25　タイトル　使用量 ／ Usage
  - 31　ラベル　再計算 ／ Recalculate
  - 33　ヘルプ　再計算 ／ Recalculate
  - 38　文字列　ダウンロードしたイメージをすべて削除しますか？ ／ Delete all downloaded images?
  - 38　文字列　使われていないイメージを削除しますか？ ／ Delete unused images?
  - 40　ボタン　削除 ／ Delete
  - 46　文　仮想マシンはそのまま使えます。次に仮想マシンを作るときや、containerd などの部品が必要になったときに、ダウンロードし直します。 ／ Your virtual machines keep working. Files are downloaded again the next time you create a virtual machine, or when a component such as containerd is needed.
  - 49　文　どの仮想マシンも使っていないイメージ … 個（…）を削除します。同じテンプレートで仮想マシンを作るときに、ダウンロードし直します。  … ／ Deletes the downloads no virtual machine uses (…, …). They're downloaded again when you create a virtual machine from the same template.  …
- 56　文字列　合計 … ／ … total
- `form`
  - 62　項目　場所 ／ Location
  - 80　文　仮想マシンとディスク ／ Virtual Machines and Disks
  - 87　文字列　仮想マシンのディスクはスパースファイルなので、実際に使っている容量を表示しています。「外部」は、外付けドライブなどへ移したディスクで、Mac の空き容量は使いません。 ／ Virtual machine disks are sparse files, so the sizes shown are the space actually used. “External” disks were moved to another drive and use no space on this Mac.
  - 88　文字列　仮想マシンのディスクはスパースファイルなので、実際に使っている容量を表示しています。一時的な仮想マシンのディスクは、「設定」タブから外付けドライブなどへ移せます。 ／ Virtual machine disks are sparse files, so the sizes shown are the space actually used. Disks of temporary virtual machines can be moved to an external drive in the Settings tab.
  - 90　文　スナップショットは、ディスクと共有している部分も数えています。実際に使っているのは、その後にディスクが変わった分だけです。 ／ Snapshots are counted in full, including what they still share with the disk. They actually take only what has changed on the disk since.
  - 93　文　複製した仮想マシンは、コピー元と共有している部分も、それぞれの使用量に数えています（APFS のクローンの共有分は調べられないため）。実際の合計は、表示より少なくなります。 ／ Each copied virtual machine is counted in full, including what it still shares with its original (the shared part of an APFS clone can’t be measured). The actual total is less than shown.
  - 104　項目　場所 ／ Location
  - 106　文　ダウンロードしたイメージはありません ／ No downloaded images
  - 128　ボタン　使われていないイメージを削除… ／ Delete Unused Images…
  - 130　ボタン　すべて削除… ／ Delete All…
  - 136　文　ダウンロードしたイメージ（キャッシュ） ／ Downloaded Images (Cache)
  - 142　文字列　仮想マシンの作成や起動が終わるまで、キャッシュは削除できません。 ／ The cache can't be deleted while a virtual machine is being created or started.
  - 143　文字列　OS のイメージなどは、最初に使うときにここへダウンロードされ、次からは再利用されます。削除しても仮想マシンには影響しません。 ／ OS images and other files are downloaded here the first time they're needed, then reused. Deleting them doesn't affect your virtual machines.
- 164　文字列　外部 … ／ external …
- 165　文字列　スナップショット … ／ snapshots …
- 166　文字列　 ＋  ／  + 
- `leftoversSection`
  - 177　ボタン　削除… ／ Delete…
  - 187　区画　どの仮想マシンのものでもないデータ ／ Data of No Virtual Machine
  - 189　文　limactl で直接削除した仮想マシンの、スナップショットや外付けドライブ上のディスクです。HanaLima で仮想マシンを削除すると一緒に削除しますが、limactl はこれらを知らないため残ります。 ／ Snapshots and disks on external drives of virtual machines deleted with limactl directly. HanaLima deletes them along with a virtual machine, but limactl doesn’t know about them, so they stay behind.
  - 192　文字列　「…」を削除しますか？ ／ Delete “…”?
  - 194　ボタン　削除 ／ Delete
  - 198　文　…（…）を削除します。この操作は取り消せません。 ／ … (…) will be deleted. You can’t undo this action.
- 203　文字列　不明 ／ Unknown
- 205　文字列　削除した仮想マシン「…」のスナップショット … 個 ／ Snapshots of deleted virtual machine “…” (…)
- 206　文字列　削除した仮想マシン「…」の外付けのディスク ／ Disk on an external drive of deleted virtual machine “…”
- 216　文字列　追加ディスク ／ Additional Disks
- 225　文字列　Lima の設定など ／ Lima Settings and Other

## UsageBadge（Sources/HanaLima/Views/StorageView.swift:231）
元: StorageView

- `body`
  - 237　文　使用中: … ／ In use: …
  - 239　文　未使用 ／ Unused
  - 241　文　Lima の部品 ／ Used by Lima
  - 242　ヘルプ　Lima が仮想マシンの起動時に使うファイルです（containerd の nerdctl など）。 ／ A file Lima uses when starting virtual machines, such as the nerdctl archive for containerd.

## RevealButton（Sources/HanaLima/Views/StorageView.swift:248）
元: StorageView

- `body`
  - 255　ヘルプ　Finder で表示 ／ Show in Finder

## RevealIcon（Sources/HanaLima/Views/StorageView.swift:259）
元: StorageView

- `body`
  - 268　ヘルプ　Finder で表示 ／ Show in Finder

## TransferSheet（Sources/HanaLima/Views/TransferSheet.swift:8）
中: ScriptRunSheet ／ 元: ContentView

- `form`
  - 47　文字列　送るもの ／ Item
  - 47　文字列　ファイルかフォルダを選択 ／ Choose a file or folder
  - 48　入力欄　送り先（ゲスト） ／ Destination (Guest)
  - 51　項目　取り出すファイル（ゲスト） ／ File to Fetch (Guest)
  - 54　文字列　保存先（Mac） ／ Save To (Mac)
  - 54　文字列　フォルダを選択 ／ Choose a folder
  - 56　入力欄　取り出すもの（ゲスト） ／ Item (Guest)
  - 58　文字列　保存先（Mac） ／ Save To (Mac)
  - 58　文字列　フォルダを選択 ／ Choose a folder
  - 60　項目　できあがるパス ／ Result
  - 66　文　AI が「…」からファイルの取り出しを求めています ／ AI Asks to Fetch a File from “…”
  - 68　文字列　「…」へ送る ／ Send to “…”
  - 68　文字列　「…」から取り出す ／ Fetch from “…”
  - 73　文　MCP クライアントからの依頼です。保存先のフォルダを選んで「取り出す」を押すと、このファイルを 1 つ Mac に写します（フォルダは写しません）。保存先のパスは AI に伝えません。 ／ This request comes from an MCP client. Choose a folder and click Fetch to copy this one file to the Mac (folders aren’t copied). The folder’s path isn’t told to the AI.
  - 76　文字列　ゲストのパスは「/」か「~/」で始めます。 ／ Guest paths start with “/” or “~/”.
  - 77　文字列　ファイルかフォルダを 1 つ指定します。ゲストのパスは「/」か「~/」で始めます。 ／ Enter one file or folder. Guest paths start with “/” or “~/”.
  - 94　ボタン　許可しない ／ Don’t Allow
  - 96　ボタン　キャンセル ／ Cancel
  - 100　ボタン　取り出す ／ Fetch
  - 102　文字列　送る ／ Send
  - 102　文字列　取り出す ／ Fetch
  - 122　ボタン　キャンセル ／ Cancel
- `hostRow`
  - 138　ボタン　選択… ／ Choose…
- 170　文字列　名前に「:」を含む場所は使えません（limactl が仮想マシンの名前と読み違えます）。 ／ Paths containing “:” can’t be used (limactl reads them as a VM name).
- 174　文字列　ゲストのパスは「/」か「~/」で始めてください。 ／ Start the guest path with “/” or “~/”.
- 178　文字列　取り出すパスに「*」「?」「[」とバックスラッシュは使えません（scp がゲストで読み替えます）。 ／ The path to fetch can’t contain “*”, “?”, “[” or a backslash (scp reinterprets them in the guest).
- 182　文字列　取り出すファイルかフォルダの名前まで指定してください。 ／ Enter the path down to the file or folder to fetch.
- 186　文字列　送るものが見つかりません。 ／ The item to send wasn’t found.
- 191　文字列　保存先のフォルダが見つかりません。 ／ The destination folder wasn’t found.
- 196　文字列　保存先に「…」がすでにあります。別の保存先を選ぶか、先に移動してください。 ／ “…” already exists at the destination. Choose another destination or move it first.
- 214　文字列　実行中の仮想マシンが書き込める共有フォルダが関わるので、送れません（送っているあいだに、ゲストが別のファイルにすり替えられます）。共有していないフォルダに複製してから送ってください。 ／ This can’t be sent because it involves a shared folder that a running virtual machine can write to (the guest could swap it for another file during the copy). Copy it to a folder that isn’t shared, then send that.
- 215　文字列　実行中の仮想マシンが書き込める共有フォルダには保存できません（ゲストが保存先をすり替えられます）。別の保存先を選んでください。 ／ This can’t be saved in a shared folder that a running virtual machine can write to (the guest could redirect where it is saved). Choose another destination.
- 222　文字列　ゲストを確かめられませんでした: … ／ Couldn’t check the guest: …
- 235　文字列　AI の依頼のファイルを取り出せません ／ Can’t Fetch the File the AI Asked For
- 259　文字列　ゲストにフォルダ「…」がありません。 ／ The guest has no folder “…”.
- 260　文字列　ゲストに「…」がありません。 ／ “…” doesn’t exist in the guest.
- 261　文字列　ゲストの「…」はシンボリックリンクです。リンク先に書き込まないように、別の送り先を選んでください。 ／ “…” in the guest is a symbolic link. Choose another destination so the copy doesn’t write to what it points to.
- 271　文字列　Mac と共有しているフォルダが関わるので、ここでは扱いません。共有フォルダの中身は Finder で直接コピーしてください。 ／ This involves a folder shared with the Mac, so it isn’t handled here. Copy the shared folder’s contents in Finder.
- 285　文字列　開始できませんでした。 ／ Couldn’t start.
- 292　文字列　「…」はゲストにすでにあります。上書きしますか？ ／ “…” already exists in the guest. Overwrite it?
- 294　文字列　シンボリックリンクの先の中身を送ります。送りますか？ ／ Send what the symbolic links point to?
- 298　文字列　上書きして送る ／ Overwrite and Send
- 299　文字列　送る ／ Send
- 305　文字列　同じ名前のファイルは置き換わります。フォルダの場合、送り先にだけあるファイルは残ります。 ／ Files with the same name are replaced. For a folder, files that exist only at the destination are kept.
- 308　文字列　… 個以上 ／ … or more
- 308　文字列　… 個 ／ …
- 309　文字列　送るフォルダにシンボリックリンクが … あります。リンクではなく、リンク先の中身を送ります。 ／ The folder contains … symbolic links. What they point to is sent, not the links themselves.

## USBRoutingView（Sources/HanaLima/Views/USBRoutingView.swift:8）
中: DeviceRow ／ 元: ContentView

- `body`
  - 20　選択　規則の無い機器の受け取り先 ／ Receiving VM for Devices Without a Rule
  - 23　文　なし（保留） ／ None (Hold)
  - 29　文　設定を反映中です。 ／ Applying the settings.
  - 32　文　「…」は前のバージョンの HanaLima のドライバーで動いています。再起動すると、振り分けに従って受け取ります。 ／ “…” runs on a driver from an earlier version of HanaLima. Restart it to receive devices according to the routing.
  - 36　文　「…」のドライバーが応答しません。この仮想マシンの機器は一覧に出ていないことがあります。 ／ The driver of “…” isn’t responding. Its devices may be missing from the list.
  - 40　文　「…」: … ／ “…”: …
  - 45　区画　HanaLima に割り当てられた機器 ／ Devices Assigned to HanaLima
  - 49　文字列　HanaLima のドライバーの仮想マシンを起動し、メニューバーの「仮想マシンアクセサリ」で機器を「HanaLima で使用」にすると、ここに出ます。 ／ Start a VM that uses HanaLima’s driver, then choose “Use with HanaLima” for a device in Virtual Machine Accessories in the menu bar. The device appears here.
  - 50　文字列　メニューバーの「仮想マシンアクセサリ」で「HanaLima で使用」にした機器が、ここに出ます。 ／ Devices set to “Use with HanaLima” in Virtual Machine Accessories in the menu bar appear here.
  - 61　区画　いまつながっていない機器の規則 ／ Rules for Devices Not Connected
  - 71　ボタン　削除 ／ Delete
  - 79　文　受け取れるのは、HanaLima のドライバーの仮想マシンが動いている間に、メニューバーの「仮想マシンアクセサリ」で「HanaLima で使用」にした機器です（ターミナルやログイン時の自動起動で起動した仮想マシンでは「不明なアプリケーション」と出ます）。受け取り先が止まっている機器は、ほかの仮想マシンには回さずに保留します。保留中の機器も Mac からは使えません。Mac で使うときは、メニューバーで「“このMac” で使用」にしてください。使用中のストレージの受け取り先を変えるときは、先に元の仮想マシンの中でアンマウントしてください。最初の 1 回は、リムーバブルボリュームへのアクセスの許可を求められます。 ／ VMs on HanaLima’s driver receive the devices set to “Use with HanaLima” in Virtual Machine Accessories in the menu bar while one of those VMs runs (for a VM started from Terminal or at login, the menu shows “Unknown Application” instead). A device whose receiving VM is stopped is held, not given to another VM, and the Mac can’t use it meanwhile; to use it on the Mac, choose “Use with This Mac”. Before changing the receiving VM of storage in use, unmount it in the VM that has it. The first time, macOS asks for access to removable volumes.
  - 84　タイトル　USB 機器 ／ USB Devices
  - 85　アラート　使用中の機器を外しますか？ ／ Detach Devices in Use?
  - 88　ボタン　外して変更 ／ Detach and Change
  - 89　ボタン　キャンセル ／ Cancel
  - 91　文　この変更で、… が仮想マシンから外れます。ストレージなら、先に仮想マシンの中でアンマウントしてください。 ／ This change detaches … from the VM. If it is storage, unmount it in the VM first.
- `destinationOptions`
  - 108　文　見つからない仮想マシン（選び直してください） ／ VM not found (choose again)
- 115　文字列　… シリアル番号 …… ／ …, serial number ……
- 116　文字列　… ポート … ／ …, port …
- 123　文字列　ポート … ／ Port …
- 124　文字列　シリアル番号 …… ／ serial ……

## DeviceRow（Sources/HanaLima/Views/USBRoutingView.swift:128）
元: USBRoutingView

- `body`
  - 147　選択　受け取り先 ／ Receiving VM
  - 150　文　規則の無い機器の受け取り先に従う ／ Same as Devices Without a Rule
  - 153　文　見つからない仮想マシン（選び直してください） ／ VM not found (choose again)
  - 158　文　この機器は見分けられないので、規則を作れません。挿し直すと読み直します。 ／ This device can’t be identified, so no rule can be made for it. Unplug it and plug it in again to read it again.
  - 161　選択　見分け方 ／ Identify By
  - 164　文　シリアル番号（……） ／ Serial Number (……)
  - 165　文　挿したポート ／ Port
- 179　文字列　ポート … ／ Port …
- 195　文字列　… で使用中 ／ In use by …
- 196　文字列　… に接続中 ／ Attaching to …
- 197　文字列　… から取り外し中 ／ Detaching from …
- 198　文字列　… への接続を待っています ／ Waiting to attach to …
- 202　文字列　保留中（規則の無い機器の受け取り先が「なし」） ／ Held (devices without a rule go to “None”)
- 203　文字列　保留中（同じ規則に当たる機器がほかにもあります。見分け方を「挿したポート」にしてください） ／ Held (another device matches the same rule; identify them by “Port”)
- 204　文字列　保留中（機器の識別情報を読めません） ／ Held (the device’s identity can’t be read)
- 208　文字列　保留中（受け取り先の仮想マシンが見つかりません） ／ Held (the receiving VM can’t be found)
- 209　文字列　保留中（… の起動待ち） ／ Held (waiting for … to start)
- 214　文字列　保留中（… にこの機器が届いていません。メニューバーの「仮想マシンアクセサリ」の割り当てを、… の起動のしかたに合わせてください。HanaLima から起動したなら「HanaLima で使用」、ターミナルやログイン時の自動起動なら「“不明なアプリケーション” で使用」です） ／ Held (this device doesn’t reach …. In Virtual Machine Accessories in the menu bar, assign it to match how … was started: “Use with HanaLima” if HanaLima started it, “Use with Unknown Application” if Terminal or login did)
- 216　文字列　… への接続を待っています ／ Waiting to attach to …
- 218　文字列　状態を確認できません ／ Status unknown

## MenuBarContent（Sources/HanaLima/Views/MenuBarContent.swift:6）
中: AssistantGuideButton、CheckForUpdatesButton ／ 元: HanaLimaApp

- `body`
  - 14　文　仮想マシンはありません ／ No virtual machines
  - 35　ラベル　…（…/…） ／ … (…/…)
  - 42　文　limactl を確認しています… ／ Checking limactl…
  - 44　文　limactl が見つかりません ／ limactl Not Found
  - 47　ボタン　HanaLima を開く ／ Open HanaLima
  - 48　ボタン　新規仮想マシン… ／ New VM…
  - 54　ボタン　HanaLima について ／ About HanaLima
  - 60　文　設定… ／ Settings…
  - 61　ボタン　HanaLima を終了 ／ Quit HanaLima
- `vmMenu`
  - 69　ラベル　…（…） ／ … (…)
- `actions`
  - 79　ボタン　コンソールを開く ／ Open Console
  - 86　ボタン　再開 ／ Resume
  - 88　ボタン　一時停止 ／ Pause
  - 90　ボタン　休止 ／ Hibernate
  - 92　ボタン　停止 ／ Stop
  - 97　ボタン　再起動 ／ Restart
  - 103　文字列　再開 ／ Resume
  - 103　文字列　起動 ／ Start
  - 110　スイッチ　ログイン時に自動で起動 ／ Start at Login
  - 113　ボタン　詳細を表示 ／ Show Details
- 121　文字列　… · ダウンロード …% ／ … · Downloading …%

## SettingsView（Sources/HanaLima/Views/SettingsView.swift:5）
中: AgentHostStatus、AnsibleToolButtons、AutostartToggle ／ 元: HanaLimaApp

- `body`
  - 14　スイッチ　メニューバーに表示 ／ Show in Menu Bar
  - 16　文　表示している間は、ウィンドウを閉じても HanaLima はメニューバーで動き続けます。 ／ While shown, HanaLima keeps running in the menu bar after you close its window.
  - 22　文　仮想マシンはありません ／ No virtual machines
  - 28　区画　ログイン時に自動で起動する仮想マシン ／ VMs That Start at Login
  - 30　文　Lima の自動起動（limactl autostart）を使います。HanaLima を起動していなくても、Mac にログインすると仮想マシンが起動します。登録した仮想マシンの起動と停止は launchd を経由します。 ／ Uses Lima's start at login (limactl autostart). The VMs start when you log in to your Mac, even if HanaLima isn't running. Registered VMs are started and stopped through launchd.
  - 35　項目　ansible-playbook の場所 ／ Location of ansible-playbook
  - 38　文　自動で探す ／ Found automatically
  - 45　文字列　変更… ／ Change…
  - 49　区画　Ansible
  - 51　文　指定がなければ Homebrew、pyenv、~/.local/bin などの通常の場所から探します。仮想マシンの設定タブの「Ansible」で Playbook を選んで実行できます。 ／ When unset, HanaLima looks in the usual places, such as Homebrew, pyenv and ~/.local/bin. Choose and run a playbook under “Ansible” in a virtual machine’s Settings tab.
  - 56　スイッチ　AI からの操作を受け付ける ／ Accept Operations from AI
  - 60　区画　AI（MCP） ／ AI (MCP)
  - 62　文　MCP クライアントに ~/.hanalima/mcp.json を読ませると、AI が HanaLima の道具で VM とネットワークを作り、操作できます（試験的）。AI が作ったものではない VM の操作と、削除は、ここで許可してから実行します。 ／ Load ~/.hanalima/mcp.json in your MCP client to let AI build and run VMs and networks with HanaLima’s tools (experimental). Operations on VMs the AI didn’t make, and deletions, run only after you allow them here.

## AgentHostStatus（Sources/HanaLima/Views/SettingsView.swift:126）
元: SettingsView

- `body`
  - 134　ラベル　受け付けています ／ Accepting operations
  - 137　ラベル　別の HanaLima が受け付けています ／ Another copy of HanaLima is accepting operations
  - 140　ラベル　受け付けを始められませんでした: … ／ Couldn’t start accepting operations: …

## WirelessWindow（Sources/HanaLima/Wireless/WirelessWindow.swift:7）
中: NumberField、StationRow、WirelessClientsSection、WirelessRecordSection、WirelessScenarioSection、WirelessScenarioStatus、WirelessState ／ 元: HanaLimaApp

- `body`
  - 28　文字列　この無線 LAN は、もうありません。 ／ This Wi-Fi network no longer exists.
- `content`
  - 67　ラベル　ヘルパーから応答がありません: … ／ The helper doesn’t respond: …
  - 70　文　つないだ仮想マシンはありません。仮想マシンの「設定 → 無線 LAN」で接続します。 ／ No VMs are connected. Connect a VM in its Settings → Wi-Fi.
- `idle`
  - 92　文字列　仮想マシン ／ Virtual Machines
  - 92　文字列　つながっていない仮想マシン ／ VMs That Are Not Connected
  - 97　文字列　起動してから無線の NIC が動くまで数秒かかります。つながらないままなら、この HanaLima から起動し直してください。 ／ The wireless NIC takes a few seconds after a start. If it doesn’t come up, restart the VM from this HanaLima.
  - 100　文字列　無線の NIC が同じ仮想マシンがあります: …。片方を無線 LAN から外して、つなぎ直してください。 ／ These VMs have the same Wi-Fi NIC: …. Disconnect one of them from the Wi-Fi network and connect it again.
- `stations`
  - 110　区画　アクセスポイントとの電波 ／ Signal to the Access Point
  - 111　選択　アクセスポイントの仮想マシン ／ Access point VM
  - 112　選択　選んでください ／ Choose…
  - 116　文字列　アクセスポイントにした仮想マシンを選ぶと、端末ごとに電波の弱さを変えられます。ゲストの設定は変わりません。 ／ Choose the VM that acts as the access point to change the signal of each client. The guests’ settings don’t change.
  - 119　文字列　減衰は 2.4 GHz での値です。5 GHz の電波は、同じ減衰でも約 7 dB 弱く届きます。 ／ The loss is the one at 2.4 GHz. At 5 GHz, the signal arrives about 7 dB weaker with the same loss.
- 124　文字列　アクセスポイントを保存できませんでした ／ Couldn’t Save the Access Point
- `scenario`
  - 134　開閉　時間とともに変える（シナリオ） ／ Change over Time (Scenario)
- 175　文字列　シナリオを開始できませんでした ／ Couldn’t Start the Scenario
- 189　文字列　シナリオを中止できませんでした ／ Couldn’t Cancel the Scenario
- `details`
  - 201　開閉　向きごとの値 ／ Values for Each Direction
  - 204　文　送信 → 受信 ／ From → To
  - 205　文　減衰（dB） ／ Loss (dB)
  - 206　文　周波数 ／ Frequency
  - 207　文　受信の強さ ／ Signal
  - 208　文　最後の送信速度 ／ Last rate
  - 209　文　フレーム ／ Frames
  - 210　文　再送 ／ Retries
  - 211　文　失敗 ／ Failed
  - 217　入力欄　減衰（dB） ／ Loss (dB)
  - 234　文字列　端末どうしの電波も、ここで変えます。送信速度は電波の速度で、アプリの通信はこれより遅くなります。フレームなどの数は、ヘルパーが動き始めてからの合計です。 ／ Change the signal between clients here too. The rate is that of the radio; apps get less. The counts are totals since the helper started.
- `footer`
  - 255　文　シナリオの実行中は、値を変更も保存もできません。終わると、始める前の値に戻ります。 ／ While the scenario is running, the values can’t be changed or saved. Afterwards, they go back to what they were.
  - 257　文　次に動かすときも、この値で始まります。 ／ The network starts with these values next time too.
  - 259　文　保存していない変更があります。つないだ仮想マシンをすべて止めて約 10 分たつと、保存した値に戻ります。 ／ There are unsaved changes. They go back to the saved values about 10 minutes after all connected VMs have stopped.
  - 264　ボタン　値を保存 ／ Save Values
- 278　文字列　値を保存できませんでした ／ Couldn’t Save the Values

## WirelessRecordSection（Sources/HanaLima/Wireless/WirelessRecordSection.swift:7）
元: WirelessWindow

- `body`
  - 23　開閉　シナリオの記録 ／ Records of Scenarios
  - 25　選択　開始した日時 ／ Started
  - 30　文　電波が届かなくなった端末の切断は、つなぎ直しを始めた時点で記録します。途切れは、移る前の最後のデータから、移った後の最初のデータまでの時間です。送るデータが無かった時間も含みます。移る前か後のデータが無ければ「測定なし」です。 ／ The disconnection of a client out of reach is recorded when it starts to connect again. A gap is the time from the last data before a move to the first data after it. It includes the time in which there was nothing to send. Without data before or after the move, it isn’t measured.
  - 33　ボタン　CSV で書き出す… ／ Export as CSV…
  - 37　文　シナリオを実行すると、端末の接続と切断がここに残ります。直近 … 回まで残ります。 ／ When a scenario runs, the connections that clients get and lose are kept here, for the last … runs.
- `rows`
  - 72　文字列　シナリオの中止 ／ Scenario stopped
  - 72　文字列　シナリオの終了 ／ Scenario ended
  - 75　文　変化が多いため、… 件を記録していません。 ／ … more changes were not recorded.
  - 79　文　終わりが記録されていません。無線 LAN のヘルパーが途中で止まったときなどに、こうなります。 ／ No end was recorded, as when the Wi-Fi network’s helper stops in the middle.
- `time`
  - 90　文　… 秒 ／ … s
- 96　文字列　… が …（…）から切断（受信 … dBm） ／ … lost … (…), receiving … dBm
- 97　文字列　… は …（…）に接続済み（受信 … dBm） ／ … was connected to … (…), receiving … dBm
- 98　文字列　… が …（…）に接続（受信 … dBm） ／ … connected to … (…), receiving … dBm
- 106　文字列　… の上りの途切れは測定なし（…（…）→ …（…）） ／ …: upstream gap not measured (… (…) → … (…))
- 107　文字列　… の下りの途切れは測定なし（…（…）→ …（…）） ／ …: downstream gap not measured (… (…) → … (…))
- 109　文字列　… の上りの途切れ … ms（…（…）→ …（…）） ／ …: no upstream data for … ms (… (…) → … (…))
- 110　文字列　… の下りの途切れ … ms（…（…）→ …（…）） ／ …: no downstream data for … ms (… (…) → … (…))

## WirelessScenarioSection（Sources/HanaLima/Wireless/WirelessScenarioSection.swift:8）
中: CodeEditor、ScenarioChart ／ 元: WirelessWindow

- `body`
  - 44　文字列　シナリオ ／ Scenario
  - 58　ボタン　ファイルから読み込む… ／ Load from File…
  - 60　ボタン　開始 ／ Start
  - 67　文　loss には [秒, 減衰（dB）] の点を並べます。点のあいだは直線で変わり、同じ時刻に 2 点を書くと一瞬で変わります。片方向だけを変えるには、between の代わりに from と to を書きます。終わると、始める前の値に戻ります。 ／ Under loss, list points of [seconds, loss in dB]. The loss goes in a straight line from one point to the next, and jumps between two at the same time. To change only one direction, write from and to instead of between. Afterwards, the values go back to what they were.
  - 69　文　組に variation: 3 と書くと、減衰が上下に最大 3 dB ゆらぎます。interval はゆらぎの速さで、次の値へ移る秒数です（省略すると 0.5）。同じ seed なら、同じゆらぎになります。 ／ With variation: 3 in a pair, the loss varies by up to 3 dB either way. interval says how fast: the seconds from one value to the next (0.5 when left out). The same seed gives the same variation.
- 97　文字列　1 MiB 以下の UTF-8 のテキストファイルを選んでください。 ／ Choose a UTF-8 text file of at most 1 MiB.

## ScenarioChart（Sources/HanaLima/Wireless/WirelessScenarioSection.swift:108）
中: ScenarioDrawing ／ 元: WirelessScenarioSection

- `body`
  - 128　文字列　時間と減衰のグラフ ／ Graph of the loss over time

## WirelessScenarioStatus（Sources/HanaLima/Wireless/WirelessScenarioSection.swift:225）
元: WirelessWindow

- `body`
  - 233　ボタン　シナリオを中止 ／ Cancel Scenario
  - 235　ラベル　シナリオを実行中 ／ Scenario running

## StationRow（Sources/HanaLima/Wireless/WirelessWindow.swift:319）
元: WirelessWindow

- `body`
  - 336　文　減衰 … dB ／ Loss … dB
  - 338　文　減衰 … dB（受信 …） ／ Loss … dB (signal …)
  - 341　文　減衰 上り … dB・下り … dB ／ Loss … dB up, … dB down
  - 347　文　近い ／ Near
  - 347　文　遠い ／ Far
  - 350　文　最後の送信速度（…）: 上り …・下り … ／ Last rate (…): … up, … down

## AppModel（Sources/HanaLima/Views/FaultWarnings.swift:5）

- 6　文字列　電源断が発動すると、障害を入れたディスクでフラッシュしていない書き込みが失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。 ／ When the power cut fires, unflushed writes on the fault disk are lost and the whole virtual machine is force-stopped. Changes not yet written to the boot disk may be lost too.
- 7　文字列　電源断を予約した時点から、障害を入れたディスクはゲストのフラッシュに成功と答えますが、書き込みをファイルに書き戻しません。電源断が発動すると、そのときキャッシュに残っている書き込みは、ゲストが保存済みと判断したものも含めて失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。 ／ From the moment the power cut is scheduled, the faulty disk reports guest flushes as successful without writing them back to its file. When the power cut happens, the writes still in the cache at that moment are lost, including those the guest considers saved, and the whole virtual machine is forcibly stopped. Changes not yet written to the boot disk may also be lost.
- 9　文字列　足した壊れたセクタは、シナリオが終わっても、中止しても、仮想マシンを再起動しても残ります。「壊れたセクタ」で削除できます。 ／ Bad sectors that are added remain after the scenario ends, after a cancel, and after the virtual machine restarts. You can remove them in Bad Sectors.
- 11　文字列　ファイルから選んだものは、開始の時点のセクタに入ります。そのあとファイルを移したり削除したりすると、同じセクタを使う別のファイルに障害が起きることがあります。 ／ Steps that name a file use the file’s sectors at the start. If the file is moved or deleted afterward, another file that uses the same sectors may be affected.
- 18　文字列　フラッシュへの嘘は、手順 … が始まった時点から始まります。 ／ Flushes are lied about from the start of step ….
- 22　文字列　ただし、4 KiB のブロックごとに … % の確率で、そのブロックの書き込みが残ります。乱数の seed値は … です。実際に残る割合は … % とは限りません。 ／ However, each 4 KiB block’s writes are kept with a probability of …%. The random seed is …. The share actually kept may differ from …%.
- 24　文字列　ただし、…で更新された部分だけを破棄します。ほかの更新は書き戻します。指定したブロックに 1 つでも更新のないものがあれば、電源断を見送ります。 ／ However, only what was written in the following is dropped: …. Everything else is written back. If any of the named blocks has no write, the power cut is called off.
- 30　文字列　電源断のあと、障害を入れたディスクの複製を、仮想マシンのフォルダに残します。複製には、このディスクにあるゲストのデータがすべて入ります。 ／ After the power cut, a clone of the fault disk is kept in the virtual machine’s folder. It holds all of the guest’s data on this disk.
- 34　文字列　前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらも失われます。 ／ Writes from earlier flushes that were lied about haven’t been saved to the file yet. A power cut loses those still in the cache when it happens.
- 35　文字列　前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらの扱いも同じ方法で決まります。 ／ Writes from flushes lied about earlier aren’t in the file yet. If they are still in the cache when the power cut fires, what becomes of them is decided in the same way.
- 43　文字列　ただし、… の記録（ID …）で書き戻したブロックの書き込みは残します（候補 … ブロック、書き戻し … ブロック、破棄 … ブロック）。電源断が起きるのは、記録と同じブロックの同じセクタに更新があるときだけです。違いがあれば電源断を見送り、仮想マシンは動き続けます。仮想マシンとディスクの内容は、記録したときの状態には戻りません。 ／ However, the writes to the blocks that were written back in the record of … (ID …) are kept (… candidate blocks, … written back, … dropped). The power cut happens only if the same sectors of the same blocks as in the record have been written. If anything differs, it is called off, and the virtual machine keeps running. The virtual machine and the disk don’t go back to their contents at the time of the record.
- 46　文字列　この記録は別のディスクのものです。番号が同じでも、同じデータとは限りません。電源断を起こすディスクは …（…）です。 ／ This record is of another disk. Equal numbers don’t necessarily mean the same data. The power cut happens to disk … (…).
- 55　文字列　手順 …: … セクタ ／ Step …: … sectors
- 61　文字列　開始の直前にファイルをもう一度調べ、変わっていれば開始しません。 ／ The files are checked again just before the start, and the scenario doesn’t start if they changed.

## GuestTerminalView（Sources/HanaLima/Views/GuestTerminalView.swift）
中: GuestTerminalDelegate ／ 元: TerminalSession


## ドライバーの画面のウインドウ（Driver/Sources/lima-driver-hanalima/DisplayWindow.swift）

HanaLima のドライバーの VM の画面は、アプリとは別のプロセスのウインドウです。
メニューの文字列は日本語と英語の組で書かれています。

- 103　メニュー　HanaLima を隠す ／ Hide HanaLima
- 106　メニュー　ウインドウ ／ Window
- 107　メニュー　Mac のショートカットをゲストに送る ／ Send Mac Shortcuts to Guest
- 110　メニュー　ウインドウに合わせて解像度を変える ／ Resize Guest Display to Window
- 116　メニュー　フルスクリーンにする ／ Enter Full Screen
- 119　メニュー　しまう ／ Minimize
