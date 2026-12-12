# Windows でネットワークの速さを測る PowerShell スクリプト集

日本語 | [English](README.en.md)

10GbE などの速い回線を、Windows の PC で測る時に使う PowerShell のスクリプトです。どれも Windows に入っているものだけで動き、何もインストールしません。

| スクリプト | できること |
| --- | --- |
| `iperf3_native.ps1` | iperf3 のサーバーを相手に、上り・下りの速さを測る (iperf3 互換の簡易クライアント) |
| `usb_lane_check.ps1` | USB の NIC などが、実際に何 Gbps でつながっているかを調べる (USB 3.2 Gen2x2 の 20 Gbps か、Gen2 の 10 Gbps か) |
| `cpu_sample.ps1` | 測っている間の、論理プロセッサーごとの CPU 使用率を記録する |

`iperf3_native.ps1` は、iperf3 (開発元は ESnet) の公式の実装ではありません。同じプロトコルを話す、別のプログラムです。

10GbE なのに下り (受信) が 7 Gbps あたりで頭打ちになる時は、先に [下りが遅い時にまず見る所](#下りが遅い時にまず見る所) を見てください。スクリプトを使わずに、原因が分かるかもしれません。

## 動かす環境

- Windows 10・11 の Windows PowerShell 5.1 (Windows に最初から入っているもの)。確かめたのは Windows 11 だけです。PowerShell 7 では試していません。
- 管理者権限は要りません。
- `iperf3_native.ps1` を使う時は、相手の機械で、普通の iperf3 のサーバー (`iperf3 -s`) を動かします。確かめたのは、Linux の iperf3 3.16 です。
- 会社の PC などで、PowerShell が「制約付き言語モード」(AppLocker や WDAC) になっていると、3 本とも動きません (中に組み込んだ C# をその場でコンパイルしたり、.NET の機能を直に呼んだりするためです)。グループ ポリシーで実行ポリシーが決められている PC では、下の `-ExecutionPolicy Bypass` が効かないこともあります。

## ダウンロードと、動かし方

1. このページの緑の「Code」ボタン →「Download ZIP」で全部を取って、展開します (git が使えるなら、clone でも構いません)。1 つだけ欲しい時は、ファイルを開いて、右上の「Download raw file」ボタンで保存します。
2. スクリプトを置いたフォルダーで、PowerShell の窓を開きます。エクスプローラーでそのフォルダーを開き、アドレス欄に `powershell` と打って Enter を押すと、そのフォルダーで開きます。
3. 下の例のコマンドを、1 行ずつ貼って動かします。

例のコマンドは、どれも `powershell -NoProfile -ExecutionPolicy Bypass -File <スクリプト>` の形にしてあります。この形なら、Windows の「実行ポリシー」の設定を変えずに、そのまま動きます (PowerShell の窓でも、コマンド プロンプトでも同じです)。`.\iperf3_native.ps1` のように直に打つと、既定の設定では「スクリプトの実行が無効」と言われて動きません。

使い方は、スクリプト自身にも入っています。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-Help .\iperf3_native.ps1 -Detailed"
```

## iperf3_native.ps1: 速さを測る

iperf3 の開発元 (ESnet) は、Windows 用のプログラムを配っていません (第三者がビルドしたものはあります)。WSL2 の中の iperf3 でも測れますが、通信が仮想スイッチを通り、WSL2 の中の時計もずれることがあるので、値をそのまま信じない方がよいです (私の PC では、下りが 25% 低く出たり、時計が遅く進んで最大 9% 高く出たりしました。どちらも起きていない時は、ほぼ同じ値でした)。このスクリプトは、出どころの分からない exe を入れずに、Windows の上で直に測るためのものです。

### 1. 相手の用意

相手の機械 (Linux など) に iperf3 を入れて、サーバーとして動かします。

```sh
sudo apt install iperf3     # Debian・Ubuntu の例
iperf3 -s
```

- ファイアウォールを使っている時は、5201/tcp を開けます (ufw なら `sudo ufw allow 5201/tcp`)。
- `iperf3 -s` は、Ctrl+C で止めるまで動き続けます。同時に受けられる試験は、1 つだけです。

### 2. 測る

`192.0.2.10` の所は、相手の IP アドレス (か、IPv4 のアドレスが引けるホスト名) に置き換えてください。

上り (この PC → 相手) を測る:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10
```

下り (相手 → この PC) を測る:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Reverse
```

4 本を並列に、20 秒測る:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Reverse -Parallel 4 -Seconds 20
```

相手のポートが既定 (5201) でない時:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File iperf3_native.ps1 -Server 192.0.2.10 -Port 5202
```

既定では、11 秒かかります (最初の 1 秒を捨てて、10 秒測ります)。測っている間は、1 秒ごとの値が出ます。

### 出力の読み方

下り (`-Reverse`) の、実際の出力です。

```
[  1s] 9.46 Gbit/s  (omitted)
[  2s] 9.47 Gbit/s
 (途中は省略)
[ 11s] 9.47 Gbit/s
DOWNLOAD (192.0.2.10:5201 -> this PC)  streams=1  measured=10.01s (first 1s omitted)
  per-second Gbit/s counted on this PC: (9.46) 9.47 9.46 9.46 9.39 9.45 9.45 9.42 9.42 9.43 9.47
  received on this PC: 9.44 Gbit/s   <-- receiver-side result
  server retransmits : 2019
  CPU used by this program: 9% of one core
RESULT dir=down streams=1 gbps=9.44 retrans=2019 window=auto len=131072 appbuf=262144 affinity=any prio=normal appcpu=9%
```

上りの、実際の出力です (1 秒ごとの行は省略)。

```
UPLOAD (this PC -> 192.0.2.10:5201)  streams=1  measured=10.00s (first 1s omitted)
  per-second Gbit/s counted on this PC: (9.03) 9.16 9.19 9.19 9.19 9.14 9.09 9.12 9.14 9.11 9.14
  sent by this PC    : 9.15 Gbit/s (may include data still in send buffers)
  received by server : 9.15 Gbit/s   <-- receiver-side result
  CPU used by this program: 16% of one core
RESULT dir=up streams=1 gbps=9.15 retrans=n/a window=auto len=131072 appbuf=262144 affinity=any prio=normal appcpu=16%
```

- **見る値は、「receiver-side result」と書いてある行**です。下りは、この PC が受け取った量です。上りは、相手が受け取った量です (`sent by this PC` は送り出した量で、まだ届いていない分を含むことがあります)。
- `(omitted)` やかっこの付いた値は、最初の `-Omit` 秒の分です。通信の立ち上がりなので、結果から外しています。
- `server retransmits` は、相手が送り直した回数です (下りの時だけ出ます)。
- 最後の `RESULT ...` は、1 行のまとめです。ほかのスクリプトから使う時に、この行だけを拾えます。その時は、`-Quiet` を付けてください (1 秒ごとの行は、標準エラーに出ます)。
- うまくいかなかった時は、`ERROR: ...` の 1 行が出て、終了コードが 1 になります。

### オプション

普通に測るだけなら、`-Server`・`-Reverse`・`-Parallel`・`-Seconds` で足ります。残りは、原因を切り分けたい時のためのものです。

| オプション | 中身 | 既定 |
| --- | --- | --- |
| `-Server` | 相手の IPv4 アドレスか、ホスト名 (必須) | — |
| `-Port` | 相手のポート | 5201 |
| `-Seconds` | 測る秒数 (`-Omit` の分は含まない) | 10 |
| `-Omit` | 最初に、結果から外す秒数 | 1 |
| `-Parallel` | 並列の本数 (1〜128) | 1 |
| `-Reverse` | 下りを測る (付けなければ上り) | — |
| `-Quiet` | 測っている間の、1 秒ごとの行を出さない | — |
| `-Window` | この PC の側のソケットのバッファの大きさ (バイト)。0 は、Windows の自動調整に任せる | 0 |
| `-ServerWindow` | 相手に頼むソケットのバッファの大きさ (iperf3 の `-w` にあたる)。0 は、頼まない | 0 |
| `-Len` | 送る側が、1 回に書く大きさ (iperf3 の `-l` にあたる) | 131072 |
| `-AppBuffer` | この PC が、1 回に読む大きさ (下りの時だけ使う) | 262144 |
| `-Affinity` | 送受信のスレッドを載せる論理プロセッサーの番号 (例: `16,17,18,19`)。0〜63 番まで | 指定なし |
| `-HighPriority` | 送受信のスレッドの優先度を上げる | — |

### できないこと

本物の iperf3 の、ごく一部だけを実装しています。

- TCP だけです (UDP は測れません)。
- IPv4 だけです。
- クライアントだけです (サーバーにはなれません)。
- 双方向の同時測定 (`--bidir`)、JSON の出力、認証、帯域の制限などはありません。

### うまくいかない時

| 出たもの | 原因と対処 |
| --- | --- |
| `connection refused by ...` | 相手で `iperf3 -s` が動いていないか、ポートが違います |
| `could not connect to ... within 5 s` | アドレスが違うか、途中 (相手の側を含む) のファイアウォールが通していません |
| `no reply from ... (is it an iperf3 server?)` | つながったのに、返事がありません。iperf3 でないポートを指しているかもしれません |
| `the server is busy running another test`、`connection reset by the server while starting` | 相手の iperf3 が、別の試験の最中です。終わってから、やり直します |
| `the server reported an error ... (iperf error 141, ...)` | `-ServerWindow` を付けた時に出ます。Linux の相手は、頼まれた大きさのバッファをカーネルが認めないと、試験ごとエラーにします。`-ServerWindow` を外します |
| `the server was stopped while running the test`、`a data connection was lost ...` | 測っている途中で、相手の iperf3 が止まったか、接続が切れました |
| 「パラメーター ... の引数を確認できません」 | オプションの値が、範囲の外です (例: `-Parallel 0`) |
| 文字化けしたエラー | スクリプトのファイルに、日本語などの ASCII でない文字を足すと起きます。Windows PowerShell 5.1 は、BOM の無い UTF-8 を読み違えます。スクリプトは、ASCII のままにしてください |

## usb_lane_check.ps1: USB が何 Gbps でつながっているか

USB の 10GbE アダプターを、USB 3.2 Gen2x2 (20 Gbps) のポートにつないだつもりでも、実際には Gen2 (10 Gbps) でつながっていることがあります。Windows の標準の画面では、これが分かりません (アダプターの「リンク速度」は、LAN 側の速さです)。このスクリプトは、USB のハブに問い合わせて、1 レーンあたりの速さとレーン数を読みます。読むだけで、何も変えません。

既定では、名前に「Realtek USB 10GbE」を含むデバイスを探します。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1
```

ほかのデバイスを調べる時は、デバイス マネージャーに出ている名前を渡します。名前の一部を `*` で挟めば、一部だけでも探せます。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File usb_lane_check.ps1 -Name "*USB 10GbE*"
```

20 Gbps でつながっている時の、実際の出力です (`Hub` の行の途中は、省略しています)。

```
Device  : Realtek USB 10GbE Family Controller
Hub     : USB\ROOT_HUB30\...  port 17
Receive : 10 Gb/s x 2 lane(s), SuperSpeedPlus
Transmit: 10 Gb/s x 2 lane(s), SuperSpeedPlus
USB link: 20 Gb/s
```

- 見る値は、最後の `USB link` です。10 Gb/s × 2 レーンなら 20 Gbps (Gen2x2)、10 Gb/s × 1 レーンなら 10 Gbps (Gen2) です。
- 名前に合うデバイスが、ちょうど 1 つである必要があります。0 個の時は、つながっている USB のデバイスの名前の一覧が出ます。同じ名前のデバイスが複数ある時は、ID の一覧が出るので、その 1 つを `-InstanceId "<ID>"` で渡します。
- 10 Gbps より遅くつながっているデバイスでは、`USB link: no SuperSpeedPlus information (the device is probably linked below 10 Gbps)` と出ます (USB 2.0 のデバイスで確かめました)。5 Gbps か、それより遅いかは、分かりません。
- `-Verbose` を付けると、ハブが返した生のバイト列も出ます。
- 速さを読めることを確かめたのは、デバイスが PC の USB コントローラーに直につながっている形 (10 Gbps と 20 Gbps) だけです。間に USB ハブがある形は、USB 2.0 のデバイスでしか試していません。
- **スクリプトの中の IOCTL の番号を、当て推量で書き換えないでください**。近い番号に、ハブのリセットや、ポートの入れ直しがあります。

## cpu_sample.ps1: 測っている間の CPU の使用率

論理プロセッサーごとの使用率を、およそ 1 秒ごとに取って、忙しかった順に出します。速さが頭打ちになった時に、どこかのプロセッサーが詰まっていないかを見るためのものです。読むだけです。

測定を流している間に、別の窓で動かします (測定の方を、少し長めにします)。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File cpu_sample.ps1 -Seconds 8 -Label "download"
```

下りを測っている間の、実際の出力です (`-Top 5` を付けています)。

```
##### download: 8 samples over 8.0 s, 32 logical processors
--- Windows view: busiest logical processors  [group,number: avg% (max%)  DPC%  interrupt%  kernel%]
  0,8    avg  62% (max  79%)  DPC  12%  Intr   2%  Kernel  54%
  0,10   avg  39% (max  62%)  DPC   1%  Intr   3%  Kernel  32%
  0,12   avg  23% (max  31%)  DPC   0%  Intr   1%  Kernel  18%
  0,14   avg   9% (max  19%)  DPC   0%  Intr   0%  Kernel   7%
  0,24   avg   8% (max  26%)  DPC   0%  Intr   0%  Kernel   4%
  average of all processors: 5.1%   processors with avg >= 50%: 1
--- Hypervisor view (includes virtual machines): busiest logical processors  [avg% (max%)  guest%]
  Hv LP 8    avg  73% (max  80%)  guest  63%
  Hv LP 10   avg  49% (max  62%)  guest  42%
  (以下省略)
```

| オプション | 中身 | 既定 |
| --- | --- | --- |
| `-Seconds` | 記録する秒数 | 10 |
| `-Label` | 見出しに付ける名前 (何を測った時のものかを、見分けるためだけ) | `cpu` |
| `-Top` | それぞれの見方で、上位いくつを出すか | 8 |

- `0,8` は、「グループ 0 の 8 番」の論理プロセッサーです。`iperf3_native.ps1` の `-Affinity` に渡すのは、この 8 の方です。
- `avg` は記録した間の平均、`max` は 1 秒ごとの値のうち、いちばん高かったものです。`DPC`・`Intr` は、ドライバーの割り込みの処理に使った割合、`Kernel` は、Windows の中の処理に使った割合です。
- 「Hypervisor view」は、ハイパーバイザーが動いている PC (Hyper-V・WSL2・メモリ整合性などを有効にしている PC) でだけ出ます。仮想マシンの中の分も含んだ値で、こちらの方が正確です。その PC では、「Windows view」は当てにならないことがあります。
- **100% のプロセッサーが無くても、CPU の側が原因でない、とは言い切れません**。1 つの処理が、複数のプロセッサーの間を移りながら動くことがあるためです (1 つのプロセッサーを使い切る処理を動かして試したら、68% と 43% の 2 つに分かれて見えました)。短い時間の詰まりも、1 秒ごとの平均では見えません。

## 下りが遅い時にまず見る所

スクリプトとは別の話ですが、私がいちばん時間を取られた所なので、書いておきます。Windows には、受信した TCP のパケットをまとめてから処理する、RSC (Receive Segment Coalescing) という仕組みがあります。私の PC では、これが止まっていて、10GbE の下りが 7.4 Gbps で頭打ちになっていました。

動いているかは、次のコマンドで見られます (読むだけです。管理者権限は要りません)。

```powershell
Get-NetAdapterRsc | Format-List Name, IPv4*
```

`IPv4OperationalState` が `False` で、`IPv4FailureReason` が `NDISCompatibility` なら、その NIC に付いているフィルタードライバー (NIC と Windows の間に挟まるドライバー) のどれかが、RSC を止めています。何が付いているかは、次のコマンドで見られます。

```powershell
Get-NetAdapterBinding -Name "<Name に出た名前>" -AllBindings | Format-Table DisplayName, ComponentID, Enabled -AutoSize
```

私の PC では、VirtualBox のブリッジ接続用のドライバー (`oracle_VBoxNetLwf`。表示は「VirtualBox NDIS6 Bridged Networking Driver」) でした。その NIC から外して、NIC を再起動したら、下りが 7.4 → 9.45 Gbps になりました。

```powershell
# 管理者の PowerShell で。外すだけでは変わらず、NIC の再起動が要りました (通信が数秒切れます)
Disable-NetAdapterBinding -Name "<Name に出た名前>" -ComponentID oracle_VBoxNetLwf
Restart-NetAdapter -Name "<Name に出た名前>"
```

- うまくいけば、最初のコマンドで、`IPv4OperationalState` が `True`、`IPv4FailureReason` が `NoFailure` になります。
- 元に戻す時は、`Disable-NetAdapterBinding` を `Enable-NetAdapterBinding` に替えて、同じ 2 行を打ちます (アダプターのプロパティの一覧で、チェックを入れ直しても同じです)。
- 外すと、その NIC では、VirtualBox のブリッジ接続が使えなくなります (NAT とホストオンリーは使えます)。VirtualBox を更新した時に、外したものが元に戻るかは、確かめていません。
- ブリッジ接続を使わないなら、VirtualBox のインストーラーの「Custom Setup」の画面で、「VirtualBox Bridged Networking」を「Don't install」にすると、このドライバーそのものが入りません。
- 確かめたのは、VirtualBox 7.1.6 と、1 つの NIC (RSS の無い USB の 10GbE アダプター) の組み合わせだけです。

## このスクリプト集について

- コードは、AI (Claude Code) が書いたものです。私の PC で動かして、本物の iperf3 の値と合うことを確かめています。
- iperf3 の公式の実装ではありません。iperf3 は、ESnet が開発しているソフトウェアです (<https://github.com/esnet/iperf>)。このリポジトリに、iperf3 のコードは含まれていません (プロトコルの手順を、別に実装したものです)。
- 確かめた環境: Windows 11 Pro、Windows PowerShell 5.1、Realtek RTL8159 の USB 10GbE アダプター (チップセットの USB 3.2 のコントローラーに直結)、相手は Ubuntu 24.04 の iperf3 3.16。
- 無保証です。

## ライセンス

MIT License です。[LICENSE](LICENSE) を見てください。
