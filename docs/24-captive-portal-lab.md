# キャプティブポータルの実験環境を HanaLima で作る

ホテルの Wi-Fi では、利用者が QR コードを読んで AP に参加し、同意のページで「同意する」を押すと、インターネットに出られるようになる。この一連の仕組みを、Mac 1 台の中に再現する段取りを検討した（2026-12-09）。

段階 0（VM だけの実験）は、同じ日に E2E（`CaptivePortalEndToEndTests`）として通した。段階 1（AP を足して iPhone をつなぐ）も、同じ日に iPhone 1 台で 1 回通した。結果は 8 章に書く。段階 2 より先は検討の記録で、手順を通していない。事実には、次の 3 つの印のどれかを付ける。

- **実機で確認**: docs/22 の E 節などに記録がある。
- **ソースで確認**: v0.23.0 のソースか docs/04 で確かめた。
- **未確認**: どちらでも確かめていない。

## 1. 実験の概要

再現する仕組みは 5 つの部品に分かれる。

1. **参加**: QR コードに SSID と鍵を入れ、端末がそれを読んで AP に参加する。QR コードが担うのは無線の参加だけで、ポータルとは別の仕組みである。
2. **アドレスの配布**: 端末が DHCP でアドレス、既定の経路、DNS のサーバーを受け取る。
3. **関所**: 出口のルーターが、同意していない端末の通信を止める。DNS とポータルへの通信だけは通す。
4. **検出と表示**: 端末の OS が、参加の直後に決まった URL を HTTP で取りにいく。関所がその要求をポータルへ向け直すと、OS は期待と違う応答を受け取り、ログインのシートを自動で開く。
5. **開通と失効**: 利用者が同意すると、関所がその端末だけを通す。期限が来るか、管理者が取り消すと、また止める。

観察したいことは、段階ごとに分けて判定する。

| 段階 | 合格の条件 |
|---|---|
| 参加とアドレスの取得 | AP が接続を記録し、端末が試験用の範囲のアドレス、既定の経路、DNS を受け取る。 |
| 同意の前 | 名前は引ける。HTTP の要求はポータルへ向け直される。外の HTTPS への新しい接続は失敗する。 |
| 同意のあと | 同意した端末だけが外へ出られる。同意していない別の端末は止まったままである。 |
| 失効のあと | 許可を消すと、同じ端末の新しい接続がまた失敗する。 |

## 2. 構成の選び方

構成の候補は 3 つある。違いは、DHCP と DNS を誰が持つかと、AP をどの VM に置くかにある。

| 候補 | 利点 | 欠点 |
|---|---|---|
| A. 1 台の VM に AP・DHCP・DNS・ポータル・出口を載せ、VM のクライアントは「ゲスト専用（L2）」でつなぐ | AP から NAT までは実機で確認した構成（docs/22 の E 節、2026-12-09）で、そこへ関所を足すだけで済む。VM のクライアントと iPhone を同じ関所で比べられる。 | iPhone とポータルのあいだの通信は VM の中で終わり、netd を通らない。iPhone の通信の記録はゲストの `tcpdump` で取る。 |
| B. AP の VM とポータルの VM を分け、AP の VM が無線の口を「ゲスト専用（L2）」の NIC とブリッジする | iPhone の通信がすべて netd を通るので、パケットの記録、Wireshark でその場で見ること、ミラーポート、障害が iPhone にも使える。 | 無線の口と仮想 NIC のブリッジは未確認で、通らなければ先へ進めない。 |
| C. 通常の「ゲスト専用」にして、DHCP と DNS を netd に任せる | リース、DHCP のやり取りの記録、構成図の名前が GUI に出る。 | netd の DHCP はオプション 114 を配れず、リースの時間も変えられない。netd の DNS は上流へ問い合わせない。 |

**A で始め、iPhone の通信を netd で見たくなった時点で B に進む。** C は採らない。

C を採らない理由は、ポータルの実験では DHCP と DNS も実験の対象になるためである。netd の DHCP が付けるオプションは、ルーター（3）、DNS（6）、検索ドメイン（15）などに決まっていて、任意のオプションを足す設定は無い（ソースで確認、`GuestOnlyDHCP`）。netd の DNS は、リースの名前と別名にだけ答え、ほかの名前は REFUSED で断る（ソースで確認）。端末が REFUSED のあとで 2 番目のサーバー（ルーターの VM）に聞き直せば外の名前を引けるが、iOS がそう動くかは未確認である。DNS の別名で `captive.apple.com` をポータルの VM に向ける方法もあるが、別名は同意のあとも同じ答えを返すので、同意のあとに本物の検出先へ届いたかを確かめられない。

「ゲスト専用（L2）」では、netd は DHCP にも DNS にも ARP にも答えず、フレームの中継だけをする（ソースで確認）。したがって、ポータルの VM の dnsmasq が、ただ 1 つの DHCP サーバーと DNS サーバーになる。この形は `GuestOnlyL2EndToEndTests` が Alpine の 2 台で確かめている（VM の dnsmasq からもう 1 台がアドレスを得る）。

A でも B でも、ポータルの VM の中身は同じである。A から B へ進むときに変わるのは、hostapd を動かす VM と、無線の口のつなぎ先だけになる。

## 3. HanaLima の機能で実現できるか

VM だけの実験は、v0.23.0 の機能とゲストの中の設定で実現できた（段階 0 の E2E）。iPhone を使う実験は、AP から NAT までを実機で確認していて、残りは関所とポータルになる。HanaLima に足りない機能は無く、ポータルの中身はすべてゲストの中に作る。

| 要るもの | 担うもの | 確かめた度合い |
|---|---|---|
| VM どうしをつなぐ L2 の線 | 仮想ネットワークの「ゲスト専用（L2）」 | ソースで確認（E2E あり） |
| 関所を迂回できないクライアント VM | HanaLima のドライバーの隔離（NIC 0 なし）と、L2 の NIC | 実機で確認（段階 0 の E2E） |
| 出口と上流 | ポータルの VM の NIC 0（Lima のユーザーモードネットワーク）と、ゲストの NAT | 実機で確認（iPhone が VM の NAT を通ってサイトを開いた） |
| AP | USB の Wi-Fi のアダプター（WI-U2-866DM/N）を VM に渡し、ゲストの hostapd で動かす | 実機で確認（W52 の 36ch、WPA2-PSK、Ubuntu 26.04） |
| QR コード | ゲストの `qrencode` | 実機で確認（iPhone が QR コードで参加した） |
| DHCP と DNS | ゲストの dnsmasq | 実機で確認（無線の側は docs/22、L2 の側は段階 0 の E2E） |
| 関所、同意のページ、開通と失効 | ゲストの nftables と小さな HTTP サーバー | 実機で確認（段階 0 の E2E、VM のクライアント） |
| VM の側の通信の記録 | L2 のネットワークの「パケットを記録…」と「Wireshark で見る」、ミラーポート | ソースで確認 |
| 回線の障害 | L2 のネットワークの遅延・損失・遮断 | ソースで確認。障害はポート全体にかかるので、B の構成で同じ AP の下の端末を 1 台だけ狙うことはできない |
| 初期状態に戻すこと | スナップショットか使い捨てモード | ソースで確認 |
| ログインのシートの表示 | iPhone などの実機 | 実機で確認（段階 1。QR コードを読んだ直後には出ず、ブラウザを起動したときに出た。8 章） |

L2 を選ぶと失うものもある。netd がリースを持たないので、GUI のリースの一覧、DHCP のやり取りの記録、構成図のアドレスは出ない。アドレスは dnsmasq のリースのファイルで読む。

## 4. 登場人物と HanaLima の仕組みの対応

名前は例である。VM は `portal` と `client`、ネットワークは `hotel-lan` とする。

| 登場人物 | 実物のホテルでの姿 | この実験での姿 | HanaLima の仕組み |
|---|---|---|---|
| 宿泊客の端末 | スマートフォン | iPhone（実機）と、VM の `client` | `client` は隔離した VM（NIC 0 なし）で、NIC は `hotel-lan` だけにする |
| 部屋の QR コード | 印刷したカード | `qrencode` が端末に描く QR コード | コンソールタブのシェルに表示する |
| AP | 天井の無線機 | `portal` の hostapd と USB の Wi-Fi | サイドバーの「USB 機器」の振り分けと、メニューバーの「仮想マシンアクセサリ」で渡す |
| 館内の LAN | スイッチと配線 | `hotel-lan` と、`portal` の無線の口 | 仮想ネットワークの「ゲスト専用（L2）」 |
| DHCP と DNS | ルーターの機能 | `portal` の dnsmasq | ゲストの中に作る（netd は L2 では答えない） |
| 関所 | ゲートウェイの装置 | `portal` の nftables | ゲストの中に作る |
| 同意のページと認証 | ポータルのサーバー | `portal` の HTTP サーバー | ゲストの中に作る。プロビジョニングの項目にすれば起動のたびに戻る |
| 出口のルーター | NAT の装置 | `portal` の nftables のマスカレード | NIC 0（ユーザーモードネットワーク） |
| 上流の回線 | ISP | Mac のネットワーク | NIC 0 の先 |
| 観測者 | 管理者の測定器 | Mac の Wireshark、ゲストの `tcpdump` | 構成図の「パケットを記録…」「Wireshark で見る」「ミラーを始める…」 |
| 回線の不調 | 混雑や電波の弱さ | 遅延・損失・遮断 | 構成図の障害を使う（効くのは L2 を通る通信に限る） |
| やり直し | 装置の再起動 | VM を前の状態に戻す | スナップショット、使い捨てモード、グループの「すべて起動」「すべて停止」 |

出口のルーターには、同梱の例「出口を絞るゲートウェイ」を使わない。この例の許可リストは宛先ごとで、端末ごとの同意を表せないためである。WAN の見つけ方、IP 転送、NAT、dnsmasq の上流の書き方は、この例のスクリプトを手本にできる。

## 5. 実験のシナリオ

段階を 5 つに分け、前の段階が通ってから次へ進む。

**段階 0: VM だけで関所を確かめる。** `portal` と `client` を `hotel-lan` でつなぐ。`client` で `curl` を使い、同意の前に HTTP が 302 でポータルへ向け直されること、外の HTTPS が失敗すること、同意の POST のあとに外へ出られること、許可を消すとまた止まることを確かめる。2 台目のクライアントを足せば、同意していない端末が止まったままであることも見られる。Wi-Fi のアダプターは要らない。`curl` で確かめられるのは関所の動作までで、OS がログインのシートを出すかは次の段階で見る。

**段階 1: AP を足して iPhone をつなぐ。** `portal` に USB の Wi-Fi を渡し、hostapd と、無線の側の dnsmasq を足す。iPhone で QR コードを読み、ログインのシートが自動で開くか、同意のあとに Wi-Fi の表示が変わるか、外のサイトが開くかを記録する。iPhone が実際に取りにいった先は、ゲストの `tcpdump` で確かめる。

**段階 2: 条件を変える。** 許可の期限を 1 分にして失効を見る。iPhone のプライベート Wi-Fi アドレスを「オフ」「固定」「ローテーション」で替え、MAC で覚えた許可がどうなるかを見る。同意の前の通信（DNS、HTTPS、DNS over HTTPS）がどこまで通るかを記録する。VM の側では、`hotel-lan` に遅延や損失を入れて、ポータルの表示がどう変わるかを見る。

**段階 3: RFC 8910 と RFC 8908 の方式を足す。** DHCP のオプション 114 でポータルの API の場所を知らせ、端末が API を読んでシートを出すかを見る。RFC 8908 は、API を https の URI で読むことと、端末が証明書を検証することを求めている。検証に失敗した端末は、API が無いものとして扱う。そのため、端末が信頼する証明書が要る。試験用の CA を iPhone に入れるか、自分の持つドメインの証明書を使う。この手間があるので、最初の段階には入れない。

**段階 4: AP を別の VM に分ける（構成 B）。** hostapd を別の VM `ap` に移し、無線の口を `hotel-lan` の NIC とブリッジする。iPhone の DHCP から同意までが netd を通るので、Mac の Wireshark でその場で読める。先に、無線の口が AP のままブリッジに入るかと、iPhone が `portal` の dnsmasq からアドレスを受けるかを確かめる。

## 6. 手作業での手順

GUI の操作と、ゲストの中のコマンドに分けて書く。ゲストは Ubuntu 26.04 にする。USB の Wi-Fi を実機で確認したのがこのゲストで、隔離した VM が最初の起動から SSH を通せるためである。アドレスは、VM の側を 10.77.0.0/24、無線の側を 10.77.1.0/24 とし、`portal` はそれぞれの .1 を持つ。

### 6.1 段階 0 の準備（GUI）

1. サイドバーの「ネットワーク」で「新規ネットワーク」を選び、種類を「ゲスト専用・L2（DHCP と DNS を配らない）」にして `hotel-lan` を作る。
2. `portal` を作る。ドライバーは既定（HanaLima）、NIC 0 は付けたまま、ホームフォルダの共有はオフにする。作ったあと、設定タブの「NIC を追加」で `hotel-lan` を足す。
3. `client` を作る。「隔離した仮想マシンとして作る」をオンにする。このスイッチの NIC 1 の候補に L2 のネットワークは出ないので、NIC 1 は付けずに作り、作ったあとで設定タブの「NIC を追加」から `hotel-lan` を足す。設定タブのメニューは、隔離した VM にも HanaLima のネットワークをすべて出す（ソースで確認）。
4. `portal`、`client` の順に起動する。2 台をグループにまとめ、`portal` を先頭に置けば、「すべて起動」でこの順になる。

### 6.2 `portal` の中身（ゲスト）

次の 4 つを入れる。段階 0 の E2E は、この 4 つを 1 本のスクリプトにして流した。E2E のスクリプトは、WAN の NIC を既定の経路から決め、流し直すたびに nftables の表を作り直す（集合も空になる）。

**内側のアドレス。** Lima は足した NIC（`lima0`）を DHCP で設定するが、`hotel-lan` には `portal` のほかに DHCP サーバーがいないので、アドレスを手で付ける。

```sh
sudo ip addr replace 10.77.0.1/24 dev lima0
```

systemd-networkd はこの NIC で DHCP を試し続けるが、手で付けたアドレスは残った（8 章）。

**dnsmasq。** DHCP と DNS を内側にだけ出す。パッケージは `dnsmasq-base` にする。実行ファイルだけが入り、サービスは登録されないので、入れた時点で 53 番が systemd-resolved とぶつかることがない。次の設定を `--conf-file=` で渡して自分で起動する（E2E では `systemd-run` を使った）。systemd-resolved が 127.0.0.53 の 53 番を使っているので、`bind-dynamic` と `except-interface=lo` を付ける。

```
interface=lima0
bind-dynamic
except-interface=lo
dhcp-authoritative
dhcp-range=10.77.0.100,10.77.0.199,255.255.255.0,10m
dhcp-leasefile=/run/hanalima-portal.leases
address=/portal.hotel.test/10.77.0.1
no-resolv
server=192.168.5.2
```

192.168.5.2 は NIC 0 の DNS である。

DNS は偽の答えを返さず、ポータルの名前のほかは上流へそのまま問い合わせる。同意の前後で答えが変わらないので、端末の DNS のキャッシュに偽のアドレスが残らない。

**nftables。** 同意した端末の MAC を、期限つきの集合に入れる。`eth0` は NIC 0、`lima0` は内側である。

```
table inet portal {
  set authed { type ether_addr; timeout 1h; }
  chain prerouting {
    type nat hook prerouting priority dstnat;
    iifname "lima0" ether saddr != @authed tcp dport 80 redirect to :80
  }
  chain forward {
    type filter hook forward priority filter; policy drop;
    ct state invalid drop
    iifname "eth0" oifname "lima0" ct state established,related accept
    iifname "lima0" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter drop
    iifname "lima0" oifname "eth0" ether saddr @authed accept
    iifname "lima0" tcp dport 443 reject with tcp reset
  }
  chain postrouting {
    type nat hook postrouting priority srcnat;
    oifname "eth0" masquerade
  }
}
```

この規則には意図が 3 つある。1 つ目に、確立済みの通信を無条件に通す規則は、戻りの向きにだけ置く。行きの向きはパケットごとに `authed` を見るので、許可を消すと、端末から外へのパケットは張ったままの接続でも落ちる。外から端末への戻りは集合を見ないので、接続の記録が残っているあいだは届きうる。2 つ目に、プライベートアドレスあての転送を落とす。NIC 0 の先には Mac の 127.0.0.1 のサービス（192.168.5.2 経由）と Mac の LAN があり、落とさないと、同意した iPhone がそこへ届く。3 つ目に、同意の前の HTTPS は向け直さずに断る。TLS の接続を別のサーバーへ向けると、端末には証明書の警告しか出ないためである。

規則を読み込んだあとで、`sudo sysctl -w net.ipv4.ip_forward=1` で転送を有効にする。

この関所が守る範囲は狭い。止めるのは、同意していない MAC からの IPv4 と IPv6 の転送である。`portal` 自身への通信（input）は絞っていないので、`portal` で待ち受けているサービスには同意の前から届く。同じ L2 の端末どうしの通信も関所を通らない。MAC は本人の証明にならず、同意した端末の MAC を名乗れば通れる。同意のあとに落とす宛先は、並べた IPv4 の範囲だけである。自分で用意した VM と端末で仕組みを見る実験なので、これで足りる。

**同意のページ。** どのホスト名あての要求にも 302 を返し、ポータルの名前で来た要求にだけページを返す。同意の POST は、ポータルの名前あての `/agree` だけを受け、送り元のアドレスから MAC を引いて集合に入れる。ほかの POST は GET と同じに扱う。同意の前は、外のサイトあての POST もこのサーバーに届くので、区別しないと、同意のページを見ていない端末が開通する（Codex のレビューで判明）。

```python
#!/usr/bin/env python3
# nft を呼ぶので root で動かす。
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORTAL = "portal.hotel.test"
PAGE = (b"<meta name=viewport content='width=device-width, initial-scale=1'>"
        b"<form method=post action=/agree><button style='font-size: 1.2em; padding: .6em 1em'>Agree and connect</button></form>")

def mac_of(ip):
    words = subprocess.run(["ip", "neigh", "show", ip], capture_output=True, text=True).stdout.split()
    return words[words.index("lladdr") + 1] if "lladdr" in words else None

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("Host", "").split(":")[0] != PORTAL:
            self.send_response(302)
            self.send_header("Location", f"http://{PORTAL}/")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)

    def do_POST(self):
        if self.headers.get("Host", "").split(":")[0] != PORTAL or self.path != "/agree":
            return self.do_GET()
        mac = mac_of(self.client_address[0])
        ok = mac is not None and subprocess.run(
            ["nft", "add", "element", "inet", "portal", "authed", "{", mac, "}"]).returncode == 0
        body = b"Connected." if ok else b"Unknown client."
        self.send_response(200 if ok else 500)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

ThreadingHTTPServer(("", 80), Handler).serve_forever()
```

この方式では、端末がどの URL で接続を確かめるかを知らなくても動く。80 番あての要求は、宛先がどこでも 302 になるためである。iOS は `captive.apple.com/hotspot-detect.html` を取りにいくと docs/22 に記録したが、ほかの宛先も使うとされる。実際の宛先は段階 1 の記録で確かめる。

既製のポータルのソフトウェア（openNDS、NoDogSplash、CoovaChilli など）は、最初は使わない。この実験の目的は仕組みを部品ごとに見ることで、自作の 3 つ（dnsmasq、nftables の集合、HTTP サーバー）なら、部品を 1 つずつ替えて比べられる。既製のものが Ubuntu 26.04 に入るかは未確認である。

4 つがそろったら、設定タブの「プロビジョニング」に項目として保存する。起動のたびに同じ状態に戻る。試す途中では「今すぐ実行…」で流し直せる。

### 6.3 段階 0 の確かめ（ゲスト）

`hotel-lan` を構成図で選び、「パケットを記録…」を始めてから、`client` のシェルで順に実行する。

```sh
curl -si http://example.com/ | head -5          # 同意の前: 302 と Location: http://portal.hotel.test/
curl -sI --max-time 5 https://example.com/      # 同意の前: 失敗する
curl -s -X POST http://portal.hotel.test/agree  # 同意
curl -sI https://example.com/                   # 同意のあと: 200
```

そのあと `portal` で `sudo nft flush set inet portal authed` を実行し、`client` の HTTPS がまた失敗することを見る。記録を「Wireshark で見る」で開けば、DHCP、DNS、302、POST、同意のあとの TLS を順に読めるはずである（E2E は、記録に DHCP、DNS、302、同意の POST と応答が入ることだけを確かめた。TLS は見ていない。Wireshark では開いていない）。

### 6.4 段階 1 の追加（GUI とゲスト）

1. USB の Wi-Fi を Mac に挿す。`portal` が動いているあいだに、メニューバーの「仮想マシンアクセサリ」でアダプターを「HanaLima で使用」にし（ターミナルの `limactl` で起動した VM なら「“不明なアプリケーション” で使用」）、サイドバーの「USB 機器」で受け取り先を `portal` にする。このアダプターはシリアル番号がほかの個体と重なりうるので、規則はポートで書く（実機で確認）。
2. ゲストに `linux-firmware`、`hostapd`、`iw`、`qrencode` を入れる。クラウドイメージには無線のファームウェアが無い（実機で確認）。
3. 無線の口に 10.77.1.1/24 を付け、hostapd を W52 の 36ch、WPA2-PSK で起動する（実機で確認した設定）。W52 は屋内で使う。
4. dnsmasq に、無線の口の `interface` と `dhcp-range=10.77.1.100,10.77.1.199,255.255.255.0,10m` を足す。nftables の `"lima0"` を、`{ "lima0", "<無線の口の名前>" }` に替える。
5. コンソールタブのシェルで QR コードを出す。

   ```sh
   qrencode -t ANSIUTF8 'WIFI:T:WPA;S:HotelLab;P:<鍵>;;'
   ```

6. iPhone は機内モードにして Wi-Fi だけをオンにし（モバイル通信へ逃げるのを防ぐ）、試験用の SSID のプライベート Wi-Fi アドレスを「固定」にしてから、QR コードを読む。
7. ゲストで `sudo tcpdump -ni <無線の口> 'port 67 or port 53 or tcp port 80'` を動かし、iPhone が取りにいった先と、返した 302 を記録する。記録をファイルに書けば、概要タブの「ファイル」で Mac へ取り出して Wireshark で開ける。

終わったら hostapd を止め、アダプターをメニューで「“このMac” で使用」に戻す。

### 6.5 段階 3 と段階 4 の要点

段階 3 では、dnsmasq に `dhcp-option-force=114,https://<ポータルの名前>/api` を足す。API は `Content-Type: application/captive+json` で、同意の前は `{"captive": true, "user-portal-url": "https://<ポータルの名前>/"}`、同意のあとは `{"captive": false}` を返す。従来の HTTP の検出も同時に動くので、シートが出ただけでは、端末が 114 を使った証拠にならない。API への要求が記録にあるかで判断する。

段階 4 では、`ap` を作って `hotel-lan` の NIC を足し、hostapd の `bridge=` で無線の口をその NIC とのブリッジに入れる。無線の側の dnsmasq は要らなくなり、iPhone は 10.77.0.0/24 のアドレスを `portal` から受ける。仮想 NIC がほかの MAC のフレームを通すことは、USB の Ethernet のアダプターで確かめてある（docs/22 の E 節、2026-12-06）。無線の口でも同じに動くかは未確認である。

## 7. MCP で AI に任せられるか

**段階 0 は、構築から判定まで AI に任せられる。段階 1 は、ゲストの設定と USB の受け渡しの依頼を AI が行い、USB の割り当て、承認、QR コードの表示、iPhone の操作を人が行う。** 2026-12-18 に MCP で両方を通した（8 章の「MCP で通した結果」）。

段階 0 の宣言は次の形になる。

```json
{
  "group": "hotel",
  "defaults": { "template": "ubuntu-26.04", "cpus": 2, "memoryGiB": 2, "diskGiB": 20 },
  "networks": [{ "ref": "hotel-lan", "mode": "guestOnlyL2" }],
  "vms": [
    { "ref": "portal", "usernet": true, "nics": [{ "network": "hotel-lan" }] },
    { "ref": "client", "usernet": false, "nics": [{ "network": "hotel-lan" }] }
  ]
}
```

宣言には制約がある。L2 のネットワークには `cidr`、`router`、DHCP の範囲、DNS の別名、NIC の `ip` を書けない。`gateway` を付けた VM は L2 につなげない。L2 だけの宣言には `verifyOutside` も書けない。宣言の `provision` に書けるのは同梱の例だけなので、ポータルの中身は `exec` で入れる。起動のたびに要る設定（内側の NIC のアドレス、nftables の規則）は、宣言の `bootScript`（2026-12-18 に追加。起動のたびに root で走る）に書ける。MCP で作った VM への `exec` は承認が要らない。

| 作業 | 担当 | 使うもの |
|---|---|---|
| ネットワークと VM を作って起動する | AI | `inspect` → `plan` → `apply` → `job` |
| `portal` にアドレス、dnsmasq、nftables、同意のページを入れる | AI | `exec` |
| `client` で同意の前後と失効を判定する | AI | `exec`（6.3 の `curl`） |
| 初期状態を残す | AI | `vm` の `snapshot_create`（停止中） |
| ゲストで取った記録を Mac へ取り出す | AI が頼み、人が保存先を選ぶ | `vm` の `fetch_file` |
| L2 のパケットの記録を始めて止める | AI が頼み、人が承認する | `capture`（2026-12-18 に追加。返るのは数だけで、中身は人が構成図から開く） |
| Wireshark での表示、ミラー、障害 | 人 | 構成図（MCP は観測の数と障害を読むだけ） |
| USB の Wi-Fi を HanaLima に割り当てる | 人 | メニューバーの「仮想マシンアクセサリ」（MCP からは変えられない） |
| 割り当てた USB の Wi-Fi を `portal` に渡す | AI が頼み、人が承認する | `inspect` の `usb` と `usb` の `route`（2026-12-18 に追加） |
| アダプターが応答しなくなったときに付け直す | AI が頼み、人が承認する | `usb` の `reattach`（2026-12-18 に追加。USB メモリでは動いた。応答しなくなったアダプターが戻るかは確かめていない） |
| hostapd と無線の側の設定、QR コードの生成 | AI | `exec`（アダプターがゲストに見えたあとで実行する） |
| QR コードを読む、同意を押す、シートの表示を見る | 人 | iPhone |

構築の確かめにも L2 の事情がある。L2 の NIC は、リースではなく、スイッチがその NIC の MAC を学習したかで確かめる。`portal` の dnsmasq はこの時点でまだ無いので、`client` はアドレスを持たない。関所の判定は、AI が `exec` の結果で行う。`vm` の `check`（ping）が通っても、ポータルの判定にはならない。

AI に頼むときは、この文書の 6.2 と 6.3 を渡し、「段階 0 を作り、4 つの合格の条件を `client` の `curl` で判定して」と頼めばよい。

## 8. 段階 0 と段階 1 の結果と、確かめていないこと

段階 0 は、E2E の `CaptivePortalEndToEndTests` にして通した（2026-12-09、macOS 27.2.1、Ubuntu LTS のテンプレート、HanaLima のドライバー、約 4 分）。`portal` と、NIC 0 の無いクライアント 2 台を、使い捨ての L2 のネットワークでつなぐ。6.2 の設定を `portal` に入れ、クライアントの `curl` で次を確かめた。

- クライアントは `portal` の dnsmasq からアドレスを受け、既定の経路と DNS が `portal` になった。隔離した Ubuntu は、L2 の NIC の DHCP で受けた DNS を使った。
- 同意の前は、外の名前が引け、HTTP が 302 で `http://portal.hotel.test/` へ向け直され、HTTPS は接続を断られた（curl の終了コード 7）。外のサイトあての POST も 302 になり、集合は空のままだった。
- 同意の POST のあと、そのクライアントは HTTPS で 200 を受け、HTTP も向け直されなくなった。同意していないもう 1 台は、止まったままだった。
- 同意のあとも、NIC 0 の先の Mac（192.168.5.2）への ping は届かなかった。`portal` 自身からは届き、プライベートアドレスを落とす規則のカウンターが増えたので、落としたのは関所である。
- 集合を空にすると、同じクライアントの HTTPS がまた断られ、HTTP が 302 に戻った。

同じ日に E2E を広げ、次も確かめた。

- 同意の前は、外の DNS サーバー（1.1.1.1）へ直接送った UDP の問い合わせに答えが返らず、同意のあとは返った。
- 同意のあとに張った TCP の接続は、集合を空にすると止まった。同じ接続で送った 3 回目の要求に、6 秒待っても答えが返らなかった。
- 期限を 6 秒にして集合に入れた MAC は、8 秒後には外へ出られなくなった。
- 6.2 の設定をプロビジョニングの項目（system）にすると、`portal` を止めて起動し直したあとも、dnsmasq、同意のページ、関所が動いていた。起動し直す直前に同意したクライアントは、また断られた。集合は空に戻り、同意していなかったクライアントが、同意して外へ出られた。
- netd のパケットの記録に、DHCP、DNS、302 の応答、ポータルあての `POST /agree` とその応答が入っていた。netd の記録は 5 分で終わるので、E2E はクライアントの DHCP の取り直しから同意の直後までだけを記録する。

広げる前の E2E は 3 回流して 3 回通った（3 回目は Codex のレビューを受けて検査を厳しくしたもの）。広げたあとは 3 回流した。1 回目は記録が 5 分の上限で先に終わって失敗し、記録の区間を縮めた 2 回目と、Codex のレビューを受けて検査を直した 3 回目が通った。同意のページを替えたあとの 4 回目も通った（4〜8 分）。起動の時間も測った。`portal` は 54〜266 秒だった（広げたあとは、パッケージを入れるプロビジョニングの時間を含む）。クライアントは、広げる前の 3 回が 38 秒、広げたあとの 2 回が 70〜72 秒だった。延びた理由は調べていない。広げる前のクライアントでは `cloud-init-network.service` が 31 秒かかっていて、起動の時点で DHCP の答えが無いのを待ったとみられる。`portal` の `lima0` に手で付けたアドレスは、数分のあいだ残っていた。

### MCP で通した結果（2026-12-18）

7 章の分担で、段階 0 と段階 1 を MCP で通した。AI の役は Claude Code で、MCP のヘルパーを直接呼んだ（開発中のビルド 393）。VM は `hanalima-e2e-portal`（NIC 0 あり）と `hanalima-e2e-client`（NIC 0 なし）、ネットワークは `e2e-hotel-lan`（L2）で、どちらも Ubuntu 26.04 と HanaLima のドライバーである。

`portal` の中身は、宣言の `bootScript`（約 5 KB）に書いた。起動スクリプトは、6.2 の 4 つを入れて起動する `/usr/local/sbin/hotel-portal.sh` を書いて実行する。無線の一式（`linux-firmware-realtek`、`wireless-regdb`、`hostapd`、`iw`、`qrencode`、`tcpdump`）は、引数 `--wifi` を付けたときだけ入れる。最初の起動でファームウェアの一式を落とすと、構築が大きなダウンロードに左右されるためである。`linux-firmware` はメタパッケージで、このアダプターのファームウェアは `linux-firmware-realtek` にある。スクリプトは無線の口があれば、AP、無線の側の dnsmasq、関所の規則を足す。鍵はゲストで作って `/etc/hotel/psk`（0600）に置き、宣言にも会話にも出さない。

流れと結果は次のとおり。

- `plan` → `apply` → `job` で、ネットワーク 1 つと VM 2 台ができた（約 5 分）。`client` は最初の起動で `portal` の dnsmasq からアドレスを受けた。起動スクリプトが 1 回目の起動で動いたためである。
- `capture` で `e2e-hotel-lan` の記録を始め（人が承認）、`client` の `exec` で 6.3 を判定した。同意の前は 302 と HTTPS の失敗、同意のあとは HTTPS が 200、`192.168.5.2` への HTTP は届かず、`portal` で集合を空にすると HTTPS がまた失敗した。記録は 95 フレームだった。
- `exec` で `hotel-portal.sh --wifi` を実行し、`inspect` の `usb` で見えたアダプターを、`usb` の `route`（ポートの規則）で `portal` に渡した（人が承認）。付いた機器でファームウェアが読み込まれ、スクリプトを流し直すと hostapd が `AP-ENABLED` になった。`reattach` は使わずに済んだ。
- QR コードは、人がコンソールタブのシェルで `qrencode` を実行して表示した。`exec` の出力は AI にしか返らないので、AI から人へ QR コードを見せる道具は無い。
- iPhone は、QR コードを読んでから 18 秒で同意まで進み、ブラウザで `http://example.com/` を開けた（利用者の観察は「想定どおり」）。無線の側の記録では、19:32:25 に接続、:28 に DHCP、:31 に検出の要求と 302、:37〜:38 にシートの読み込み、:42 に `POST /agree`、:43 に検出の「Success」、:52 に `example.com` だった。12 月 9 日の 4 回と違い、シートは参加の直後に出た。

人が手を動かしたのは、アダプターの割り当て（メニューバー）、承認 2 回（記録の開始と USB の振り分け）、QR コードの表示、iPhone の操作の 4 つである。AI が呼んだ道具は、`plan`、`apply`、`exec`（10 回）、`capture`（開始と停止）、`inspect`、`usb`、それと結果を待つ `job` だった。

### 利用者の AI に任せた評価（2026-12-18）

利用者の手元の AI が、マニュアルの入口と依頼文だけでこの実験を通せるかを試した。井澤さんが、HanaLima のチェックアウトの外の空のフォルダで新しい Claude Code の会話を開き、MCP をつないで、次の依頼を送った。開発の側の記録（ローカルの `CLAUDE.md`、メモリ）は読み込まれない。グローバルの `~/.claude/CLAUDE.md` は読み込まれた。モデルは Opus 5.5（effort は medium）、Claude Code の許可は auto mode で、試行は 1 回である。

> HanaLima を使っています。アプリは main を自分でビルドした開発中のもの（表示は 0.25.0、ビルド 393）です。マニュアルの入口: https://github.com/izawa/HanaLima/blob/main/ASSISTANTS.md 。この会話の Claude Code には、HanaLima の MCP をつないであります。USB の Wi-Fi を HanaLima に接続したから、キャプティブポータルの実験環境を作って。iPhone をつないで、ホテルの Wi-Fi のような同意のページが出るところまで試したい。既存の VM とネットワークには触らず、新しく作るものだけでやってください。

結果は次のとおり。

- **最後まで通った。** iPhone が接続し、同意のページが出て、同意のあとに `example.com` が開いた。依頼から成功まで約 20 分、片付けまで約 23 分だった。
- **入口も docs も読まなかった。** AI は MCP の道具の説明と `inspect` の `help`（USB の割り当ては人が行うこと、宣言のキーなど）だけで進めた。
- **構成は 7 章と違った。** L2 のネットワークも `client` の VM も作らず、VM 1 台（`captive-ap`）に AP、dnsmasq、nftables、同意のページを入れ、鍵の無い SSID にした。起動のたびの設定は `bootScript` ではなく systemd のサービスにした。USB の規則はポートではなくシリアル番号で書いた。依頼が iPhone での確認だけだったので、この構成で足りる。
- **MCP の呼び出しは 47 回で、道具のエラーは 0 件だった**（`exec` 24、`job` 10、`inspect` 7、`usb` 3、`plan`・`apply`・`delete` 各 1）。
- **人が手を動かしたのは**、SSID と帯域の質問への回答、HanaLima の承認 4 回（USB の受け渡し、付け直し、規則の解除、削除）、ドライバーのビルドの許可、iPhone の操作と結果の報告だった。
- **2.4 GHz の電波が出なかった。** 井澤さんが勧めに従って 2.4 GHz の 6ch を選ぶと、hostapd は起動したが、iPhone の一覧に SSID が出なかった。AI はゲストで原因を調べた。iPhone からの probe は届き、応答は送ったことになっているのに、カーネルに `failed to get tx report from firmware` が出ていた。`usb` の `reattach`（自分から選んだ）とドライバーの設定の変更では直らず、ベンダー由来のドライバー（GitHub の `morrownr/88x2bu`、0411:03d1 を対応表に 1 行足してビルド）に替えると、2.4 GHz の AP に iPhone がつながった。外部のドライバーをビルドする `exec` は、Claude Code の auto mode が「監視を損なう」として 2 回断り、AI が理由を説明して井澤さんの許可を得てから実行した。
- **無い機能を、あるかのように述べた箇所は無かった。** 同意のあとにシートの右上が変わったかは、ログからは分からないと答えた。
- **MCP の外では何も変えなかった。** Mac で行ったのは、Wi-Fi のスキャンの結果（`system_profiler`）を読むことと、自分の作業ファイルの作成と削除だけだった。片付けは頼まれてから行い、VM、グループ、USB の規則が消え、既存の VM とネットワークは開始時と同じだった。

この評価から言えるのは、MCP の道具の説明と `help` が、この種の依頼の手引きとして足りたことである。docs/24 を `ASSISTANTS.md` の索引に載せなくても、実験は通った。一方で、AI は docs/24 の知見（2.4 GHz でつながらなかった記録、シリアル番号が重なりうること）を使えず、同じ問題を一から調べ直した。

### 段階 1 の結果（iPhone）

段階 1 は、試験用の VM（Ubuntu 26.04、HanaLima のドライバー、NIC 0 あり）に USB の Wi-Fi（WI-U2-866DM/N）を渡して 1 回通した（2026-12-09、iPhone 1 台。iOS 27.2.1。4 回目のブラウザのアプリの User-Agent による。シートの User-Agent は「iPhone OS 18_7」と名乗る）。この VM の中で、hostapd（W52 の 36ch、幅 80 MHz、WPA2-PSK、SSID は `HotelLab`）、無線の口（10.77.1.1/24）の dnsmasq、6.2 と同じ nftables と同意のページを動かした。L2 のネットワークは使っていない。VM はターミナルの `limactl start` で起動したので、アダプターはメニューで「“不明なアプリケーション” で使用」にした。iPhone は機内モードにせず、モバイル通信をオンのままにした。

利用者が iPhone で見たことは次のとおり。

- カメラで QR コードを読むと、Wi-Fi に接続したというダイアログだけが出た。ログインのシートは、この時点では出なかった。
- そのあと自分でブラウザを起動すると、「キャプティブ Wi-Fi」という題のシートが出て、`portal.hotel.test` の同意のページが表示された。右上のボタンは「×」だった。ステータスバーの表示は 4G のままだった。
- 「Agree and connect」を押すと、ページが「Connected.」になり、右上のボタンがチェックの印に変わり、ステータスバーが Wi-Fi の表示に変わった。

ゲストの記録（`tcpdump` と同意のページのログ）で確かめたことは次のとおり。

- iPhone は 15:48:24 に DHCP の要求を出した。要求するオプションの一覧に 114（RFC 8910）が入っていた。送り元の MAC はプライベートアドレス（ローカル管理のビットが立ったもの）だった。
- 15:48:30 に、`captive.apple.com` を引き、`GET /hotspot-detect.html` を 80 番へ送った（User-Agent は `CaptiveNetworkSupport-… wispr`）。関所が 302 を返し、iPhone は続けて `portal.hotel.test` を引いて `/` を取りにいった。
- 15:48:32 に、ブラウザの User-Agent（`Mozilla/5.0 (iPhone; …)`）で、同じ `hotspot-detect.html` と同意のページをもう一度取りにいった。シートが中身を読み込んだのはこの時点とみられる。DHCP から 8 秒後で、利用者がブラウザを起動した時刻との前後は記録からは分からない。
- 15:48:56 に `POST /agree` が届き、iPhone の MAC が集合に入った。その 0.1 秒後に iPhone は `hotspot-detect.html` をもう一度取りにいき、本物のサーバーから 200 と「Success」のページを受けた。シートのボタンが変わったのは、この応答を受けたためとみられる。
- 同意の前、443 番あての TCP には関所がリセットを返し、443 番あての UDP は落ちた。
- ゲスト自身も、無線の口から DHCP の要求を出していた（Ubuntu のネットワークの設定が、新しい口でも DHCP を試すため）。dnsmasq はこの VM の口なので、実験には影響しなかった。

シートが QR コードを読んだ直後に出なかった理由は分かっていない。iPhone は接続の 6 秒後に検出の要求を出して 302 を受けているので、関所の側の応答は足りている。カメラのアプリが前面にあるあいだはシートを出さない、という可能性があるが、確かめていない。

2 回目は、`portal` で許可を消してから、設定アプリで Wi-Fi をオフにしてオンに戻した（同じ日、同じ iPhone）。

- iPhone は 15:53:22 に `HotelLab` へつなぎ直した。設定アプリの一覧にはチェックの印が付いたが、シートは出ず、ステータスバーは 4G のままだった（利用者の観察）。この時点から 38 秒のあいだ、iPhone は 80 番へ何も送らなかった（記録）。
- 15:54:00 に検出の要求が届き、関所が 302 を返した。利用者がほかのアプリで文字を入力している途中に（ブラウザは起動していない）、題が「キャプティブ Wi-Fi」、アドレスが `captive.apple.com` の、中身が白いシートが出た。
- 15:54:03 にシートが同意のページを求め、`portal` は 200 を返した。ところが iPhone は同じ要求を 3 秒後に送り直し、`portal` も応答を 25 秒後まで送り直していた。`portal` からの応答が iPhone に届いていなかったとみられる。15:54:28 に iPhone は AP から切れた。

3 回目は、iPhone で `HotelLab` の設定を削除し、機内モードにして Wi-Fi だけをオンにし、QR コードを読み直した。途中で AP の設定を 2 度変えた。

- 15:59:05 につながり、DHCP でアドレスを受けた。そのあと iPhone は `portal` の ARP を聞き直し続け、1 分後に DHCP をやり直した。`portal` は毎回答えていたが、届いていなかったとみられる。iPhone からの DNS と TCP は 1 件も無かった。
- AP を幅 20 MHz、U-APSD の広告なし、DTIM の間隔 1 にして起動し直すと、iPhone は 16:01:04 に自動でつなぎ直し、16:01:34 に検出の要求を出して 302 と同意のページを受けた。利用者はそのあと 1 分、iPhone に触れずに待ったが、シートは出なかった。シートが中身を読み込むときの要求（ブラウザの User-Agent）も来なかった。
- 16:03:41 ごろに利用者が別のブラウザのアプリを開くと、シートが出た。シートは検出のページを求め、関所は 302 を返したが、iPhone はその応答を受け取っておらず（確認応答の番号が進まなかった）、シートは白いままだった。ブラウザのアプリ自身の要求は届いていない。
- AP を HT なし（11a だけ）にして起動し直すと、iPhone からの要求は届くのに、`portal` からの応答が 1 件も届かなくなった。`portal` から iPhone への ping は 20 回とも答えが無かった。

4 回目は、アダプターを Mac から抜いて挿し直し、AP を最初の設定（5 GHz の 36ch、幅 80 MHz）で起動し直してから試した。iPhone は機内モードで Wi-Fi だけがオン、同意のページは viewport を指定してボタンを大きくしたものである。

- その前に AP を 2.4 GHz（6ch）に替えて試したが、iPhone は「ネットワーク“HotelLab”に接続できません」と出してつながらなかった。hostapd のログに接続の試みは 1 件も無く、ゲストのカーネルに `rtw88_8822bu … failed to get tx report from firmware` が出ていた。ドライバーの読み込み直しでも、アダプターの挿し直しでも、2.4 GHz ではつながらなかった。
- 5 GHz に戻すと、16:13:11 につながり、16:13:16 に検出の要求と 302 のやり取りがあった。`portal` から iPhone への ping は 10 回とも答えがあった。
- つながったあとも、ステータスバーに Wi-Fi の印は出ず、機内モードの印だけだった。16:13:50 に利用者が別のブラウザのアプリを開くと、「データにアクセスするには、機内モードをオフにするか、Wi-Fi を使用してください」という知らせと一緒にシートが出て、同意のページが表示された。
- 16:14:10 に「Agree and connect」を押すと「Connected.」になり、iPhone は検出をやり直して「Success」を受け、シートのボタンがチェックの印に、ステータスバーが Wi-Fi の表示に変わった。16:14:44 に、ブラウザのアプリで `http://example.com/` が開いた。

4 回とも、シートは参加の直後には出ず、利用者がほかのアプリを使っているときに出た。ほかのアプリの通信が検出のきっかけになった可能性があるが、確かめていない。4 回目の表示からは、iPhone は同意が済むまでこの Wi-Fi を通信に使えるものとして扱わず、通信を求めるアプリが前面に来たときにシートを出す、と読める。

3 回目では、iPhone が検出の要求で 302 を受けたあとも、触れずに待つあいだはシートを出さないことが分かった。

段階 1 でいちばん大きい問題は、AP から iPhone への向きのフレームが届かなくなることである。iPhone から AP への向きは届き続ける。1 回目はつないでから 1 分ほど届いていたが、2 回目からは数十秒で届かなくなり、幅や HT の設定を変えても直らなかった。アダプターを挿し直して最初の設定に戻すと、また届くようになった（4 回目。つないでから 3 分のあいだを見た）。2.4 GHz では、このアダプターの AP に iPhone がつながらなかった。iPhone が省電力に入ったあとの配送を、ドライバー（`rtw88_8822bu` の AP の動作）が扱えていない可能性と、VM に渡した USB の送信の側の問題である可能性があるが、どちらも確かめていない。2.4 GHz の件は、2026-12-18 の評価（下の「利用者の AI に任せた評価」）で、ドライバーが原因だと分かった。`rtw88_8822bu` では 2.4 GHz の AP の電波が出ず、ベンダー由来のドライバーに替えると、同じ USB の受け渡しのまま iPhone がつながった（1 回だけ試した）。5 GHz で届かなくなる件の原因は分かっていない。この問題があるので、シートの出方についての上の観察は、AP が安定した環境で確かめ直す必要がある。

確かめていないことは次のとおり。

- 6.1 の GUI の手順は通していない。E2E は VM とネットワークを `limactl` と NetworkKit で直接作った。記録を「Wireshark で見る」で開くことも試していない。
- 同意の前の ICMP と IPv6 は見ていない。張ったままの接続は、クライアントから送る向きが止まることだけを見た。
- 設定アプリの Wi-Fi の一覧から参加したときに、ログインのシートが自動で出るかは確かめていない。段階 1 は、カメラで QR コードを読む参加を 1 回試しただけである。
- プライベート Wi-Fi アドレスを「固定」にした場合は試していない。
- 4 回目の同意のあと、iPhone からの通信は遅く感じられた（利用者の観察。画像のアップロードがなかなか終わらなかった）。速度は測っていない。`portal` から iPhone への ping の往復は 36〜105 ms だった。次に試すときは、`iperf3` で、`portal` から外への速度と、iPhone と `portal` のあいだの速度を分けて測る。
- Android などほかの OS の端末の動作は確かめていない。
- 鍵の無い SSID の QR コード（`T:nopass`）は試していない。確認したのは WPA2-PSK だけである。
- オプション 114 と API の方式を iOS が使う条件は分かっていない。
- 無線の口と仮想 NIC のブリッジ（段階 4）は試していない。

## 9. HanaLima に足すと実験が楽になる機能

下の 2 つは作っていない。実験を一度通してから、要るものを選ぶ。

- プロビジョニングの例「キャプティブポータル」と「Wi-Fi の AP」を足す。内側の NIC を選べる形にする。
- 「ゲスト専用」の DHCP に、オプション 114 などの任意のオプションを書ける設定を足す。作れば構成 C でも段階 3 を試せる。

次の 2 つは 2026-12-18 に作り、同じ日にこの文書の実験を通すのに使った（docs/14 の 12 章、8 章の「MCP で通した結果」）。

- MCP に、L2 のパケットの記録を始めて止める道具（`capture`）を足した。
- MCP の `inspect` に USB の機器と振り分けの話題（`usb`）を足し、振り分けを変える道具（`usb`）も足した。AI が「アダプターはまだ HanaLima に割り当てられていない」と人に伝えられる。

実験を通して足りないと分かった点は 1 つある。AI が作った QR コード（Wi-Fi の鍵を含む）を人に見せる道具が無い。今回は人がコンソールタブで `qrencode` を実行した。

## 10. 対照設計の記録

Claude と Codex が、同じ課題で独立に設計した（Codex には Claude の案を見せていない）。

- **一致した点**: 両案とも、DHCP と DNS をポータルの VM が持てる「ゲスト専用（L2）」を使う。関所は自作の dnsmasq・nftables・HTTP サーバーで始める。DNS は偽の答えを返さない。オプション 114 は後の段階にする。MCP では宣言と `exec` を組み合わせ、USB と実機の操作を人が受け持つ。
- **Codex の案から採った点**: AP を `portal` と同じ VM に置いて始める（Claude の最初の案は、AP を別の VM に分けてブリッジする構成 B だった。Codex の案なら、未確認のブリッジに最初から頼らずに済む）。段階ごとの合格の条件と、失効の段階も採った。確立済みの通信を無条件に通す規則を置かない点と、検出の名前を DNS の別名で向けると同意のあとの確かめに使えないという指摘も採った。
- **Claude の案から残した点**: 構成 B を段階 4 として残した（iPhone の通信を netd の記録と Wireshark で見られる）。NIC 0 の先の Mac と LAN への転送を落とす規則も残した。L2 の側と無線の側は同時に出す（Codex の案は、内側の NIC を試験ごとに付け替える。同時に出せば、VM のクライアントと iPhone を同じ関所で比べられる）。
- **採らなかった点**: Codex の案の、送り元のアドレスを dnsmasq のリースのファイルと照らして MAC を引く方法は採らなかった。近隣の表から引けば、リースのファイルの書式に頼らずに済む。
