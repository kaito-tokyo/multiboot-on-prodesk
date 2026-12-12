# 引継ぎ書: rEFInd を廃止し、Debian 署名の systemd-boot に置き換える (2026-11-21 10:55)

> **状況(引き継ぎ後に追記):** 4・5 節は実施済み。systemd-boot は 257.13-1~deb13u1(文書中の 257.9 より新しい版)を使用。
> Hyper-V の確認 1〜3 はすべて合格し、9 節の未確認点のうち「PE 配置」「systemd-boot から起動した MokManager での登録」
> 「MOK 署名 EFI の起動(VM 上)」「Ubuntu 26.04.1 ISO の shim の署名者(MS UEFI CA 2011)」は解消した。結果は LOG.md。
> 残りは 6 節(SanDisk への再書き込み)と 7 節(実機での初回起動)。

対象: `multiboot-on-prodesk` を Windows / WSL 側で作業する人(またはエージェント)。
前提として `LOG.md` を先に読むこと。この文書は LOG.md の「Next steps 2」以降を置き換える。
この文書を書いた時点では、`scripts/` と `esp/` のファイルはまだ一切変更していない。

## 1. 何が起きたか

10:45 頃、SanDisk への ESP 書き込み(10:23、readback 一致)の後、実機の F9 から SanDisk で初回起動した。
MokManager に進む前に、次の表示で止まった(写真: `logs/screens/hw-01-dxe-update-mem-attrs.jpg`)。

```
Invalid call dxe_update_mem_attrs(addr:0x7E752680-0x7E75367F, size:0x1000, +r, -wx)
 addr is not page aligned
```

この時点で MOK はまだ何も登録されていない。NVRAM に中途半端な状態は残っていない。Windows は影響を受けていない。

## 2. 原因(確認済み)

ビルドに使った Ubuntu の `refind_0.14.2-2.1` の `refind_x64.efi` を objdump で確認した。
`SectionAlignment` は `0x1000` なのに、`.sbat` だけが VMA `0x989680` に置かれている(4KiB 境界に揃っていない)。

```
SectionAlignment  00001000
SizeOfImage       0098a000
  7 .sbat  00000096  0000000000989680  ...
```

写真のアドレスの下位 12bit は `0x680` で、`.sbat` の VMA の下位 12bit と一致する。
`.sbat` の実サイズ `0x96` をページ単位に切り上げると `0x1000` で、写真の size とも一致する。
Debian shim 16.1 は、読み込んだイメージの各セクションにページ属性を設定する。そのとき境界に揃っていない `.sbat` に当たり、HP のファームウェアでは先に進めなくなる。
sbsign は署名を付けるだけでセクション配置は変えないので、署名後の `\EFI\BOOT\grubx64.efi` も同じ形をしている。
Hyper-V Gen2 では再現しなかった。ファームウェアのメモリ属性の扱いが違うためだと推測しているが、確認はしていない。

上流の報告:

- rhboot/shim #803「Shim 16.1-8: Invalid call dxe_update_mem_attrs, addr is not page aligned」(2026-06、open)。rEFInd の `.sbat` の配置が原因と特定済み。機種によって警告だけの場合と停止する場合がある。rEFInd 側での修正はまだ入っていない。
- rhboot/shim #835(2026-10、open)。Fedora shim 16.1-7 と MOK 署名 rEFInd 0.14.2 の組み合わせで、今回と同じ `0x680` のずれで停止する。

`.sbat` を外して `0x59000` に付け直せば直ることは手元で確かめた。元のバイナリとの差は、タイムスタンプ・SizeOfImage・CheckSum・`.sbat` の VMA の 10 バイトだけだった。
ただし、上流の開発がほぼ止まっている rEFInd に自前の修正版を持ち続けることになるので、この方法は採らないことにした(下記)。

## 3. 決定

二段目のローダーを rEFInd から systemd-boot に変える。
使う物は Debian 13 の `systemd-boot-efi-amd64-signed` で、Debian の署名サービスで署名されている。sources.debian.org の時点(2026-11)では trixie に 257.9+1~deb13u1 がある。

新しい起動チェーン:

```
firmware db (MS UEFI CA 2011)
 └ \EFI\BOOT\BOOTX64.EFI   Debian 13 shim 16.1 (今のまま、MS UEFI CA 2011 署名)
    └ \EFI\BOOT\grubx64.efi  systemd-boot (Debian 署名。shim の vendor 鍵で検証される、MOK 不要)
       └ \EFI\<distro>\shimx64.efi  /loader/entries/*.conf の efi キーで chainload
```

この構成にする理由:

- 二段目が Debian の鍵で検証されるので、ローカルの MOK 鍵で署名するのは Arch の分だけになる。sbsign の工程はビルドから消える。
- systemd 253 以降は自前の ELF→PE 変換で PE を作る。Ubuntu の systemd-boot-efi 255.4 を確認したところ、全セクションが 4KiB 境界にあり、DllCharacteristics `0x160`(NX_COMPAT を含む)だった。#803 にも、systemd-boot や UKI では警告が出なかったという報告がある。
- systemd-boot は自分の ESP の `/loader/entries` しか読まず、他のディスクを探さない。BLS の規定で、`efi` キーで参照できるのは同じパーティション内のファイルだけになっている。そのため、内蔵 NVMe の Windows を shim 経由で起動する経路(BitLocker PCR7 の問題)が設定ではなく構造で存在しなくなる。rEFInd の `dont_scan_*` で隠していた物はすべて不要になる。
- 外した案: Debian 署名の GRUB は、`/EFI/debian/grub.cfg` を読む作りなので、後で入れる Debian 本体の GRUB 設定と衝突する。ブートマネージャーを置かない案は、2023 署名だけの shim を 2011 署名の shim から chainload する手段がなくなるので成立しない。

## 4. build-esp.sh の変更内容

### 4.1 systemd-boot の取得と検証

shim と同じ検証の連鎖にする。gpgv で trixie の `InRelease` を検証し、そこから `main/binary-amd64/Packages.xz` の hash、`systemd-boot-efi-amd64-signed` の .deb の SHA256 の順にたどる。
trixie と trixie-updates の両方に版があるので、使う版・.deb の sha256・取り出した EFI の sha256 を LOG.md に記録すること。

EFI バイナリは .deb の中の `usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` を想定している。この名前は未確認なので、`dpkg-deb -c` で確かめる。

取り出した後、次の 2 点を確認する。

1. 署名: `sbverify --list` で署名者を記録する。osslsigncode でもよい。Debian Secure Boot CA の系統であることを確かめる。
2. PE 配置: 全セクションの VMA が SectionAlignment の倍数であることを確かめる。WSL の awk は mawk なので bash の算術で書く。

PE 配置の検査:

```bash
SA=$(( 0x$(objdump -p "$SDB" | awk '/^SectionAlignment/{print $2}') ))
while read -r _ name _ vma _; do
  (( 0x$vma % SA == 0 )) || { echo "unaligned section $name at 0x$vma"; exit 1; }
done < <(objdump -h "$SDB" | grep -E '^ +[0-9]+ ')
objdump -h "$SDB" | grep -q ' \.sbat ' || { echo "no .sbat"; exit 1; }
```

検証が通った物を `$T/EFI/BOOT/grubx64.efi` に置く(リネームのみで、署名はしない)。

### 4.2 ESP から外す物

`refind_x64.efi` の sbsign、`EFI/BOOT/refind.conf`、`EFI/BOOT/icons`、`~/mb-tools/root` の refind パッケージへの依存。
`esp/refind.conf` は消さずに `esp/abandoned-refind/` へ移すことを提案する(USB パススルーの扱いに合わせる)。

### 4.3 MOK 関係は残す

MOK 鍵の生成と `mok/multiboot-mok.cer`(Arch の署名用)、`mok/microsoft-uefi-ca-2023.cer`(2023 署名の shim 用)は今のまま ESP に置く。

### 4.4 ESP に追加するファイル

作業フォルダには `esp/loader/` として置き、CRLF を除いてコピーする。

`/loader/loader.conf`:

```
timeout 10
editor no
auto-entries no
auto-firmware yes
secure-boot-enroll off
console-mode keep
```

`auto-entries no` は、同じ ESP にある Windows などの自動検出を切る設定。
`editor no` は、Secure Boot 下でメニューのエントリを書き換えさせないための設定。

`/loader/entries/mokmanager.conf`:

```
title    MokManager
sort-key zz-mokmanager
efi      /EFI/BOOT/mmx64.efi
```

ディストリのエントリは、各インストール後に足す。例: `/loader/entries/ubuntu.conf`

```
title    Ubuntu
sort-key 10-ubuntu
efi      /EFI/ubuntu/shimx64.efi
```

### 4.5 その他の更新

`multiboot/backup-EFI-BOOT/` には、`BOOTX64.EFI`・`grubx64.efi`(systemd-boot)・`mmx64.efi` と `loader/` の写しを入れる。
`manifest.sha256` の対象もこれに合わせて更新する。

## 5. Hyper-V での回帰テスト

`make-test-disk.sh` と `vmctl.ps1` で、今までと同じ VM 構成(Gen2、Secure Boot ON、テンプレート「Microsoft UEFI Certificate Authority」)を使う。
Hyper-V では元の alignment 停止が再現しないので、このテストは「新しい構成が壊れていないこと」の確認にしかならない。

確認する項目:

1. 初回起動で MokManager を経由せず、そのまま systemd-boot のメニューが出ること。二段目は Debian 署名なので、これが正しい動き。
2. MokManager エントリから「Enroll key from disk」で `\mok\microsoft-uefi-ca-2023.cer` と `\mok\multiboot-mok.cer` を登録でき、再起動後に MokList に入っていること。shim から自動で起動されるのではなく、systemd-boot から MokManager を起動して登録が通るかどうかは**未確認**で、ここが一番の確認点。
3. テストディスクだけに Debian の shim のサンプルを `\EFI\debian\shimx64.efi` として置き、エントリから chainload して Debian GRUB まで進むこと(以前の `16`・`17` と同じ確認)。

画面は `logs/screens/` に、新しい通し番号で保存する。

もし 2 が通らない場合の代替: Ubuntu のインストール後に Linux から `mokutil --import` で予約し、再起動時に shim が自分で起動する MokManager で登録する。
ただし、Ubuntu 26.04.1 のインストールメディアの shim が 2023 署名だけの場合、2023 CA を登録する前はインストーラー自体が起動しない可能性がある。ISO 内の `EFI/boot/bootx64.efi` の署名者を osslsigncode で先に確認しておくこと(未確認)。

## 6. SanDisk への再書き込み

新しい `esp.img` の sha256 を build-esp.sh の出力から取り、管理者の PowerShell 7 で次を実行する。

```powershell
& "$HOME\Syncthing\Workspaces\multiboot-on-prodesk\scripts\write-esp.ps1" -ExpectedSha256 <新しい値>
```

write-esp.ps1 は SanDisk を初期化してから書き込む。パーティション 2 はまだ空なので、失うものはない。

## 7. 実機での初回起動(新しい手順)

F9 で SanDisk を選ぶ。

**合格条件:** `dxe_update_mem_attrs` の表示が出ず、systemd-boot のメニューが出ること。

その後、MokManager エントリで 2 つの証明書を登録して再起動する。
Hyper-V の確認 2 が通らなかった場合は、5 節の代替に従う。

## 8. 今後守る規則

以下は README.txt と LOG.md にも書くこと。

- どのディストリでも `systemd-boot` パッケージを入れない。`bootctl install` も実行しない。`bootctl install` は `\EFI\BOOT\BOOTX64.EFI` を上書きするので、shim の起動チェーンが壊れる。
- ESP に `/loader/entries` があるので、kernel-install が使われる構成ではカーネルが ESP(1GiB)にコピーされる。Ubuntu・Debian・Arch の標準構成では起きない想定だが、インストール後に ESP の空き容量を確認する。
- インストーラーに `\EFI\BOOT` を書かせない(removable path を使わない)。これは今までと同じ。
- Arch: ローダーとカーネルを MOK 鍵で署名する。ファイル名は自由でよい。systemd-boot には grubx64.efi を隠す必要がないので、rEFInd 時代の「grubx64.efi という名前にしない」という制約は消える。

## 9. 未確認の点

- Debian 署名の systemd-boot 257 そのものの PE 配置。Ubuntu の 255 で確認しただけ。4.1 の検査で確定させる。
- systemd-boot から起動した MokManager で登録できるか(5 節の確認 2)。
- MOK 署名の EFI(Arch)を systemd-boot が shim の検証経由で起動できるか。Arch の作業時に確認する。
- Ubuntu 26.04.1 の ISO に入っている shim の署名者。

## 10. 片付け

前回パッチ案として出した「rEFInd の `.sbat` の位置を直す objcopy の手順」は、この方針では不要なので適用しない。
LOG.md の「Cleanup when finished」は今のまま有効。
LOG.md の「Known cosmetic issue」(rEFInd のツールアイコンが二重に出る件)は、rEFInd を外すことで解消する。
