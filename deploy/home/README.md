# 自宅サーバーへの設置

Proxmox VE に専用のLXCコンテナを1つ作り、その中のDockerで家計簿を動かします。設定はすべてこのフォルダにあり、コンテナの中の `ansible-pull` がこのリポジトリを読んで反映します。

## はじめての設置

Proxmoxのホストのシェルで、rootとして実行します。

```bash
curl -fsSLO https://raw.githubusercontent.com/macky34/sure/main/deploy/home/create-lxc.sh
bash create-lxc.sh
```

- 既定はCPU 2、メモリ4GB、ディスク24GB、IPアドレスはDHCPです。変えるときは `IP=192.0.2.10/24 GW=192.0.2.1 bash create-lxc.sh` のように渡します。使える変数はスクリプトの先頭にあります。
- 同じ名前のコンテナがあるときは作り直さず、設置だけをやり直します。
- 非特権LXCでDockerを動かすため、Proxmox VE 9.1以降を前提にしています。それより古い版では、`Docker の中でコンテナが動くか確かめる` で止まることがあります。

終わったら、表示されたアドレスを開いて最初のアカウントを作り、**設定 → セルフホスト → オンボーディング** で新規登録を閉じてください。

### コンテナの中をGitHub Actionsから操作する（任意）

`RUNNER_REPO` に非公開リポジトリを渡すと、最後に登録用トークンを聞き、self-hosted runnerを入れます。

```bash
RUNNER_REPO=https://github.com/<アカウント>/<非公開リポジトリ> bash create-lxc.sh
```

runnerのジョブはコンテナのrootと同じことができ、家計簿のデータと `.env` も読めます。公開リポジトリには登録できないようにしています。

## 秘密の値

`SECRET_KEY_BASE` とデータベースのパスワードは、初回にコンテナの中で作られます。さくらのAIとCloudflareのトークンは、コンテナの中で次のコマンドに入力します。どれも `/opt/kakeibo/.env` だけに置かれ、このリポジトリには入りません。

| コマンド | 内容 |
|---|---|
| `kakeibo-sakura --set-token` | さくらのAIのトークンを入れ、会話・データの呼び出し・自動分類を確かめてから反映する |
| `kakeibo-sakura` | 今の設定で確認だけを行う。無料枠を最大4リクエスト使う |
| `kakeibo-up --set-tunnel` | Cloudflare Tunnelのトークンを入れて起動する |
| `kakeibo-update` | `main` に合わせて更新する。イメージが変わるときは、先にバックアップを取る |

コンテナには、Proxmoxのホストで `pct enter <番号>` を実行して入ります。

## 外出先から見る

1. CloudflareのダッシュボードでTunnelを作り、公開ホスト名の転送先を `http://web:3000` にする。
2. 同じホスト名にAccessのアプリケーションを作り、自分のメールアドレスだけを許可する。**トンネルを起動する前に済ませる。**
3. `kakeibo-up --set-tunnel` を実行する。

通信はCloudflareでいったん復号されます。

## バックアップと復元

毎日3時（日本時間）に、データベース、添付ファイル、設定をまとめて取り、14日分を残します。保存先はProxmoxのホストの `/var/lib/kakeibo-backup` で、コンテナを消しても残ります。

- `.env` を含むため、写しを外に置くときは暗号化してください。
- 同じディスクの故障には備えられません。別のディスクやNASにも写してください。バインドマウントなので、Proxmoxのバックアップ（vzdump）には入りません。

```bash
cd /opt/kakeibo
docker compose run --rm backup create    # 今すぐ取る
docker compose run --rm backup list

# 今の家計簿を、最新のバックアップの状態に戻す
docker compose stop web worker
docker compose run --rm backup restore latest
kakeibo-up
```

別のコンテナに復元するときは、バックアップのフォルダにある `restore.sh` を実行します。詳しくは [docs/hosting/docker.md](../../docs/hosting/docker.md#backups-upgrades-and-rollbacks) にあります。

## イメージ

`.github/workflows/home-image.yml` が `main` のコミットごとにイメージを作り、設置・再実行・バックアップ・復元を試してから `ghcr.io/macky34/sure:sha-<コミット>` として公開します。設置では、取り出したコミットと同じイメージだけを使います。公開されたものがないときは、同じコミットからコンテナの中で作ります。その間も動いている家計簿は止まりません。

コンテナの中で作ったイメージは公開されていないため、そのバックアップを別のマシンに復元するときは、先にそのマシンでも同じコミットのイメージを用意してください。

自宅のGitLabでテストとイメージ作成を行い、ボタンで反映する構成は [gitlab/README.md](gitlab/README.md) にあります。

## 約定メールの取り込み

`kabu-mail` は公開していません。配布物をコンテナの `/opt/kabu-mail.tar.gz` に置いて `kakeibo-update` を実行すると、`/opt/kabu-mail` に入ります。`/etc/kabumail` に `config.toml`、`imap.cred`、`sure.cred` がそろうまで、タイマーは動きません。`config.toml` の `url` は `http://127.0.0.1:3000` にします。
