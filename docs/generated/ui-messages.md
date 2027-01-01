# HanaLima の画面の文面（生成物）

`scripts/make-ui-map.py` が書いたファイルです。手で直さないでください。

各行は「行番号　種類　日本語の表示 ／ 英語の表示」です（英語が日本語と同じなら省きます）。
種類は文字列の直前のコードから決めたもので、「文」は説明文や状態の表示、「文字列」は種類を
決められなかったものです。「…」は値が入る所です。
画面の型の外（モデル、LimaKit、NetworkKit などの型）に書かれた文字列です。エラーメッセージ、
確認の文面、断る理由、状態の表示などがここにあります。

## AppModel（Sources/HanaLima/AppModel+Archive.swift:6）

- 11　文字列　書き出せるのは、HanaLima のドライバーか Lima の vz で動く仮想マシンだけです。 ／ Only virtual machines that run on HanaLima’s driver or Lima’s vz can be exported.
- 12　文字列　書き出せるのは、Apple シリコン用の Linux のゲストだけです。 ／ Only Linux guests for Apple silicon can be exported.
- 15　文字列　追加ディスクをつないだ仮想マシンは書き出せません。追加ディスクを外すと書き出せます。 ／ A virtual machine with additional disks attached can’t be exported. Detach them to export it.
- 18　文字列　停止すると書き出せます。 ／ Stop it to export it.
- 19　文字列　停止している仮想マシンだけを書き出せます。 ／ Only a stopped virtual machine can be exported.
- 20　文字列　処理中は書き出せません。 ／ It can’t be exported while busy.
- 21　文字列　OS のインストールが終わると書き出せます。 ／ It can be exported once the OS is installed.
- 22　文字列　一度起動して停止し、最初の準備が済むと書き出せます。 ／ Start and stop it once, so its first setup is done, to export it.
- 23　文字列　休止中は書き出せません。起動して再開してから停止するか、保存した状態を捨ててください。 ／ It can’t be exported while hibernated. Start it to resume and then stop it, or discard the saved state.
- 24　文字列　ほかの仮想マシンとディスクを共有しているあいだは書き出せません。 ／ It can’t be exported while it shares its disk with another virtual machine.
- 26　文字列　ディスクのある外付けドライブを接続すると書き出せます。 ／ Connect the external drive that holds its disk to export it.
- 65　文字列　… を書き出しました ／ … written
- 74　文字列　… の書き出しに失敗しました ／ Couldn’t Export …
- 90　文字列　このファイルは読み込めません ／ This File Can’t Be Imported
- 107　文字列　英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。 ／ Use letters, digits, . _ and - (no consecutive symbols; start and end with a letter or digit).
- 109　文字列　「…」は既に存在します。 ／ “…” already exists.
- 140　文字列　… の読み込みに失敗しました ／ Couldn’t Import …
- 160　文字列　この仮想マシンの構成は書き出せません。 ／ This virtual machine’s configuration can’t be exported.
- 163　文字列　ゲストのユーザーの設定を読めませんでした。 ／ Couldn’t read the guest user’s settings.
- 164　文字列　ディスクのファイルが見つかりません。 ／ The disk file wasn’t found.
- 165　文字列　一度起動して停止すると書き出せます。 ／ Start and stop it once to export it.
- 166　文字列　ASIF 形式のディスクの仮想マシンは書き出せません。 ／ A virtual machine with an ASIF disk can’t be exported.
- 167　文字列　書き出しているあいだに、書き出し先に同じ名前のファイルができました。上書きせずにやめました。 ／ A file of the same name appeared at the destination during the export. It was left as it is, and the export was stopped.
- 169　文字列　書き出しているあいだにディスクが変わりました。仮想マシンを止めたまま、もう一度書き出してください。 ／ The disk changed during the export. Keep the virtual machine stopped and export it again.
- 170　文字列　HanaLima が書き出したファイルではありません。 ／ This isn’t a file exported by HanaLima.
- 172　文字列　新しい形式（バージョン …）のファイルです。HanaLima を新しいバージョンにすると読み込めます。 ／ The file is in a newer format (version …). A newer version of HanaLima can import it.
- 173　文字列　ファイルの中の設定に、受け付けられない値があります（…）。 ／ The settings in the file have a value that isn’t accepted (…).
- 174　文字列　ファイルの中身が、設定の記述と合いません（…）。 ／ The file’s contents don’t match what its settings say (…).
- 176　文字列　空き容量が足りません。… の空きが要ります。 ／ Not enough free space. … is needed.
- 177　文字列　ファイルを展開すると、設定に書かれた大きさを超えます。読み込みをやめました。 ／ Unpacked, the file is larger than its settings say. The import was stopped.
- 178　文字列　同じ名前の仮想マシンかフォルダがあります。 ／ A virtual machine or folder of that name already exists.
- 180　文字列　この Mac の Lima の設定（_config/override.yaml）が、仮想化方式か vmOpts.hanalima を置き換えるので、NIC 0 の無い仮想マシンは、NIC 0 の無いまま読み込めません。その設定を直してから読み込んでください。 ／ Lima’s settings on this Mac (_config/override.yaml) replace the virtualization type or vmOpts.hanalima, so a virtual machine without NIC 0 can’t be imported without one. Change that setting, then import again.
- 181　文字列　ファイルが壊れています。書き出した側でもう一度書き出すか、写し直してください。 ／ The file is damaged. Export it again, or copy it again.
- 182　文字列　名前が長すぎます。短い名前にしてください。 ／ The name is too long. Choose a shorter one.
- 183　文字列　内容を表示したあとで、ファイルが変わりました。もう一度ファイルを選んでください。 ／ The file changed after its contents were shown. Choose the file again.
- 184　文字列　ファイルを処理できませんでした。 ／ Couldn’t process the file.

## AppModel（Sources/HanaLima/AppModel+Board.swift:6）

- 10　文字列　処理中は変更できません。 ／ This can’t be changed while an operation is in progress.
- 11　文字列　休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。 ／ This can’t be changed while the virtual machine is hibernated. Resume and stop it, or discard the saved state.
- 12　文字列　仮想マシンを停止すると変更できます。 ／ Stop the virtual machine to change this.
- 23　文字列　limactl が見つかりません。 ／ limactl was not found.
- 58　文字列　仮想マシンを一度起動すると、USB の基板を選べます。 ／ Start the virtual machine once to choose a USB board.
- 61　文字列　この基板は、ほかの仮想マシンに割り当てられています。 ／ This board is assigned to another virtual machine.
- 67　文字列　USB の基板の割り当てを保存できませんでした（…）。 ／ Couldn’t save the choice of USB board (…).
- 74　文字列　定義のファイルを読み取れません（…）。 ／ The definition file can’t be read (…).
- 75　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 77　文字列　Lima の _config/default.yaml か _config/override.yaml が、仮想 I2C・GPIO の設定を決めています。HanaLima からは変更できません。 ／ Lima’s _config/default.yaml or _config/override.yaml sets the virtual I2C and GPIO. HanaLima can’t change that.
- 79　文字列　変更後の設定を確認できませんでした。定義のファイルは残しました。再読み込みして設定を確認してください。 ／ The changed settings couldn’t be confirmed. The definition file was kept. Reload and check the settings.
- 96　文字列　再生に使う記録を選んでください。この仮想マシンの前の記録は置き換わります。 ／ Choose a recording to replay. It replaces this virtual machine’s previous one.
- 97　文字列　読み込む ／ Import
- 106　文字列　記録を読み込めませんでした ／ Couldn’t Import the Recording
- 120　文字列　ゲストが読み書きした値がそのまま入ります。 ／ The file contains the values the guest read and wrote.
- 126　文字列　保存できませんでした ／ The File Couldn’t Be Saved

## BoardRefusal（Sources/HanaLima/AppModel+Board.swift:137）

- 147　文字列　仮想 I2C・GPIO を付けた仮想マシンは休止できません。 ／ A virtual machine with virtual I2C and GPIO can’t be hibernated.
- 148　文字列　仮想 I2C・GPIO は、使い捨てモードと併用できません。 ／ Virtual I2C and GPIO can’t be used with disposable mode.
- 149　文字列　仮想 I2C・GPIO を外すと、仮想マシンを書き出せます。 ／ To export the virtual machine, remove its virtual I2C and GPIO.
- 150　文字列　仮想化方式を変更するには、仮想 I2C・GPIO を外してください。 ／ To change the virtualization type, remove the virtual I2C and GPIO.

## BoardDefinition（Sources/HanaLima/AppModel+Board.swift:155）

- 159　文字列　定義のファイルがありません。 ／ The definition file is missing.
- 160　文字列　この HanaLima では使えない定義です（version …）。 ／ This HanaLima can’t use this definition (version …).
- 161　文字列　I2C の部品か GPIO の線を 1 つ以上追加してください。 ／ Add at least one I2C part or GPIO line.
- 162　文字列　温度センサーのアドレスには … を使えません。 ／ A temperature sensor can’t have the address ….
- 163　文字列　アドレス … の部品が 2 つあります。 ／ Two parts have the address ….
- 165　文字列　… の温度には、…〜… の数を入力してください。 ／ Enter a number from … to … as the temperature of ….
- 166　文字列　部品「…」: … ／ Part “…”: …
- 167　文字列　「実物を使う」のアドレスが、定義の部品と合いません。 ／ The addresses for “Use Real Part” don’t match the parts in the definition.
- 168　文字列　GPIO の線は 1〜… 本です。 ／ There must be 1 to … GPIO lines.
- 169　文字列　番号 … の線の名前を、半角の英数字と記号で 31 文字までにしてください。 ／ Name line … with 1 to 31 ASCII letters, digits and symbols.
- 170　文字列　「…」という名前の線が 2 本あります。 ／ Two lines are named “…”.
- 171　文字列　配線には両端の線の名前が要ります。 ／ A wire needs the names of the lines at both ends.
- 172　文字列　「…」に 2 つの配線があります。 ／ “…” has two wires.
- 173　文字列　2 本の線が … につながっています。 ／ Two lines are connected to ….
- 174　文字列　線につなぐ端子は、1 種類の基板から選んでください。 ／ Choose the pins for the lines from one kind of board.
- 175　文字列　… を線に使うと、実物の I2C は使えません。部品の「実物を使う」を外すか、線をほかの端子につないでください。 ／ With … as a line, real I2C parts can’t be used. Turn off “Use Real Part” for the parts, or connect the line to another pin.
- 176　文字列　配線の相手の「…」という線がありません。 ／ There is no line “…” for a wire to connect to.
- 226　文　…（差し込み口、入力のみ） ／ … (socket, input only)
- 227　文　…（本体のボタン、入力のみ） ／ … (the board’s own button, input only)
- 228　文　…（入力のみ） ／ … (Input Only)

## BoardRecording（Sources/HanaLima/AppModel+Board.swift:181）

- 184　文字列　記録のファイルがありません。 ／ There is no recording file.
- 185　文字列　再生用の記録のファイルではありません。通信の一覧を保存したファイルは、再生に使えません。 ／ This isn’t a recording for replay. A saved list of events can’t be replayed.
- 186　文字列　この HanaLima では読めない形式の記録です（バージョン …）。 ／ This version of HanaLima can’t read this recording (format version …).
- 187　文字列　記録のファイルが途中で切れているか、壊れています。 ／ The recording file is cut short or damaged.

## BoardTape（Sources/HanaLima/AppModel+Board.swift:192）

- 195　文字列　記録か再生の状態が変わっています。いまの状態を見てください。 ／ The recording or replay is in another state now. Check the current state.
- 196　文字列　ゲストのプログラムが線を使っているか、I2C の通信の途中です。gpiomon などを終えてから、もう一度試してください。 ／ A program in the guest is using a line, or an I2C transfer is under way. Quit programs such as gpiomon and try again.
- 197　文字列　この記録は、線の名前か順序、配線、実物の端子につなぐ線、その線を出力にできるかどうか、I2C バスの有無が違うボードのものです。設定タブで同じ構成にすると再生できます。 ／ This recording is from a board that differs in the names or order of its lines, its wiring, the lines connected to real pins, whether those can be outputs, or whether it has an I2C bus. To play it, set up the same configuration in the Settings tab.
- 198　文字列　再生中は値を変えられません。 ／ Values can’t be changed during a replay.
- 199　文字列　障害が入っているあいだは、記録も再生も始められません。先に障害を解除してください。 ／ You can’t record or replay while there is a fault. Clear it first.
- 200　文字列　まだ何も記録していません。 ／ Nothing has been recorded yet.
- 202　文字列　記録のファイルを読めません。壊れているか、この HanaLima では読めない形式です。 ／ The recording file can’t be read. It is damaged or in a format this version of HanaLima doesn’t know.
- 203　文字列　記録を保存できませんでした。Mac の空き容量を確かめてください。 ／ The recording couldn’t be saved. Check the free space on your Mac.

## I2CPartDefinition（Sources/HanaLima/AppModel+Board.swift:233）

- 237　文字列　読み取れません（…）。 ／ can’t be read (…).
- 238　文字列　書かれていません。 ／ this is missing.
- 239　文字列　この項目はありません。 ／ there is no such key.
- 240　文字列　0x を付けた 16 進の 1 バイト（0x20 など）で書いてください。 ／ write one byte in hexadecimal with 0x, such as 0x20.
- 241　文字列　数を書いてください。 ／ write a number.
- 242　文字列　この HanaLima で使えるのは 1（レジスター）と 2（命令）です。 ／ This HanaLima only takes 1 (registers) and 2 (commands).
- 243　文字列　空か、長すぎるか、使えない文字を含んでいます。 ／ this is empty, too long, or has characters that can’t be used.
- 244　文字列　アドレスは 0x08〜0x77 です。 ／ the address must be 0x08 to 0x77.
- 245　文字列　数が合いません。 ／ the number of entries is wrong.
- 246　文字列　使える範囲の外です。 ／ this is out of range.
- 247　文字列　ほかと重なっています。 ／ this overlaps with another one.
- 248　文字列　レジスターの定義がありません。 ／ no register is defined there.
- 249　文字列　書き込めるレジスターには置けません。 ／ this can’t be in a writable register.
- 250　文字列　測定の命令の条件に合いません。 ／ this doesn’t fit the rules for the command to measure.
- 251　文字列　この命令には使えないか、必要な値がありません。 ／ It can’t be used with this command, or a value the command needs is missing or not allowed.

## AppModel（Sources/HanaLima/AppModel+Boot.swift:7）

- 57　文字列　起動の途中で仮想マシンが止まりました。 ／ The virtual machine stopped while it was starting.
- 59　文字列　仮想マシンは動いていますが、準備完了をまだ確かめられません。 ／ The virtual machine is running, but HanaLima can’t confirm yet that it is ready.
- 60　文字列　仮想マシンは起動しましたが、一部を確かめられませんでした。 ／ The virtual machine started, but some checks failed.
- 185　文字列　起動が続いている場合は、強制停止すると、保存していない変更が失われたり、ディスク上のファイルが壊れたりすることがあります。 ／ If it is still starting, a force stop can lose unsaved changes or damage files on its disk.
- 186　文字列　使い捨ての仮想マシンなので、この起動でゲストに加えた変更は消えます。 ／ It is a disposable virtual machine, so the changes made in the guest since this start are discarded.
- 201　文字列　「…」を止めませんでした ／ “…” Was Not Stopped
- 202　文字列　起動が進んだか、状態を確かめられませんでした。 ／ It got on with starting, or its state couldn’t be checked.
- 211　文字列　「…」を停止できませんでした ／ Couldn’t Stop “…”
- 233　文字列　停止したことを確かめられなかったので、起動し直していません。 ／ It couldn’t be confirmed as stopped, so it wasn’t started again.

## AppModel（Sources/HanaLima/AppModel+Copies.swift:6）

- 51　文字列　メモを保存できませんでした ／ Couldn’t Save the Note
- 109　文字列　… の複製に失敗しました ／ Couldn’t Copy …
- 220　文字列　… の…に失敗しました ／ …: … failed
- 229　文字列　停止していて、ほかの処理をしていない仮想マシンだけです。 ／ Only for a stopped virtual machine that isn’t busy.
- 233　文字列　「…」とディスクを共有しています。先にディスクを独立させてください。 ／ It shares its disk with “…”. Make the disk independent first.
- 242　文字列　使い捨てモードをオフにしてから戻します。 ／ Turn disposable mode off to restore a snapshot.

## CopyBlock（Sources/HanaLima/AppModel+Copies.swift:58）

- 63　文字列　停止すると複製できます。 ／ Stop it to copy it.
- 64　文字列　処理中は複製できません。 ／ It can’t be copied while a task is running.
- 65　文字列　OS のインストールが終わると複製できます。 ／ It can be copied once the OS is installed.
- 66　文字列　隔離の準備中は複製できません。一度起動して停止し、NIC 0 が外れると複製できます。 ／ The VM can’t be copied while it is being prepared for isolation. Start it once and stop it: when NIC 0 has been removed, it can be copied.
- 67　文字列　休止中は複製できません。起動して再開するか、保存した状態を捨ててください。 ／ A hibernated VM can’t be copied. Start it to resume, or discard the saved state.
- 68　文字列　ディスクのある外付けドライブを接続すると複製できます。 ／ Connect the external drive with the disk to copy it.

## AppModel（Sources/HanaLima/AppModel+Disks.swift:6）

- 62　文字列　「…」はまだ OS が入っていません ／ “…” Has No OS Yet
- 63　文字列　インストーラーの ISO から OS を入れるまで起動できません。仮想マシンの画面の「インストーラーを開く」から続けてください。 ／ It can’t start until an OS is installed from the installer ISO. Continue with Open Installer on the virtual machine’s page.
- 66　文字列　「…」は「…」とディスクを共有しています ／ “…” Shares a Disk with “…”
- 67　文字列　このまま起動すると「…」のディスクを書き換えてしまいます。「設定」タブの「ディスクを独立させる」で、この仮想マシン専用のディスクを作ってから起動してください。 ／ Starting it would write to the disk of “…”. Use Give Disk Its Own Copy in the Settings tab first, then start it.
- 75　文字列　「…」のディスクは、登録したものと違います ／ The Disk of “…” Isn’t the Registered One
- 76　文字列　心当たりがあれば、「設定」タブの「ディスクの保存場所」で、このディスクを使うことを選べます。 ／ If you know why, you can choose to use this disk under Disk Location in the Settings tab.
- 79　文字列　「…」のディスクが見つかりません ／ The Disk of “…” Can't Be Found
- 80　文字列　ディスクの保存先 … が見つかりません。外付けドライブを接続してから、もう一度起動してください。 ／ The disk's location … can't be found. Connect the external drive, then start again.
- 118　文字列　このディスクは使えません ／ This Disk Can’t Be Used
- 124　文字列　外付けドライブのディスクが、登録したものと違います。「設定」タブの「ディスクの保存場所」で確かめるまで使えません。 ／ The disk on the external drive isn’t the registered one. It can’t be used until you check it under Disk Location in the Settings tab.
- 151　文字列　… の…に失敗しました ／ …: … failed
- 170　文字列　外部のディスクを削除できませんでした ／ Couldn't Delete the External Disk
- 171　文字列　… を手作業で削除してください。 ／ Delete … manually.
- 174　文字列　外部のディスクは残っています ／ The External Disk Was Kept
- 175　文字列　登録したディスクと違うため、… は削除していません。不要なら、中身を確かめてから手作業で削除してください。 ／ … wasn’t deleted, because it isn’t the registered disk. If you don’t need it, check what it holds and delete it by hand.
- 177　文字列　外部のディスクは残っています ／ The External Disk Was Kept
- 178　文字列　ドライブが接続されていなかったため、… は削除していません。ドライブを接続して、手作業で削除してください。 ／ The drive wasn't connected, so … wasn't deleted. Connect the drive and delete it manually.

## AppModel（Sources/HanaLima/AppModel+Disposable.swift:8）

- 22　文字列　追加ディスクがある仮想マシンは使い捨てにできません。外してからオンにしてください。 ／ A virtual machine with additional disks can’t be disposable. Remove them first.
- 25　文字列　ディスクを外付けに移した仮想マシンは使い捨てにできません。内蔵ディスクに戻してからオンにしてください。 ／ A virtual machine whose disk was moved to another drive can’t be disposable. Move the disk back to the internal drive first.
- 28　文字列　休止の状態が残っています。再開するか、保存した状態を捨ててからオンにしてください。 ／ A hibernated state is saved. Resume the virtual machine or discard the saved state first.
- 36　文字列　一度起動して、最初の起動の準備が終わってからオンにしてください。 ／ Start the virtual machine once and let its first-boot setup finish, then turn this on.
- 47　文字列　使い捨ての仮想マシンです。止めると、この起動でゲストに加えた変更は消えます。残したいファイルは、先に Mac へ取り出してください。 ／ This is a disposable virtual machine. Stopping it discards the changes made in the guest since it started. Fetch any files you want to keep to your Mac first.

## AppModel（Sources/HanaLima/AppModel+Driver.swift:4）

- 12　文字列　実行中ではありません。 ／ Not running.
- 13　文字列　一時停止できるのは、HanaLima のドライバーで動く仮想マシンだけです。 ／ Only virtual machines on HanaLima’s driver can be paused.
- 14　文字列　起動の完了を待っています。 ／ Waiting for the start to finish.
- 15　文字列　処理中は一時停止できません。 ／ Can’t pause while an operation is in progress.
- 16　文字列　USB の基板を使う仮想マシンは一時停止できません。 ／ A virtual machine that uses a USB board can’t be paused.
- 25　文字列　… の…に失敗しました ／ …: … failed
- 119　文字列　画面を開けませんでした ／ Couldn't Open the Screen

## AppModel（Sources/HanaLima/AppModel+FaultCuts.swift:7）

- 27　文字列　電源断直後のディスクを削除できませんでした ／ Couldn’t Delete the Disk Kept after a Power Cut
- 43　文字列　仮想マシンを起動すると、この記録で再試験できます。 ／ Start the virtual machine to replay this record.
- 46　文字列　今は障害を予約できません。 ／ A fault can’t be armed now.
- 65　文字列　電源断の詳細を書き出せませんでした ／ Couldn’t Export the Power Cut Details
- 78　文字列　電源断の詳細を取り込めませんでした ／ Couldn’t Import the Power Cut Details
- 89　文字列　電源断の詳細を削除できませんでした ／ Couldn’t Delete the Power Cut Details

## FaultReplayProblem（Sources/HanaLima/AppModel+FaultCuts.swift:94）

- 97　文字列　見送った電源断の記録では再試験できません。 ／ A power cut that was called off can’t be replayed.
- 98　文字列　書き戻しに失敗し、残った量が分からない記録では再試験できません。 ／ The write-back failed and what remained is unknown, so this record can’t be replayed.
- 99　文字列　候補のない記録では再試験できません。 ／ A record without candidates can’t be replayed.
- 100　文字列　発動の条件が記録と違います。 ／ The trigger differs from the record’s.
- 101　文字列　フラッシュの扱いが記録と違います。 ／ The handling of flushes differs from the record’s.
- 102　文字列　ディスクの容量が記録と違います。 ／ The disk’s capacity differs from the record’s.
- 103　文字列　別のディスクの記録です。使うには、書き出してから取り込んでください。 ／ This record is of another disk. To use it, export it and then import it.

## AppModel（Sources/HanaLima/AppModel+FaultDisk.swift:9）

- 96　文字列　ほかのプロセスがこのディスクを使っています。 ／ Another process is using this disk.
- 110　文字列　障害を入れられるディスクには macOS 27 以降が必要です。 ／ A fault disk requires macOS 27 or later.
- 112　文字列　障害を入れられるディスクを使うには、HanaLima のドライバーを選んでください。 ／ Choose HanaLima’s driver to use a fault disk.
- 114　文字列　処理中はディスクを変更できません。 ／ Can’t change the disk while another operation is running.
- 115　文字列　休止中はディスクを変更できません。再開してから停止するか、保存した状態を捨ててください。 ／ Can’t change the disk while hibernated. Resume and stop it, or discard the saved state.
- 116　文字列　仮想マシンを停止するとディスクを変更できます。 ／ Stop the virtual machine to change the disk.
- 117　文字列　使い捨てモードをオフにすると、障害を入れられるディスクを使えます。 ／ Turn off disposable mode to use a fault disk.
- 141　文字列　… のディスクの変更を確認できませんでした ／ Couldn’t Confirm the Disk Change on …
- 149　文字列　limactl が見つかりません。 ／ limactl was not found.
- 157　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 168　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 186　文字列　ファイルを確認してください。空のファイルや、容量が 512 バイトの倍数でないファイルは使えません。 ／ Check the file. An empty file, or one whose size isn’t a multiple of 512 bytes, can’t be used.
- 205　文字列　変更後の設定を確認できませんでした。ディスクのファイルは残しました。再読み込みして設定を確認してください。 ／ Couldn’t confirm the new settings. The disk file was kept. Reload and check the settings.
- 209　文字列　ディスクの変更が反映されませんでした。Lima の _config/override.yaml を確認してください。 ／ The disk change didn’t take effect. Check Lima’s _config/override.yaml.
- 323　文字列　壊れたセクタを設定するには、この HanaLima から仮想マシンを再起動してください。 ／ To set bad sectors, restart the virtual machine from this HanaLima.
- 365　文字列　ディスクの容量を確認できませんでした。 ／ Couldn’t determine the disk capacity.
- 377　文字列　今はディスクの状態を読み取れません。 ／ Can’t read the disk’s state right now.
- 384　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 433　文字列　… の壊れたセクタの変更を確認できませんでした ／ Couldn’t confirm changes to bad sectors on “…”
- 451　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 491　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 511　文字列　表が変わったので読み直しました。もう一度操作してください。 ／ The table changed and has been reloaded. Try again.
- 531　文字列　表を読めません ／ Can’t read the table
- 541　文字列　ゲストのファイルから選ぶには、仮想マシンを起動してください。 ／ Start the virtual machine to pick from a guest file.
- 544　文字列　仮想マシンの準備ができてから選べます。 ／ You can pick once the virtual machine is ready.
- 548　文字列　仮想マシンが再起動したか、作り直されました。もう一度やり直してください。 ／ The virtual machine has restarted or been re-created. Try again.
- 556　文字列　時間の障害を予約しているか発動しているあいだは、ゲストのファイルから選べません。 ／ You can’t pick from a guest file while a timed fault is armed or active.
- 564　文字列　limactl が見つかりません。 ／ limactl was not found.
- 587　文字列　ゲストからの応答が 10 秒以内にありませんでした。 ／ The guest didn’t answer within 10 seconds.
- 602　文字列　ファイルが変わりました。もう一度調べてください。 ／ The file has changed. Look it up again.
- 615　文字列　…（… バイト目から … バイト） ／ … (… bytes from byte …)
- 634　文字列　パスは「/」で始めてください。 ／ Start the path with “/”.
- 635　文字列　ファイルが見つかりません。 ／ The file was not found.
- 636　文字列　ふつうのファイルではありません。 ／ This is not a regular file.
- 637　文字列　ゲストのログインユーザーでは読めないファイルです。 ／ The guest’s login user can’t read this file.
- 638　文字列　ゲストに障害を入れられるディスクが見つかりません。 ／ The fault disk was not found in the guest.
- 639　文字列　障害を入れられるディスクの上のファイルではありません。 ／ The file is not on the fault disk.
- 641　文字列　ファイルシステム … には対応していません。ext4 のファイルだけを選べます。 ／ The … file system is not supported. Only files on ext4 can be picked.
- 642　文字列　ゲストに filefrag がありません（e2fsprogs に含まれます）。 ／ The guest has no filefrag (it is part of e2fsprogs).
- 643　文字列　ゲストからの出力を読み取れませんでした。 ／ Couldn’t read the output from the guest.
- 644　文字列　選んだ部分がファイルの範囲の外です。 ／ The selection is outside the file.
- 646　文字列　選んだ部分の置き場所がまだ決まっていません。ゲストで sync を実行してから、もう一度調べてください。 ／ The selection is not placed on the disk yet. Run sync in the guest, then look it up again.
- 647　文字列　選んだ部分は確保されただけで、まだ書き込まれていません。 ／ The selection is allocated but not yet written.
- 648　文字列　選んだ部分は、共有・圧縮・暗号化・インラインのいずれかで、ファイルの中身がそのままセクタに入っていないため選べません。 ／ The selection is shared, compressed, encrypted or inline, so its sectors don’t hold the file’s bytes as they are. It can’t be picked.
- 649　文字列　選んだ部分に、ディスクのセクタが割り当てられていない穴があります。 ／ The selection includes a hole with no disk sectors.
- 650　文字列　選んだ部分は断片が多すぎます。範囲を狭めてください。 ／ The selection is in too many pieces. Make it smaller.
- 673　文字列　… に障害を入れられません ／ Can’t Inject a Fault into …
- 691　文字列　仮想マシンのフォルダに、ディスクの複製を作れません（APFS のクローンが必要です）。「電源断直後のディスクを残す」をオフにしてください。 ／ The disk can’t be cloned in the virtual machine’s folder (APFS cloning is required). Turn off “Keep the disk as the power cut left it”.
- 698　文字列　再試験する記録が、確認したあとで変わりました。もう一度やり直してください。 ／ The record to replay changed after you looked at it. Try again.
- 705　文字列　この仮想マシンを動かしているドライバーは、フラッシュに嘘をつく電源断に対応していません。この HanaLima から仮想マシンを起動し直してください。 ／ The driver running this virtual machine doesn’t support a power cut that lies about flushes. Restart the virtual machine from this HanaLima.
- 709　文字列　この仮想マシンを動かしているドライバーは、電源断の記録に対応していません。この HanaLima から仮想マシンを起動し直してください。 ／ The driver running this virtual machine doesn’t support recording power cuts. Restart the virtual machine from this HanaLima.
- 730　文字列　… の障害の予約を確認できませんでした ／ Couldn’t Confirm the Fault on …
- 753　文字列　… のシナリオを開始できません ／ Can’t Start the Scenario on …
- 828　文字列　… のシナリオを開始できません ／ Can’t Start the Scenario on …
- 838　文字列　ファイルが変わりました。もう一度「開始」を押してください。 ／ A file has changed. Click Start again.
- 852　文字列　今はディスクの状態を読み取れません。 ／ Can’t read the disk’s state right now.
- 855　文字列　仮想マシンが再起動したか、作り直されました。もう一度やり直してください。 ／ The virtual machine has restarted or been re-created. Try again.
- 883　文字列　ファイルを調べられませんでした。 ／ The file couldn’t be checked.
- 904　文字列　… のシナリオを開始できません ／ Can’t Start the Scenario on …
- 905　文字列　ほかの処理の最中です。 ／ Busy with another operation.
- 913　文字列　… のシナリオの開始を確認できませんでした ／ Couldn’t Confirm That the Scenario on … Started
- 934　文字列　シナリオには新しいドライバーが必要です。この HanaLima から仮想マシンを再起動してください。 ／ Scenarios need a newer driver. Restart the virtual machine from this HanaLima.
- 946　文字列　… のシナリオの中止を確認できませんでした ／ Couldn’t Confirm That the Scenario on … Was Cancelled
- 978　文字列　… の障害の解除を確認できませんでした ／ Couldn’t Confirm Clearing the Fault on …

## FaultDiskPolicy（Sources/HanaLima/AppModel+FaultDisk.swift:995）

- 998　文字列　障害を入れられるディスクを付けた仮想マシンは休止できません。 ／ A virtual machine with a fault disk can’t be hibernated.
- 1000　文字列　障害を入れられるディスクはスナップショットに含まれません。作成、復元、スナップショットからの複製をするには、このディスクを外してください。 ／ Snapshots don’t include the fault disk. Detach it to take, restore or copy from a snapshot.
- 1002　文字列　障害を入れられるディスクを外すと、仮想マシンを書き出せます。 ／ Detach the fault disk to export the virtual machine.
- 1003　文字列　障害を入れられるディスクには変更が残るため、使い捨てモードと併用できません。 ／ A fault disk keeps its changes, so it can’t be used with disposable mode.
- 1004　文字列　仮想化方式を変更するには、障害を入れられるディスクを外してください。 ／ Detach the fault disk to change the virtualization type.

## AppModel（Sources/HanaLima/AppModel+FileTransfer.swift:35）

- 59　文字列　Windows のゲストとはファイルを送受信できません。 ／ Files can't be sent to or fetched from a Windows guest.
- 61　文字列　起動するとファイルを送受信できます。 ／ Start the VM to transfer files.
- 62　文字列　一時停止中はファイルを送受信できません。 ／ Files can't be transferred while the VM is paused.
- 63　文字列　処理中はファイルを送受信できません。 ／ Files can't be transferred while another operation is running.
- 64　文字列　起動が終わるとファイルを送受信できます。 ／ Files can be transferred once the VM finishes starting.
- 71　文字列　「…」へ送れません ／ Can’t Send to “…”
- 73　文字列　1 つずつ送ってください ／ Send One Item at a Time
- 74　文字列　一度に送れるのは、ファイルかフォルダを 1 つだけです。 ／ You can send only one file or folder at a time.
- 87　文字列　コピーしています。scp は進み具合を表示しません。 ／ Copying. scp doesn’t show its progress.
- 90　文字列　「…」を送る ／ Send “…”
- 91　文字列　「…」の … へ送ります ／ Sending to … on “…”
- 92　文字列　ゲストに途中までのファイルが残っていることがあります ／ a partial copy may be left in the guest
- 94　文字列　「…」の … に送りました。 ／ Sent to … on “…”.
- 98　文字列　「…」を取り出す ／ Fetch “…”
- 99　文字列　「…」から … へ取り出します ／ Fetching from “…” to …
- 102　文字列　… に取り出しました。 ／ Fetched to ….
- 106　文字列　取り出しを始められませんでした ／ Couldn’t Start Fetching

## GroupAction（Sources/HanaLima/AppModel+GroupRun.swift:36）

- 39　文字列　すべて起動 ／ Start All
- 40　文字列　すべて停止 ／ Stop All
- 41　文字列　すべて休止 ／ Hibernate All

## AppModel（Sources/HanaLima/AppModel+GroupRun.swift:46）

- 150　文字列　見つかりません（削除されたか、作り直されました）。 ／ Not found (deleted, or made again).
- 152　文字列　ほかの処理の最中です。 ／ Busy with another operation.
- 155　文字列　すでに実行中です。 ／ Already running.
- 158　文字列　すでに停止しています。 ／ Already stopped.
- 161　文字列　計画のあとで使い捨てになりました。確かめてから、この仮想マシンだけを停止してください。 ／ It became disposable after the plan was made. Check it, then stop this virtual machine on its own.
- 171　文字列　見つかりません。 ／ Not found.
- 179　文字列　計画のあとで、ほかのネットワークも削除されました。確かめてから、この仮想マシンだけを起動してください。 ／ Since the plan was made, another of its networks was deleted. Check, then start this virtual machine on its own.
- 182　文字列　見つかりません（削除されたか、作り直されました）。 ／ Not found (deleted, or made again).
- 186　文字列　計画のあとで、socket_vmnet と HanaLima の仮想ネットワークの同時使用になりました。確かめてから、この仮想マシンだけを起動してください。 ／ Since the plan was made, starting it would use socket_vmnet and HanaLima virtual networks together. Check, then start this virtual machine on its own.

## AppModel（Sources/HanaLima/AppModel+Groups.swift:8）

- 83　文字列　グループの並びを保存できませんでした ／ Couldn’t Save the Group Order
- 92　文字列　グループの名前を入力してください。 ／ Enter a name for the group.
- 94　文字列　「…」という名前のグループがすでにあります。 ／ A group named “…” already exists.
- 102　文字列　新規グループ ／ New Group
- 121　文字列　グループの名前を変更できませんでした ／ Couldn’t Rename the Group
- 122　文字列　このグループの一括操作が終わってから変更してください。 ／ Rename it after this group’s operation finishes.
- 126　文字列　グループの名前を変更できませんでした ／ Couldn’t Rename the Group
- 130　文字列　グループの名前を変更できませんでした ／ Couldn’t Rename the Group
- 144　文字列　グループを解除できませんでした ／ Couldn’t Ungroup
- 145　文字列　このグループの一括操作が終わってから解除してください。 ／ Ungroup it after this group’s operation finishes.
- 150　文字列　グループを解除できませんでした ／ Couldn’t Ungroup
- 169　文字列　グループへ移動できませんでした ／ Couldn’t Move to the Group
- 211　文字列　「…」の名前を変更しています。終わってからやり直してください。 ／ “…” is being renamed. Try again when it’s done.

## AppModel（Sources/HanaLima/AppModel+GuestClock.swift:5）

- 18　文字列　… 倍 ／ …×
- 31　文字列　一度起動して、最初の起動の準備が終わってから選んでください。 ／ Start the virtual machine once and let its first boot finish before you change this.
- 34　文字列　時計を変えられるのは、Ubuntu と Fedora の仮想マシンだけです。 ／ Only the clocks of Ubuntu and Fedora virtual machines can be changed.
- 37　文字列　休止の状態が残っています。再開するか、保存した状態を捨ててから選んでください。 ／ This virtual machine is hibernated. Resume it or discard the saved state before you change this.

## GuestClockLimit（Sources/HanaLima/AppModel+GuestClock.swift:91）

- 96　文字列　ゲストの時計を変えた仮想マシンは休止できません。 ／ A virtual machine whose clock differs from the Mac’s can’t be hibernated.
- 97　文字列　仮想化方式を変更するには、ゲストの時計の設定を Mac と同じに戻してください。 ／ To change the virtualization type, set the guest’s clock back to the same as the Mac’s.

## AppModel（Sources/HanaLima/AppModel+Hibernate.swift:5）

- 14　文字列　実行中ではありません。 ／ Not running.
- 15　文字列　休止できるのは、HanaLima のドライバーで動く仮想マシンだけです。 ／ Only virtual machines on HanaLima’s driver can hibernate.
- 20　文字列　使い捨ての仮想マシンは休止できません（停止すると変更を捨てるため）。 ／ A disposable virtual machine can’t hibernate (stopping it discards its changes).
- 21　文字列　起動の完了を待っています。 ／ Waiting for the start to finish.
- 22　文字列　処理中は休止できません。 ／ Can’t hibernate while an operation is in progress.
- 56　文字列　… の休止に失敗しました ／ Couldn’t hibernate …
- 68　文字列　保存を断られました。この Mac で初めて休止するときは、保存に使う鍵を作るため、Mac の画面のロックを解除しておく必要があります。ロックを解除してから、もう一度休止してください。 ／ Saving was refused. The first time you hibernate on this Mac, its screen must be unlocked so the key for the saved state can be made. Unlock the Mac and hibernate again.
- 86　文字列　保存した状態を削除できませんでした ／ Couldn’t delete the saved state
- 106　文字列　保存した状態から再開できませんでした。休止したあとに設定やディスクを変えた場合は、元に戻すと再開できることがあります。保存した状態を捨てて起動すると、休止したときのメモリの内容（動いていたプログラムなど）は失われます。 ／ The VM couldn’t resume from its saved state. If you changed its settings or disks after hibernating, changing them back may let it resume. If you discard the saved state and start, the memory at the time of hibernation (running programs and so on) is lost.
- 114　文字列　休止したときのメモリの内容（動いていたプログラムなど）は失われます。ディスクはそのままで、次の起動は電源を切ったあとの起動と同じになります。 ／ The memory at the time of hibernation (running programs and so on) is lost. The disk stays as it is, and the next start is like a start after a power cut.

## MapCheckBlock（Sources/HanaLima/AppModel+MapChecks.swift:55）

- 61　文字列　見つかりません ／ Not found
- 62　文字列　休止中 ／ Hibernated
- 63　文字列　停止中 ／ Stopping
- 64　文字列　一時停止中 ／ Paused
- 65　文字列　処理中 ／ Busy
- 66　文字列　起動中 ／ Starting

## AppModel（Sources/HanaLima/AppModel+Networks.swift:7）

- 20　文字列　ネットワーク設定を読み込めませんでした ／ Couldn't Load Network Settings
- 29　文字列　ヘルパーの配置に失敗しました: … ／ Couldn't install the helper: …
- 41　文字列　仮想ネットワークの準備で問題が発生しました ／ Problem Setting Up Virtual Networks
- 125　文字列　「…」は既にあります。 ／ “…” already exists.
- 126　文字列　「…」は、編集しているあいだに変更されたか、削除されました。開き直してください。 ／ “…” was changed or deleted while you were editing it. Open it again.
- 150　文字列　hanalima-netd がアプリに同梱されていません。scripts/build-app.sh でビルドした HanaLima.app から起動してください。 ／ hanalima-netd is not bundled with the app. Launch the HanaLima.app built by scripts/build-app.sh.
- 172　文字列　ヘルパーが DNS の別名を読み直せませんでした: … ／ The helper couldn’t reload the DNS aliases: …
- 173　文字列　ヘルパーが DNS の別名を読み直せず、いまどちらの別名で答えているかも確かめられませんでした: … ／ The helper couldn’t reload the DNS aliases, and which aliases it answers with now couldn’t be confirmed: …
- 224　文字列　ネットワーク「…」を削除できませんでした ／ Couldn't delete network “…”
- 277　文字列　、 ／ , 
- 277　文字列　「…」 ／ “…”
- 293　文字列　… の NIC が、削除したネットワーク … を指しています。このままでは起動できません。その NIC を設定から外して起動しますか？ ／ A NIC of … points to the deleted network …, so it can't start. Remove that NIC from its settings and start?
- 303　文字列　「…」を再起動できません ／ Can’t Restart “…”

## AppModel（Sources/HanaLima/AppModel+Observation.swift:25）

- 58　文字列　パケットの記録を始められませんでした ／ Couldn’t start recording packets
- 62　文字列　パケットの記録を止められませんでした ／ Couldn’t stop recording packets
- 67　文字列　ミラーを始められませんでした ／ Couldn’t start the mirror
- 71　文字列　ミラーを止められませんでした ／ Couldn’t stop the mirror
- 77　文字列　障害を入れられませんでした ／ Couldn’t Add the Fault
- 82　文字列　障害を外せませんでした ／ Couldn’t Remove the Fault
- 119　文字列　Wireshark で記録を表示できませんでした ／ Couldn’t show the capture in Wireshark

## AppModel（Sources/HanaLima/AppModel+Rename.swift:5）

- 12　文字列　停止すると名前を変更できます。 ／ Stop it to rename it.
- 13　文字列　処理中は名前を変更できません。 ／ Can’t rename while an operation is in progress.
- 16　文字列　処理中は名前を変更できません。 ／ Can’t rename while an operation is in progress.
- 18　文字列　ほかの仮想マシンの名前を変更しています。終わってからやり直してください。 ／ Another virtual machine is being renamed. Try again when it’s done.
- 21　文字列　救出起動かインストールのウインドウを閉じると名前を変更できます。 ／ Close the rescue boot or install window to rename it.
- 23　文字列　休止中は名前を変更できません。起動して再開するか、保存した状態を捨ててください。 ／ Can’t rename while hibernated. Start it to resume, or discard the saved state.
- 25　文字列　救出起動かインストールで動いている間は名前を変更できません。 ／ Can’t rename while it runs for a rescue boot or an install.
- 27　文字列　OS のインストールが終わると名前を変更できます。 ／ You can rename it once the OS is installed.
- 30　文字列　ディスクのある外付けドライブを接続すると名前を変更できます。 ／ Connect the external drive with its disk to rename it.
- 34　文字列　削除を禁止した仮想マシンは名前を変更できません。Lima が名前の変更で削除の禁止を外すためです。概要タブで「削除を禁止」をオフにしてから変更してください。 ／ Virtual machines protected from deletion can’t be renamed, because Lima drops the protection when renaming. Turn off “Prevent Deletion” in the Overview tab first.
- 36　文字列　仮想マシンのフォルダにサブフォルダ「…」があるため、名前を変更できません（Lima が途中で失敗します）。 ／ Can’t rename: the virtual machine’s folder has a subfolder, “…” (Lima would fail partway).
- 38　文字列　休止中は名前を変更できません。起動して再開するか、保存した状態を捨ててください。 ／ Can’t rename while hibernated. Start it to resume, or discard the saved state.
- 40　文字列　macOS のゲストは名前を変更できません。 ／ macOS guests can’t be renamed.
- 42　文字列　lima.yaml の外で定義したネットワークがあるため、名前を変更できません。 ／ Can’t rename: some networks are defined outside lima.yaml.
- 52　文字列　英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。 ／ Use letters, digits, . _ and - (no consecutive symbols; start and end with a letter or digit).
- 53　文字列　大文字と小文字だけを変える名前の変更はできません（Mac のディスクでは同じ名前です）。 ／ You can’t change only the case of the name (the Mac’s disk treats it as the same name).
- 54　文字列　「…」は既に存在します。 ／ “…” already exists.
- 55　文字列　名前が長すぎます。 ／ The name is too long.
- 84　文字列　「…」を「…」に変更しましたが、残りの処理に失敗しました ／ Renamed “…” to “…”, but the rest failed
- 90　文字列　「…」の名前を変更できませんでした ／ Couldn’t rename “…”

## AppModel（Sources/HanaLima/AppModel+Storage.swift:5）

- 40　文字列　キャッシュを削除できませんでした ／ Couldn't Delete the Cache
- 54　文字列　キャッシュを削除できませんでした ／ Couldn't Delete the Cache
- 67　文字列　このデータは、いまは仮想マシンが使っています。 ／ A virtual machine uses this data now.
- 72　文字列　削除できませんでした ／ Couldn’t Delete

## AppModel（Sources/HanaLima/AppModel+USB.swift:10）

- 114　文字列　USB 機器の振り分けを保存できませんでした ／ Couldn’t Save the USB Device Routing

## Taken（Sources/HanaLima/AppModel+USB.swift:271）

- 294　文字列　…（…） ／ … (…)
- 295　文字列　「…」の機器（応答しないので確かめられません） ／ devices of “…” (it doesn’t answer, so this can’t be checked)

## USBRoutesRefusal（Sources/HanaLima/AppModel+USB.swift:316）

- 334　文字列　「…」が前のバージョンの HanaLima で起動したまま動いています。その仮想マシンを停止するまで、振り分けは変えられません。 ／ “…” is still running from an earlier version of HanaLima. The routing can’t be changed until that VM stops.
- 335　文字列　「…」のドライバーが応答しないので、前のバージョンの HanaLima で起動したものか確かめられません。しばらくしてからもう一度選んでください。 ／ The driver of “…” isn’t responding, so HanaLima can’t check whether an earlier version started it. Try again in a moment.
- 336　文字列　振り分けの設定を読めません（…）。 ／ The routing settings can’t be read (…).
- 337　文字列　ほかの変更と重なりました。もう一度選んでください。 ／ Another change came first. Choose again.
- 338　文字列　この規則に当たる機器がほかにもつながっています。見分け方を変えてください。 ／ Another connected device matches this rule. Identify the devices another way.
- 339　文字列　機器がつなぎ直されました。もう一度選んでください。 ／ The device was connected again. Choose again.
- 340　文字列　応答しないドライバーがあり、同じシリアル番号の機器をすべて確かめられません。しばらくしてからもう一度選んでください。 ／ A driver isn’t responding, so not every device with this serial number can be checked. Try again in a moment.
- 341　文字列　同じシリアル番号の機器のなかに、挿したポートで見分けられないものがあります。 ／ Some of the devices with this serial number can’t be identified by their port.
- 342　文字列　同じシリアル番号の機器がほかにもつながっています。見分け方を「挿したポート」にしてください。 ／ Another device with the same serial number is connected. Identify them by “Port”.
- 343　文字列　この機器は、選んだ見分け方では見分けられません。 ／ This device can’t be identified that way.

## AppModel（Sources/HanaLima/AppModel+Wireless.swift:7）

- 28　文字列　無線 LAN の準備で問題が発生しました ／ Problem Setting Up Wi-Fi Networks
- 65　文字列　アプリに同梱したヘルパーが見つかりません。 ／ The helper that comes with the app is missing.
- 73　文字列　無線 LAN「…」を削除できませんでした ／ Couldn’t Delete the Wi-Fi Network “…”
- 81　文字列　処理中は変更できません。 ／ This can’t be changed while an operation is in progress.
- 82　文字列　休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。 ／ This can’t be changed while the virtual machine is hibernated. Resume and stop it, or discard the saved state.
- 83　文字列　仮想マシンを停止すると変更できます。 ／ Stop the virtual machine to change this.
- 97　文字列　アプリに同梱したヘルパーが見つかりません。 ／ The helper that comes with the app is missing.
- 116　文字列　この名前は使えません。空白だけの名前、「-」で始まる名前、UUID の形の名前は付けられません。 ／ This name can’t be used. A name can’t be blank, start with “-”, or look like a UUID.
- 117　文字列　「…」という無線 LAN が、すでにあります。 ／ There is already a Wi-Fi network named “…”.
- 118　文字列　この無線 LAN は、もうありません。 ／ This Wi-Fi network no longer exists.
- 119　文字列　仮想マシン「…」がありません。 ／ There is no VM named “…”.
- 120　文字列　無線 LAN につなげるのは、HanaLima のドライバーで動く仮想マシンだけです。 ／ Only VMs that use HanaLima’s driver can connect to a Wi-Fi network.
- 121　文字列　無線 LAN につなげるのは、Linux の仮想マシンだけです。 ／ Only Linux VMs can connect to a Wi-Fi network.
- 122　文字列　仮想マシンを停止すると変更できます。 ／ Stop the virtual machine to change this.
- 123　文字列　休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。 ／ This can’t be changed while the virtual machine is hibernated. Resume and stop it, or discard the saved state.
- 124　文字列　仮想マシン「…」は、この無線 LAN につながっていません。 ／ The virtual machine “…” isn’t connected to this Wi-Fi network.
- 125　文字列　仮想マシンの状態が変わりました。設定を確認してください。 ／ The virtual machine’s state changed. Check its settings.
- 126　文字列　Lima の _config/default.yaml か _config/override.yaml が、無線 LAN の設定を決めています。HanaLima からは変更できません。 ／ Lima’s _config/default.yaml or _config/override.yaml decides the Wi-Fi setting. HanaLima can’t change it.
- 127　文字列　「…」と「…」の無線の NIC が同じです（片方は複製です）。片方を無線 LAN から外して、つなぎ直してください。 ／ “…” and “…” have the same Wi-Fi NIC (one is a copy). Disconnect one of them from the Wi-Fi network and connect it again.
- 128　文字列　減衰には …〜… dB の数を入力してください。 ／ Enter a loss from … to … dB.
- 129　文字列　仮想マシン「…」の設定を読み取れないので、この無線 LAN を使っているかどうかを確かめられません。 ／ The settings of the VM “…” can’t be read, so HanaLima can’t tell whether it uses this Wi-Fi network.
- 130　文字列　次の仮想マシンがつながっています: …。それぞれの設定で無線 LAN から外すと、削除できます。 ／ These VMs are connected: …. Disconnect each of them from the Wi-Fi network in its settings first.
- 131　文字列　動いているヘルパーが古いバージョンなので、シナリオを使えません。つないだ仮想マシンをすべて止めて約 10 分たつと、新しいヘルパーに替わります。 ／ The running helper is an older version, which has no scenarios. It is replaced about 10 minutes after all connected virtual machines are stopped.
- 132　文字列　シナリオの実行中です。終わるのを待つか、シナリオを中止してください。 ／ A scenario is running. Wait until it is over, or cancel it.
- 133　文字列　シナリオは、もう終わっています。 ／ The scenario is already over.

## RadioLimit（Sources/HanaLima/AppModel+Wireless.swift:139）

- 144　文字列　無線 LAN につないだ仮想マシンは休止できません。 ／ A VM connected to a Wi-Fi network can’t hibernate.
- 145　文字列　仮想化方式を変更するには、無線 LAN から外してください。 ／ To change the VM type, disconnect the VM from the Wi-Fi network.

## Kind（Sources/HanaLima/AppModel.swift:9）

- 24　文字列　作成 ／ Create
- 25　文字列　起動 ／ Start
- 26　文字列　停止 ／ Stop
- 27　文字列　再起動 ／ Restart
- 28　文字列　削除 ／ Delete
- 29　文字列　設定変更 ／ Change Settings
- 30　文字列　スナップショット作成 ／ Create Snapshot
- 31　文字列　スナップショットの復元 ／ Restore Snapshot
- 32　文字列　スナップショット削除 ／ Delete Snapshot
- 33　文字列　ディスクの移動 ／ Move Disk
- 34　文字列　ディスクを内蔵に戻す処理 ／ Move Disk Back
- 35　文字列　ディスクの独立 ／ Giving the disk its own copy
- 36　文字列　複製 ／ Copy
- 37　文字列　インストール ／ Install
- 38　文字列　救出起動 ／ Rescue Boot
- 39　文字列　スクリプトの実行 ／ Run a Script
- 40　文字列　一時停止 ／ Pause
- 41　文字列　再開 ／ Resume
- 42　文字列　休止 ／ Hibernate
- 43　文字列　名前の変更 ／ Rename
- 44　文字列　ファイルの転送 ／ Transfer Files
- 45　文字列　仮想マシンの書き出し ／ export
- 46　文字列　仮想マシンの読み込み ／ import
- 54　文字列　作成中 ／ Creating
- 55　文字列　起動中 ／ Starting
- 56　文字列　停止中 ／ Stopping
- 57　文字列　再起動中 ／ Restarting
- 58　文字列　削除中 ／ Deleting
- 59　文字列　設定変更中 ／ Saving settings
- 60　文字列　スナップショット作成中 ／ Creating snapshot
- 61　文字列　スナップショットの復元中 ／ Restoring snapshot
- 62　文字列　スナップショット削除中 ／ Deleting snapshot
- 63　文字列　ディスクを移動中 ／ Moving the disk
- 64　文字列　ディスクを内蔵に戻しています ／ Moving the disk back
- 65　文字列　ディスクを独立させています ／ Giving the disk its own copy
- 66　文字列　複製中 ／ Copying
- 67　文字列　インストール中 ／ Installing
- 68　文字列　救出起動中 ／ Rescue booting
- 69　文字列　スクリプトを実行中 ／ Running a script
- 70　文字列　一時停止しています ／ Pausing
- 71　文字列　再開しています ／ Resuming
- 72　文字列　休止しています ／ Hibernating
- 73　文字列　名前を変更中 ／ Renaming
- 74　文字列　ファイルを転送中 ／ Transferring files
- 75　文字列　書き出し中 ／ Exporting
- 76　文字列　読み込み中 ／ Importing

## AppModel（Sources/HanaLima/AppModel.swift:125）

- 519　文字列　一時停止中 ／ Paused
- 520　文字列　休止中 ／ Hibernated
- 521　文字列　起動処理中 ／ Booting
- 522　文字列　作成中 ／ Creating
- 691　文字列　作成の準備ができませんでした ／ Couldn’t Prepare the Creation
- 727　文字列　共有フォルダ: … ／ Shared folder: …
- 728　文字列　NIC: …
- 729　文字列　NIC 0（Mac の 127.0.0.1、LAN、インターネットに届きます） ／ NIC 0 (reaches the Mac’s 127.0.0.1, the LAN and the internet)
- 730　文字列　設定を読めないので、確かめられません ／ its settings can’t be read, so this couldn’t be checked
- 733　文字列　「…」は、選んだとおりに切り離されていません ／ “…” Isn’t as Isolated as You Chose
- 734　文字列　作成画面で外したものが付いているので、起動しませんでした。 … Lima の共通設定（_config の default.yaml と override.yaml）を確かめ、設定タブで外してから起動してください。 ／ Things you left out when creating it are attached, so it wasn’t started. … Check Lima’s shared settings (default.yaml and override.yaml in _config), remove them in the Settings tab, then start it.
- 773　文字列　「…」を再起動できません ／ Can’t Restart “…”
- 817　文字列　スナップショット「…」を作成できませんでした ／ Couldn't create snapshot “…”
- 818　文字列　limactl はエラーを返しませんでしたが、一覧に見つかりません。ログタブの「コマンド出力」を確認してください。 ／ limactl reported no error, but the snapshot isn't in the list. Check “Command Output” in the Log tab.
- 842　文字列　HanaLima のドライバーで動く仮想マシンをログイン時に起動するには、HanaLima を「アプリケーション」フォルダに入れて開いてください。 ／ To start a virtual machine on HanaLima’s driver at login, move HanaLima to the Applications folder and open it.
- 848　文字列　「…」の自動起動を有効にできませんでした ／ Couldn't turn on start at login for “…”
- 858　文字列　「…」の自動起動を有効にできませんでした ／ Couldn't turn on start at login for “…”
- 859　文字列　「…」の自動起動を無効にできませんでした ／ Couldn't turn off start at login for “…”
- 869　文字列　処理中は削除の禁止を切り替えられません。 ／ Deletion protection can’t be changed while an operation is in progress.
- 880　文字列　「…」の削除を禁止できませんでした ／ Couldn’t prevent deleting “…”
- 881　文字列　「…」の削除の禁止を外せませんでした ／ Couldn’t allow deleting “…”
- 952　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 958　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 963　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 968　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 973　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 977　文字列　… の設定を保存できません ／ Can’t Save the Settings of …
- 985　文字列　ディスク「…」の作成 ／ Creating disk “…”
- 990　文字列　ディスク「…」のサイズ変更 ／ Resizing disk “…”
- 995　文字列　ディスク「…」の削除 ／ Deleting disk “…”
- 1006　文字列　…に失敗しました ／ … failed
- 1048　文字列　処理中です。 ／ Busy.
- 1088　文字列　起動の途中で仮想マシンが止まりました。 ／ The virtual machine stopped while it was starting.
- 1092　文字列　利用者が起動を中止しました。 ／ The start was ended by the user.
- 1099　文字列　… の…に失敗しました ／ …: … failed

## BoardMonitor（Sources/HanaLima/Board/BoardMonitor.swift:7）

- 124　文字列　できませんでした。仮想マシンの状態が変わっています。 ／ That didn’t work. The virtual machine’s state has changed.
- 126　文字列　操作が届いたか確かめられませんでした。いまの状態を見てください。 ／ Couldn’t confirm that the command arrived. Check the current state.
- 173　文字列　変更できませんでした。仮想マシンか線の状態が変わっています。 ／ The value couldn’t be changed. The state of the virtual machine or the line has changed.
- 175　文字列　変更が届いたか確かめられませんでした。いまの値を見てください。 ／ It’s not clear whether the change arrived. Check the current value.

## AppDelegate（Sources/HanaLima/HanaLimaApp.swift:144）

- 174　文字列　AI のジョブが実行中です ／ AI Jobs Are Running
- 175　文字列　終了すると、次のジョブは中断されます: …。途中の作業（起動中の仮想マシンなど）は続くことがありますが、ジョブとしては再開しません。 ／ Quitting interrupts these jobs: …. Work already under way (a virtual machine starting, say) may carry on, but the jobs won’t resume.
- 176　文字列　終了しない ／ Don’t Quit
- 177　文字列　終了する ／ Quit

## AppModel（Sources/HanaLima/Install/AppModel+Install.swift:4）

- 79　文字列　NIC 0 を外せませんでした。Lima の共通設定（_config の default.yaml と override.yaml）の vmOpts.hanalima を確かめてください。 ／ NIC 0 couldn’t be removed. Check vmOpts.hanalima in Lima’s shared settings (default.yaml and override.yaml in _config).
- 85　文字列　隔離の準備中は再起動できません。停止して NIC 0 が外れてから、起動してください。 ／ The VM can’t be restarted while it is being prepared for isolation. Stop it, and start it once NIC 0 has been removed.
- 96　文字列　隔離の準備中は、仮想化方式を変更できません（VZ（Lima）では NIC 0 を外せません）。 ／ The virtualization type can’t be changed while the VM is being prepared for isolation (VZ (Lima) can’t leave NIC 0 out).
- 97　文字列　隔離した仮想マシンの仮想化方式は変更できません（VZ（Lima）では NIC 0 を外せません）。変更するには、先に NIC 0 を付けて保存してください。 ／ The virtualization type of an isolated VM can’t be changed (VZ (Lima) can’t leave NIC 0 out). To change it, first turn NIC 0 on and save.

## HostedProcess（Sources/HanaLima/Install/HostedProcess.swift:13）

- 44　文字列　このビルドには HanaLima のドライバーが入っていません。 ／ This build doesn't include HanaLima's driver.
- 115　文字列　ドライバーが終了しました（終了コード …）。… ／ The driver exited (code …). …

## AppModel（Sources/HanaLima/Install/InstallSession.swift:68）

- 107　文字列　記録を保存できませんでした ／ Couldn’t Save the Record

## AppModel（Sources/HanaLima/MCP/AppModel+AgentReach.swift:5）

- 16　文字列　Mac のフォルダを共有しています（…、書き込み可） ／ it shares a Mac folder (…, writable)
- 17　文字列　Mac のフォルダを共有しています（…、読み取り専用） ／ it shares a Mac folder (…, read-only)
- 18　文字列　設定を読めないので、確かめられません ／ its settings can’t be read, so this couldn’t be checked
- 19　文字列　AI が付けていない NIC があります（…） ／ it has a NIC that AI didn’t add (…)
- 20　文字列　AI が外した NIC 0 が付いています ／ NIC 0, which AI had removed, is attached
- 21　文字列　AI が作っていない無線 LAN につながっています ／ it is on a Wi-Fi network that AI didn’t make

## VMJobs（Sources/HanaLima/MCP/VMJobs.swift:16）

- 359　文字列　この依頼はもう終わっています。 ／ This request has already ended.
- 361　文字列　前の取り出しが終わるまで待ってください。 ／ Wait until the previous fetch finishes.
- 363　文字列　仮想マシンが依頼のときと変わりました。 ／ The virtual machine has changed since the request.
- 365　文字列　この依頼はもう終わっています。 ／ This request has already ended.
- 386　文字列　開始できませんでした。 ／ Couldn’t start.

## AppModel（Sources/HanaLima/Rescue/AppModel+Rescue.swift:4）

- 10　文字列　まだ作成中です。 ／ It is still being created.
- 11　文字列　救出起動は VZ の仮想マシンだけで使えます。 ／ Rescue boot works only with VZ virtual machines.
- 12　文字列　macOS のゲストは救出起動できません。 ／ macOS guests can’t be rescue-booted.
- 13　文字列　停止してから救出起動してください。 ／ Stop the VM before a rescue boot.
- 15　文字列　使い捨ての仮想マシンは救出起動できません。使い捨てモードをオフにしてから使えます。 ／ A disposable virtual machine can’t use a rescue boot. Turn disposable mode off first.
- 16　文字列　操作中です。 ／ An operation is in progress.
- 17　文字列　OS のインストールが終わると使えます。 ／ Available once the OS is installed.
- 18　文字列　休止中は救出起動できません。保存した状態を捨ててから使えます。 ／ A hibernated VM can’t be rescue-booted. Discard the saved state first.
- 19　文字列　「…」とディスクを共有しているため起動できません。 ／ It shares its disk with “…”, so it can’t be booted.
- 21　文字列　ディスクの保存先が見つかりません。 ／ The disk’s location can’t be found.
- 23　文字列　「…」を救出起動中です。 ／ “…” is in a rescue boot.
- 38　文字列　「…」を救出起動できません ／ Can’t Rescue-Boot “…”

## AppModel（Sources/HanaLima/Support/AppModel+Ansible.swift:7）

- 48　文字列　Ansible のインベントリを書けませんでした ／ Could Not Write the Ansible Inventory

## InstanceStatus（Sources/HanaLima/Support/Formatting.swift:38）

- 41　文字列　実行中 ／ Running
- 42　文字列　停止 ／ Stopped
- 43　文字列　異常 ／ Broken
- 44　文字列　インストール中 ／ Installing
- 45　文字列　未初期化 ／ Uninitialized
- 46　文字列　不明 ／ Unknown

## UpdateController（Sources/HanaLima/Update/UpdateController.swift:10）

- 50　文字列　このビルドは Developer ID で署名されていないので、自分で入れ替えられません。 ／ This build isn’t signed with Developer ID, so it can’t replace itself.
- 53　文字列　「アプリケーション」フォルダにある HanaLima だけが、自分で入れ替えられます。 ／ Only a HanaLima in the Applications folder can replace itself.
- 55　文字列　「…」に書き込む権限がないので、自分で入れ替えられません。管理者のアカウントで入れ替えてください。 ／ HanaLima can’t replace itself because you don’t have permission to write to “…”. Update it from an administrator account.
- 71　文字列　このアプリのバージョン（…）を読めません。 ／ This app’s version (…) can’t be read.
- 78　文字列　GitHub で公開中のバージョンを確かめられませんでした。 ／ The released version couldn’t be checked on GitHub.
- 105　文字列　「…」が HanaLima のドライバーで動いています。 ／ “…” is running on HanaLima’s driver.
- 106　文字列　「…」の救出起動が動いています。 ／ The rescue boot of “…” is running.
- 107　文字列　「…」のインストールが動いています。 ／ The installation of “…” is running.
- 109　文字列　HanaLima のドライバーが動いています（ターミナルから起動した仮想マシンなど）。 ／ HanaLima’s driver is running (a virtual machine started from Terminal, for example).
- 112　文字列　「…」で処理をしています。 ／ An operation is in progress on “…”.
- 114　文字列　ディスクかイメージのキャッシュの処理をしています。 ／ A disk or image cache operation is in progress.
- 115　文字列　グループの一括操作が動いています。 ／ A group operation is running.
- 116　文字列　AI のジョブが実行中です。 ／ An AI job is running.
- 146　文字列　DMG をダウンロードできませんでした。 ／ The DMG couldn’t be downloaded.
- 155　文字列　ダウンロードした DMG が、公開されたものと一致しないか、署名と公証を確かめられません。 ／ The downloaded DMG doesn’t match the release, or its signature and notarization couldn’t be confirmed.
- 159　文字列　ダウンロードした DMG を開けませんでした。 ／ The downloaded disk image couldn’t be opened.
- 163　文字列　DMG の中に HanaLima が見つかりません。 ／ The disk image doesn’t contain HanaLima.
- 166　文字列　DMG の中の HanaLima の署名かバージョンを確かめられません。 ／ The signature or version of the HanaLima in the DMG couldn’t be confirmed.
- 171　文字列　新しい HanaLima を「アプリケーション」フォルダに用意できませんでした。 ／ The new HanaLima couldn’t be prepared in the Applications folder.
- 175　文字列　新しい HanaLima を「アプリケーション」フォルダに用意できませんでした。 ／ The new HanaLima couldn’t be prepared in the Applications folder.
- 274　文字列　HanaLima を入れ替えられませんでした。今のバージョンのまま動いています。 ／ HanaLima couldn’t be replaced. The current version keeps running.

## LossScenario（Sources/HanaLima/Wireless/WirelessScenarioSection.swift:243）

- 246　文字列　… 番目の組の … 番目の点:  ／ Pair …, point …: 
- 247　文字列　… 番目の組:  ／ Pair …: 
- 257　文字列　YAML を読めません: … ／ Can’t read the YAML: …
- 258　文字列　1 MiB より長いシナリオは使えません。 ／ A scenario can’t be longer than 1 MiB.
- 259　文字列　「&」と「*」は、コメントの中でも使えません。 ／ “&” and “*” can’t be used, not even in comments.
- 260　文字列　tracks に、組を 1 つ以上書いてください。 ／ Give tracks a list of at least one pair.
- 261　文字列　… の項目を書いてください。 ／ Write the key ….
- 262　文字列　「…」という項目はありません。 ／ There is no key “…”.
- 263　文字列　between: [仮想マシン, 仮想マシン] か、from: 仮想マシン と to: 仮想マシン のどちらかを書いてください。 ／ Write either between: [VM, VM] or from: VM and to: VM.
- 264　文字列　loss に、[秒, 減衰（dB）] の点を並べてください。 ／ Give loss a list of points, each [seconds, loss in dB].
- 265　文字列　[秒, 減衰（dB）] の形で書いてください。 ／ Write it as [seconds, loss in dB].
- 266　文字列　秒は 12 や 12.5 のように、0.1 秒の単位で書いてください（いまは …）。 ／ Write the seconds like 12 or 12.5, in steps of 0.1 (now it is …).
- 267　文字列　減衰は 80 や 80.5 のように書いてください（いまは …）。 ／ Write the loss like 80 or 80.5 (now it is …).
- 268　文字列　減衰には …〜… dB の数を入力してください。 ／ Enter a loss from … to … dB.
- 269　文字列　点は、全部で … 個までです。 ／ There can be at most … points in all.
- 270　文字列　違う仮想マシンを 2 台書いてください。 ／ Write two different virtual machines.
- 271　文字列　同じ向きが、前の組にもあります。 ／ An earlier pair has the same direction.
- 272　文字列　最初の点は 0 秒にしてください。 ／ The first point must be at 0 seconds.
- 273　文字列　前の点より早い時刻です。 ／ This is earlier than the point before.
- 274　文字列　同じ時刻に書ける点は 2 つまでです。 ／ There can be at most two points at the same time.
- 275　文字列　0 秒より後の点を書いてください。 ／ Write a point later than 0 seconds.
- 276　文字列　seed には 0〜… の整数を書いてください（いまは …）。 ／ seed must be a whole number from 0 to … (now …).
- 277　文字列　variation には …〜… dB の数を書いてください（いまは …）。 ／ variation must be a number from … to … dB (now …).
- 278　文字列　interval には 0.1〜60 秒を、0.1 秒の単位で書いてください（いまは …）。 ／ interval must be from 0.1 to 60 seconds in steps of 0.1 (now …).
- 279　文字列　interval を書くときは、variation も書いてください。 ／ interval needs a variation.

## WirelessText（Sources/HanaLima/Wireless/WirelessWindow.swift:288）

- 294　文字列　… 秒 ／ … s
- 299　文字列　… 秒 / … 秒 ／ … of … s
- 310　文字列　…・規格は不明 ／ …, standard unknown
- 311　文字列　…・… ／ …, …
- 315　文字列　…・… MHz 幅 ／ …, … MHz wide

## DiskSnapshot（Sources/LimaKit/DiskSnapshot.swift:14）

- 80　文字列　ディスクが見つかりません。 ／ The disk can’t be found.
- 94　文字列　スナップショットの名前が長すぎます。 ／ The snapshot’s name is too long.
- 157　文字列　ファイルを置き換えられませんでした: … ／ Couldn’t replace the file: …
- 172　文字列　ディスクが見つかりません。 ／ The disk can’t be found.
- 209　文字列　APFS のクローンを作れませんでした（…）。ディスクのあるボリュームが APFS でない可能性があります。 ／ Couldn’t make an APFS clone (…). The volume with the disk may not be APFS.

## ExternalDisk（Sources/LimaKit/ExternalDisk.swift:41）

- 83　文字列　外部のディスクが見つかりません。 ／ The external disk can't be found.
- 90　文字列　ディスクが見つかりません。 ／ The disk can’t be found.
- 95　文字列　… を開けないか、この仮想マシンのディスクとして登録したものと違います。同じ名前の別のドライブがつながっているか、ドライブの中身が変えられた可能性があります。 ／ … can’t be opened, or isn’t the disk registered for this virtual machine. Another drive with the same name may be connected, or the drive’s contents may have been changed.
- 202　文字列　登録できるのは、「disk」という名前のファイルだけです（…）。 ／ Only a file named “disk” can be registered (…).
- 206　文字列　… は、通常のファイルとして開けません。 ／ … can’t be opened as a regular file.
- 210　文字列　このディスクは「…」のものです。 ／ This disk belongs to “…”.
- 340　文字列　移動できるディスクがありません。 ／ There's no disk to move.
- 345　文字列　移動先に「…」が既にあります。 ／ “…” already exists at the destination.
- 379　文字列　ディスクを戻せませんでした: … ／ Couldn't move the disk back: …
- 390　文字列　外部のディスクが見つかりません。 ／ The external disk can't be found.
- 406　文字列　「…」が既にあります。 ／ “…” already exists.
- 440　文字列　コピーしているあいだに、保存先が変わりました。保存先のフォルダが、同じドライブの上の本物のフォルダ（シンボリックリンクでないもの）であることを確かめてください。 ／ The destination changed during the copy. Check that the destination folder is a real folder on the same drive, not a symbolic link.
- 472　文字列　ディスクをリンクに置き換えられませんでした: … ／ Couldn't replace the disk with a link: …
- 525　文字列　コピーに失敗しました: … ／ Copy failed: …

## is（Sources/LimaKit/ExternalDisk.swift:527）

- 530　文字列　コピーしたディスクのサイズが元と一致しません。 ／ The copied disk's size doesn't match the original.

## FetchStage（Sources/LimaKit/FetchStage.swift:7）

- 23　文字列　指定したものと違う名前のファイルが届いたので、保存しませんでした。 ／ A file with a different name than requested arrived, so it wasn’t saved.
- 33　文字列　保存先に「…」がすでにあります。別の保存先を選ぶか、先に移動してください。 ／ “…” already exists at the destination. Choose another destination or move it first.
- 34　文字列　保存先へ移せませんでした: … ／ Couldn’t move it to the destination: …

## FileTransfer（Sources/LimaKit/FileTransfer.swift:6）

- 231　文字列　ゲストの応答を読み取れませんでした。 ／ The guest’s answer couldn’t be read.

## InstallerFixup（Sources/LimaKit/InstallerFixup.swift:7）

- 85　文字列　仕上げ用の ISO を作れませんでした: … ／ Couldn’t make the fix-up ISO: …

## InstanceRename（Sources/LimaKit/InstanceRename.swift:11）

- 96　文字列　lima.yaml の外で定義したネットワークがあるため、名前を変更できません。 ／ Can’t rename: some networks are defined outside lima.yaml.

## ProvisionConfig（Sources/LimaKit/Models/InstanceConfig.swift:362）

- 436　文字列　（パス未設定） ／ (no path)
- 441　文字列　（空のスクリプト） ／ (empty script)

## LimaTemplate（Sources/LimaKit/Models/LimaTemplate.swift:9）

- 51　文字列　標準（…） ／ Default (…)
- 53　文字列　標準 ／ Default
- 57　文字列　Ubuntu LTS（最新: …） ／ Ubuntu LTS (Latest: …)
- 59　文字列　Ubuntu LTS（最新） ／ Ubuntu LTS (Latest)
- 63　文字列　…（最新: …） ／ … (Latest: …)
- 64　文字列　…（最新） ／ … (Latest)

## TemplateCatalog（Sources/LimaKit/Models/LimaTemplate.swift:89）

- 170　文字列　Alpine（ISO 起動） ／ Alpine (ISO Boot)
- 173　文字列　Docker（rootful） ／ Docker (rootful)
- 175　文字列　Podman（rootful） ／ Podman (rootful)
- 178　文字列　Kubernetes（kubeadm） ／ Kubernetes (kubeadm)
- 181　文字列　Apptainer（rootful） ／ Apptainer (rootful)
- 183　文字列　Homebrew（Linux） ／ Homebrew (Linux)
- 184　文字列　Homebrew（macOS） ／ Homebrew (macOS)
- 193　文字列　Ubuntu（開発中） ／ Ubuntu (Development)
- 216　文字列　よく使う ／ Popular
- 226　文字列　コンテナと開発ツール ／ Containers & Developer Tools
- 228　文字列　その他 ／ Other
- 229　文字列　試験的 ／ Experimental

## LaunchAgentManager（Sources/NetworkKit/LaunchAgentManager.swift:7）

- 106　文字列　launchctl bootstrap に失敗しました: … ／ launchctl bootstrap failed: …
- 115　文字列　launchd がソケット … を作成しませんでした ／ launchd did not create the socket …

## Conflict（Sources/NetworkKit/NetworkConflict.swift:20）

- 33　文字列　「…」自身の NIC で ／ On “…”'s own NICs
- 33　文字列　実行中の VM（…）と ／ Together with running VMs (…)
- 34　文字列　…、socket_vmnet のネットワーク（…）と HanaLima の仮想ネットワーク（…）が同時に使われます。HanaLima はこの組み合わせで動作を確認していますが、macOS の不具合（FB25122122）により、ほかの仮想化ツールが vmnet のネットワークを使い回すと、ブリッジの通信や Mac 本体の IPv4 接続が切れることがあります。その場合は VM を止めて、システム設定で DHCP リースを更新するか Mac を再起動してください。 ／ …, socket_vmnet networks (…) and HanaLima virtual networks (…) will be used at the same time. HanaLima has been tested with this combination, but because of a macOS bug (FB25122122), if another virtualization tool reuses a vmnet network, the bridge or your Mac's own IPv4 connection can drop. If that happens, stop the VMs and renew the DHCP lease in System Settings, or restart your Mac.

## VirtualNetwork（Sources/NetworkKit/VirtualNetwork.swift:5）

- 181　文字列　ホストオンリー ／ Host-only
- 182　文字列　ブリッジ ／ Bridge
- 183　文字列　ゲスト専用 ／ Guest-only
- 184　文字列　ゲスト専用（L2） ／ Guest-only (L2)
- 191　文字列　…（ブリッジ …） ／ … (bridge …)
- 192　文字列　…（…） ／ … (…)
- 193　文字列　…（… …） ／ … (… …)
- 237　文字列　Lima のユーザーモードネットワーク ／ Lima's user-mode network
- 238　文字列　vzNAT（macOS の既定 NAT） ／ vzNAT (macOS default NAT)
- 239　文字列　Lima の user-v2 ネットワーク ／ Lima's user-v2 network
- 240　文字列　Lima の shared ネットワーク ／ Lima's shared network
- 241　文字列　Lima の host ネットワーク ／ Lima's host network
- 259　文字列　ネットワーク「…」 ／ network “…”
- 279　文字列　別名は … 個までにしてください。 ／ Use at most … aliases.
- 285　文字列　名前「…」が重複しています。 ／ The name “…” is used twice.
- 288　文字列　「…」は名前として使えません（英数字とハイフンのラベルを「.」でつなぎます。例: api.example.test）。 ／ “…” can’t be used as a name (labels of letters, digits and hyphens joined by “.”, e.g. api.example.test).
- 291　文字列　MAC アドレス「…」が正しくありません。 ／ “…” is not a valid MAC address.
- 315　文字列　DHCP サーバーのアドレスとプレフィックス長を先に正しくしてください。 ／ Fix the DHCP server address and the prefix length first.
- 318　文字列　開始と終了の両方を入れてください（両方とも空欄ならサブネット全体から配ります）。 ／ Enter both the start and the end (leave both blank to use the whole subnet).
- 323　文字列　「…」は … の中のアドレスにしてください。 ／ “…” must be an address in ….
- 327　文字列　開始は終了より前のアドレスにしてください。 ／ The start must come before the end.
- 329　文字列　DHCP サーバー・ルーター・固定 IP のほかに、配れるアドレスがありません。 ／ No address is left to hand out besides the DHCP server, the router, and the fixed IPs.
- 351　文字列　MAC アドレス「…」が正しくありません。 ／ “…” is not a valid MAC address.
- 355　文字列　IP アドレス「…」が正しくありません。 ／ “…” is not a valid IP address.
- 359　文字列　… は … の中で、ゲートウェイ以外のアドレスにしてください。 ／ … must be inside … and not the gateway.
- 361　文字列　MAC アドレス … が重複しています。 ／ MAC address … is used more than once.
- 362　文字列　IP アドレス … が重複しています。 ／ IP address … is used more than once.

## ValidationError（Sources/NetworkKit/VirtualNetwork.swift:203）

- 219　文字列　名前は英小文字・数字・ハイフンで 1〜24 文字、先頭は英小文字にしてください。 ／ Use 1–24 lowercase letters, digits or hyphens, starting with a letter.
- 220　文字列　同じ名前のネットワークが既にあります。 ／ A network with this name already exists.
- 221　文字列　ゲートウェイの IPv4 アドレスが正しくありません。 ／ The gateway is not a valid IPv4 address.
- 222　文字列　ゲートウェイにネットワークアドレスやブロードキャストアドレスは使えません（例: 192.168.200.1）。 ／ The gateway can't be the network or broadcast address (e.g. use 192.168.200.1).
- 223　文字列　プレフィックス長は /…〜/… にしてください。 ／ Use a prefix length from /… to /….
- 224　文字列　プライベートアドレス（10/8, 172.16/12, 192.168/16）の範囲にしてください。 ／ Use a private address range (10/8, 172.16/12, 192.168/16).
- 225　文字列　… とアドレス範囲が重なっています。 ／ The address range overlaps with ….
- 226　文字列　固定 IP: … ／ Fixed IP: …
- 227　文字列　ブリッジするインターフェースを選んでください。 ／ Choose an interface to bridge to.
- 228　文字列　ルーターは、このサブネットの中で DHCP サーバー以外のアドレスにしてください（空欄なら経路を配りません）。 ／ The router must be an address in this subnet other than the DHCP server (leave it empty to hand out no route).
- 229　文字列　DHCP で配る範囲: … ／ DHCP range: …
- 230　文字列　DNS の別名: … ／ DNS alias: …

