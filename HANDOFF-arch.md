# 引継ぎ書: Arch Linux を SanDisk に追加する (2026-11-22)

対象: `multiboot-on-prodesk` を ProDesk の Ubuntu 上で作業する人(またはエージェント)。先に `LOG.md` を読むこと
(特に手順 17・18・23〜29)。root が必要な操作はすべてユーザーが実行する。エージェントは sudo を使わない。

## 1. 決定事項

| 項目 | 決定 | 理由 |
|---|---|---|
| インストール方法 | 動いている Ubuntu から、Arch 公式の bootstrap tarball + chroot | Arch の ISO は Secure Boot 用の署名がなく起動できない。Secure Boot を切ると BitLocker(PCR7)が回復キーを要求する |
| 置き場所 | `vg_multiboot` に LV `arch`、**150 GB、ext4、暗号化なし** | ext4 の検討は LOG.md 手順 30 |
| 起動方式 | MOK 署名の **UKI** を `\EFI\arch\` に置き、Master GRUB(SanDisk の `\EFI\BOOT\grubx64.efi`)の menuentry から chainload | shim 16.1 が MokList で検証する。Arch には shim も GRUB も入れない |
| UKI | `arch-linux.efi`(linux)と `arch-linux-lts.efi`(linux-lts)、どちらも autodetect。**2026-11-22 変更**: 当初の LTS は `arch-linux-lts-fallback.efi`(autodetect なし)だったが、243 MB あり実機で起動しなかったため作り直した(LOG.md 手順 48) | 片方が壊れても、もう片方で起動できる |
| 署名鍵 | **TPM の中で生成した RSA 2048 鍵**(tpm2-openssl)。新しい証明書を MOK に登録する | カーネル更新のたびに自動で署名できる。鍵は TPM から出ない |
| 予備の鍵 | YubiKey の MOK 鍵(PIV slot 82、登録済み)は MokList に残す | TPM をクリアしたとき、YubiKey で署名して作り直す |
| ESP のマウント先(Arch) | `/efi` | Arch が書くのは `\EFI\arch\` だけ |

TPM: Infineon `IFX0763`、ファームウェア 7.63(`0x0007003F` / `0x000D1900`)。ROCA(7.0〜7.61 が該当)は修正済みの版。

## 2. 守ること(ESP の README と同じ)

- Arch に `grub`・`systemd-boot` をインストールしない。`bootctl install` は絶対に実行しない。`\EFI\BOOT` と `\EFI\debian` に
  書き込まない。
- Arch が ESP に書くのは `\EFI\arch\` の UKI だけ。`\EFI\arch\` は manifest の対象外(`\EFI\ubuntu\` と同じ扱い)。
- GRUB のメニューは workspace の `esp/grub/grub.cfg` を直し、`build-esp.sh` → `qemu-test-esp.sh` → `sudo deploy-esp.sh`
  の順で反映する。
- 署名していない UKI を ESP に置かない。ESP には常に「前回署名できた UKI」が残るようにする。
- MokList から Canonical の CA を消さない(LOG.md 手順 28)。

## 3. 事前確認(読むだけ、変更なし) — 2026-11-22 実施済み

結果: VFree 716.51 GB。永続ハンドルは `0x81000001` `0x81000002` `0x81000009` `0x81010001`(どれも Windows または
ファームウェアのもの。触らない)。`ownerAuthSet: 0`、`endorsementAuthSet: 0`。
→ tpm2-openssl の既定(owner 階層に標準テンプレートで一時的な primary key を作り、その下に鍵を作る)で作れる。
`parent` オプションは使わない。TPM の NV には何も書かないので、BitLocker が使う領域には影響しない。

実行したコマンド:

```bash
sudo vgs vg_multiboot
sudo tpm2_getcap handles-persistent
sudo tpm2_getcap properties-variable | grep -iE 'ownerAuthSet|endorsementAuthSet'
```

- `vgs`: VFree が 150 GB 以上あること(LOG.md 時点で約 716 GB)。
- `handles-persistent`: `0x81000001`(Windows などが作る SRK)があるかを確認する。
- `ownerAuthSet`: **1 の場合**、tpm2-openssl の既定(owner 階層にその場で primary key を作る)は owner の認証値が必要になり、
  失敗する。そのときは親を既存の SRK(`0x81000001`)にする(5 節の `parent` オプション)。どちらになるかで 5 節のコマンドが変わる。

## 4. インストール(Ubuntu から、root で実行)

スクリプト化済み: `scripts/arch-install.sh`(手順ごとに `lv` `base` `config` `secureboot` `uki` `umount`)と、post hook の
`scripts/arch-uki-sign`。設定値: ユーザー `umireon`、ホスト名 `prodesk-arch`、`LANG=en_US.UTF-8`(ja_JP.UTF-8 も生成)、
キーボードは JIS(コンソール `jp106`、X11/Wayland `jp`/`jp106`)、RTC は UTC(Ubuntu と同じ)、NetworkManager、
root はロックして wheel + sudo。デスクトップ(KDE Plasma)は初回起動の後に入れる。
`/efi` は `noauto,x-systemd.automount,umask=0077`(使うときだけマウントされる)。
以下は元の計画(スクリプトはこれに沿っている)。

1. **LV の作成とフォーマット**
   ```
   lvcreate -L 150G -n arch vg_multiboot
   mkfs.ext4 -L arch /dev/vg_multiboot/arch
   ```
2. **bootstrap tarball の取得と検証** — 済み: `scripts/arch-fetch-bootstrap.sh`(root 不要)。
   2026.11.01 の tarball(sha256 `655bc998…339c`、archlinux.org の sha256sums.txt と一致)、署名は
   Pierre Schmitz `3E80CA1A…54449A5C` で Good signature。以下はその元の計画。
   - `archlinux-bootstrap-x86_64.tar.zst` と `.sig` を日本のミラー(または geo.mirror.pkgbuild.com)から取得する。
   - 署名を、Arch のリリース署名鍵で検証する。鍵は WKD(`gpg --auto-key-locate clear,wkd --locate-external-key
     pierre@archlinux.org`)で取得し、指紋を archlinux.org/download のページの記載と照合する。
   - 取得したファイルと sha256 は `inputs/arch/` に記録する(Debian の入力と同じ扱い)。
3. **bootstrap 環境に入り、LV にインストール**
   - tarball を `/tmp/archboot` に展開する。LV を `/tmp/archboot/root.x86_64/mnt` に、ESP(Ubuntu の `/boot/efi`)を
     `.../mnt/efi` に bind mount する。
   - `/tmp/archboot/root.x86_64/bin/arch-chroot /tmp/archboot/root.x86_64` で入る。
   - `pacman-key --init && pacman-key --populate archlinux` を実行し、mirrorlist を設定する。
   - `pacstrap -K /mnt base linux linux-lts linux-firmware intel-ucode lvm2 e2fsprogs systemd-ukify sbsigntools
     tpm2-tools tpm2-openssl mokutil networkmanager sudo vim`
   - `genfstab -U /mnt >> /mnt/etc/fstab`。`/efi` の行は `umask=0077` にする。MAINT(NTFS)は必要なら `ntfs3` で
     `noauto` にする。
4. **基本設定**(`arch-chroot /mnt`)
   - タイムゾーン Asia/Tokyo、ロケール(en_US.UTF-8 と ja_JP.UTF-8)、ホスト名 `prodesk-arch`、root とユーザー、
     sudo、`NetworkManager.service`、`fstrim.timer`。
   - ブートローダーはインストールしない。
5. **TPM 鍵と MOK 証明書**(chroot の中で作る。arch-chroot が `/dev` を bind するので TPM が見える)
   ```
   install -d -m 700 /etc/kernel/secureboot
   cd /etc/kernel/secureboot
   openssl genpkey -provider tpm2 -algorithm RSA -pkeyopt bits:2048 \
     [-pkeyopt parent:0x81000001] -out mok-tpm.key           # TSS2 形式。この TPM でしか使えない
   openssl req -provider tpm2 -provider default -new -x509 -key mok-tpm.key -sha256 -days 36500 \
     -subj '/CN=ProDesk multiboot MOK (TPM)' \
     -addext 'basicConstraints=critical,CA:TRUE' -addext 'subjectKeyIdentifier=hash' \
     -addext 'authorityKeyIdentifier=keyid:always' -out mok-tpm.crt
   openssl x509 -in mok-tpm.crt -outform DER -out mok-tpm.cer
   ```
   - `mok-tpm.crt` と `mok-tpm.cer` は workspace の `mok/tpm/` にコピーし、SHA1 を LOG.md に記録する。秘密鍵の
     ファイル(`mok-tpm.key`)は TPM でしか使えないが、workspace には置かない。
   - Ubuntu から `sudo mokutil --import mok/tpm/mok-tpm.cer` を実行する(MokList はディスクに依らず共通)。
     次の再起動で MokManager の「Enroll MOK」が開く。
6. **UKI**
   - `/etc/kernel/cmdline`: `root=/dev/vg_multiboot/arch rw`
   - `/etc/mkinitcpio.conf` の HOOKS: Arch の既定(systemd 系)に `lvm2` を `block` と `filesystems` の間に足す。
   - preset:
     - `linux.preset` は `default_uki=/efi/EFI/arch/arch-linux.efi` のみ。
     - `linux-lts.preset` は `fallback_uki=/efi/EFI/arch/arch-linux-lts-fallback.efi`(`-S autodetect`)のみ。
     - 未署名の UKI を ESP に置かないため、実際の出力先は `/var/lib/uki-staging/` にし、post hook で署名してから
       `/efi/EFI/arch/` にコピーする。
   - post hook `/etc/initcpio/post/uki-sign`: TPM の鍵で署名し、次の 3 つを確認してから ESP にコピーする。
     失敗したら ESP の UKI はそのまま残す。
     - 署名者が `ProDesk multiboot MOK (TPM)` であること。
     - `.sbat` があること。
     - 全セクションが SectionAlignment の境界に揃っていること(build-esp.sh の `check_efi` と同じ)。
7. **chroot を出て片付け**: アンマウントする。この時点では、まだ GRUB のメニューに Arch がない。

## 5. QEMU で確認してから反映する

1. `esp/grub/grub.cfg` に次の 2 項目を足す。
   ```
   menuentry "Arch Linux" --id arch {
   	rmmod peimage
   	chainloader /EFI/arch/arch-linux.efi
   }
   menuentry "Arch Linux (LTS, fallback)" --id arch-lts {
   	rmmod peimage
   	chainloader /EFI/arch/arch-linux-lts-fallback.efi
   }
   ```
2. `build-esp.sh` でビルドする。`qemu-test-esp.sh` は、`\EFI\arch\` もテスト用ディスクにコピーし、VM の MokList に
   `mok-tpm.cer` を最初から入れるように拡張する(`virt-fw-vars --add-mok`)。
3. **合格条件**: GRUB から UKI が起動し、カーネルが動き出すこと(VM には Arch の LV がないので、initramfs で
   ルートを待って止まるのは想定どおり)。署名を外した UKI が `bad shim signature` で拒否されること。
4. `sudo deploy-esp.sh` で反映する。再起動し、MokManager で TPM の証明書を登録してから、GRUB の「Arch Linux」で
   起動する。

## 6. 起動後

- `mokutil --sb-state`、`bootctl status`(表示のみ。install はしない)、`journalctl -b` でエラーがないか確認する。
- `pacman -Syu` でカーネルを更新し、post hook が署名して `\EFI\arch\` を差し替えることを確認する。
- 結果を LOG.md に記録する。

## 7. 未確認の点(作業の中で確かめる)

1. **署名ツール**: sbsign は OpenSSL の engine API しか使えず、tpm2-openssl(provider)を直接は使えない。
   使う候補は次の 2 つ。どちらにするかは 4 節 5 の段階で試して決める。
   - systemd 257 以降の `systemd-sbsign --private-key-source=provider:tpm2`
   - ukify の対応オプション

   → 途中経過: bootstrap 2026.11.01 の systemd は 262.1。`systemd-sbsign --help` に
   `--private-key-source=SOURCE (file, provider:PROVIDER, engine:ENGINE)` があることを確認した。
   `--private-key-source=provider:tpm2 --private-key=/etc/kernel/secureboot/mok-tpm.key` で TSS2 形式の鍵ファイルを
   読めるかどうかは、chroot の中で実際に署名して確かめる。
2. **mkinitcpio の UKI のセクション配置**: HP のファームウェアは、境界に揃っていないセクションで止まる(rEFInd の件)。
   mkinitcpio が UKI をどう組み立てるか(ukify か objcopy か)を確認し、揃っていなければ ukify で作る。
3. ~~**Master GRUB(Debian GRUB 2.12)→ UKI の chainload**~~ → QEMU で問題が見つかり解決した(LOG.md 手順 38)。Master GRUB の
   `peimage` で読み込むと、shim 16 が UKI を記録しないため、systemd-stub の内側のカーネルが拒否される。
   Arch の menuentry では `rmmod peimage` してから chainload する。
4. ~~**TPM の親鍵**: 3 節の `ownerAuthSet` の結果次第。~~ → 既定でよい(3 節)。
5. **Arch のリリース署名鍵**: 指紋は、取得するときに archlinux.org の download ページで照合する(この文書には書かない)。
