# samba-docker-distroless

Debian trixie の Samba から `smbd` の実行に必要なものだけを集め、
`gcr.io/distroless/base-debian13` に載せた Samba イメージ。シェルと
パッケージマネージャは含まない。

- イメージ: `ghcr.io/nananek/samba-docker-distroless`
- ビルド元: `debian:trixie-slim` の `samba` / `samba-common-bin` / `smbclient`
- ランタイム: `gcr.io/distroless/base-debian13`
- アーキテクチャ: `linux/amd64`
- `smbd` は root（445 番の bind と共有ユーザーへの setuid のため）

## タグ

| タグ | 契機 |
|---|---|
| `nightly` | `main` への push、日次ビルド、workflow_dispatch |
| `nightly-YYYYMMDD` | `main` への push、日次ビルド |
| `samba-<upstream version>` | すべてのビルド（例: `samba-4.22.4`） |
| `sha-<7桁>` | すべてのビルド |
| `latest`, `X.Y.Z`, `X.Y` | `v*` タグ |

`nightly` は可変タグ。`debian:trixie-slim` と
`gcr.io/distroless/base-debian13:latest` をタグで追従するので、日次ビルドで
新しい Samba / distroless を拾う。

## 使い方

```yaml
services:
  samba:
    image: ghcr.io/nananek/samba-docker-distroless:nightly
    restart: unless-stopped
    ports:
      - "445:445"
    environment:
      TZ: Asia/Tokyo
    volumes:
      - /srv/storage:/srv/storage
      - ./smb.conf:/etc/samba/smb.conf:ro
      - samba-private:/var/lib/samba
      - samba-cache:/var/cache/samba
      - samba-log:/var/log/samba
    tmpfs:
      - /run/samba
      - /tmp
    read_only: true
    cap_drop: [ALL]
    cap_add:
      - CHOWN
      - DAC_OVERRIDE
      - DAC_READ_SEARCH
      - FSETID
      - FOWNER
      - SETGID
      - SETUID
      - NET_BIND_SERVICE
```

`smb.conf` は `config/smb.conf` を元にする。ホストの `[Storage]` を
`/srv/storage` に移した例が入っている。Debian のサンプルにある
`obey pam restrictions = yes`、`unix password sync = yes`、
`pam password change = yes`、`passwd program`、`panic action` は、
distroless に PAM モジュールや `/usr/bin/passwd` が無いため使わない。

初回のユーザー追加:

```sh
docker compose run --rm --entrypoint /usr/bin/smbpasswd samba -a smbuser
docker compose run --rm --entrypoint /usr/bin/pdbedit samba -L
```

`smbuser` はイメージの `/etc/passwd` にある uid 1000 のユーザー。
自分の環境に合わせて変更する。

既存のホスト Samba から移す場合:

```sh
sudo systemctl stop smbd nmbd
docker volume create samba-private
docker run --rm -v samba-private:/target -v /var/lib/samba:/source:ro \
  alpine cp -a /source/. /target/
cp config/smb.conf ./smb.conf
# path / valid users を確認
docker compose up -d
```

`/var/lib/samba` には `passdb.tdb` と `secrets.tdb` が入っている。機械 SID ごと
移すので、既存の Samba ユーザーはそのまま使える。

## 注意点

- SMB3 暗号化を必須にしている（`server smb encrypt = required`）。
  SMB3 対応クライアントが必要。`server min protocol = SMB3`。
- **root の distroless** を使う。`smbd` が 445 を bind し、接続ごとに共有
  ユーザーへ `setuid` するため。`nonroot` では動かない。コンテナは
  セキュリティ境界ではないので、ホスト側の権限分離は別に考える。
- Docker が rootless のときは、コンテナの root がホストの実行ユーザーに
  写像される。共有ディレクトリの所有者がそのユーザーなら、共有に
  `force user = root` を置くと書き込める。rootful Docker でディレクトリが
  `1000:1000` の場合は `force user = smbuser` にする。root のままにすると
  作成ファイルが root 所有になる。
- イメージの `/etc/passwd` は `root`, `smbuser` (uid 1000), `nobody`。
  `/etc/group` は `smbuser` (gid 1000) と `sambashare` (gid 988)。
  ホストの uid/gid が違う場合は `rootfs/etc/passwd` / `group` を直す。
- `nmbd` は既定では起動しない。SMB2/3 だけなら不要。NetBIOS が必要なら
  同じイメージを `--entrypoint /usr/bin/tini -- /usr/sbin/nmbd -F --debug-stdout`
  で別サービスにし、`disable netbios = no` と 137/138 を開ける。
- 印刷は無効。`load printers = no`、`disable spoolss = yes` を入れている。
- `vfs objects = fruit streams_xattr` は macOS の Time Machine 用。モジュールは
  イメージに含めている。
- `samba-private` volume には Samba のパスワードハッシュと SID が入る。
  `/mnt/docker` のバックアップ対象（`/var/lib/docker/volumes`）に含めているなら
  そのまま戻せる。
- ヘルスチェックは `smbclient -L localhost -N`。`map to guest = bad user` と
  `nobody` を前提にしている。

## ビルドとテスト

```sh
make image
make test
```

`make test` は `scripts/smoke-test.sh` を実行する。`testparm`、`smbpasswd` での
ユーザー作成、`smbd` 起動、`smbclient` での一覧と書き込み、シェル不在、
イメージサイズを確認する。

nightly は `.github/workflows/nightly.yml`。amd64 をビルドして smoke test を
通してから `ghcr.io` へ push する。`samba-<version>` タグは `smbd --version`
から作る。

Debian の base image に CA が入っていないため、`build/ca-certificates.crt` を
seed し、apt は TLS 検証を切って取得する（Release とパッケージ署名は検証される）。

## セキュリティ

- イメージに shell / apt / dpkg は無い。
- `smbd` は root で動くが、接続処理は `setuid` で共有ユーザーに落ちる。
- `passdb.tdb` / `secrets.tdb` はイメージに含めない。ボリュームで渡す。
- 公開イメージにはホストのパスワードや鍵を含めない。
