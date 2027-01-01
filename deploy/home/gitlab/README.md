# 自宅GitLabでのテストと反映

GitHub Actionsの代わりに、自宅のProxmoxに置いたGitLabでテストとイメージ作成を行い、家計簿に反映します。コードとプルリクエストはGitHubに残します。GitLabは自宅のLANの中だけで使い、外部には公開しません。

1. `kakeibo/sync` が10分ごとにGitHubのブランチを取得し、`kakeibo/sure` に写す。
2. `kakeibo/sure` が [ci/sure.yml](ci/sure.yml) のテストを動かす。`main` はイメージも作り、GitLabのレジストリに置く。
3. `main` のパイプラインで **release** のボタンを押すと、`production` ブランチがそのコミットに動く。
4. 家計簿のコンテナが5分ごとに `production` を見て、変わっていれば自分で更新する。
5. 次の同期で、テストの合否だけがGitHubのコミットに付く。

## 設置

先に家計簿を[設置](../README.md)し、動くことを確かめておきます。次に、空いているIPアドレスを2つ決め、Proxmoxのホストのシェルでrootとして実行します。

```bash
curl -fsSLO https://raw.githubusercontent.com/macky34/sure/main/deploy/home/gitlab/create-vms.sh
GITLAB_IP=192.0.2.11/24 RUNNER_IP=192.0.2.12/24 GW=192.0.2.1 bash create-vms.sh
```

| VM | vCPU | メモリ（上限 / 下限） | ディスク |
|---|---|---|---|
| `kakeibo-gitlab` | 4 | 6GB / 3GB | 100GB |
| `kakeibo-runner` | 8 | 8GB / 2GB | 150GB |

- メモリはバルーニングします。Proxmoxが回収を始めるのは、既定ではホストの使用率が80%を超えてからです。
- 値は `GITLAB_MEMORY`、`GITLAB_MEMORY_MIN`、`RUNNER_CORES` などで変えられます。使える変数はスクリプトの先頭にあります。
- 同じ名前のVMがあるときは作り直さず、設置だけをやり直します。

終わったら、表示されたアドレスに `root` でログインし、パスワードを変えてください。証明書の警告は、自宅用の認証局を端末に入れると消えます。

```bash
ssh -i /root/kakeibo-ci/id_ed25519 debian@192.0.2.11 sudo cat /srv/gitlab/config/ssl/ca.crt
```

### 合否をGitHubに付ける

GitHubで[Fine-grained token](https://github.com/settings/personal-access-tokens/new)を作ります。対象は `macky34/sure` だけ、権限は **Commit statuses** の書き込みだけにします。次のコマンドに入力します。

```bash
ssh -t -i /root/kakeibo-ci/id_ed25519 debian@192.0.2.11 sudo kakeibo-gitlab-bootstrap --set-github-token
```

### 家計簿の取得元を切り替える

`main` のパイプラインで **release** を一度押してから、Proxmoxのホストで実行します。

```bash
curl -fsSLO https://raw.githubusercontent.com/macky34/sure/main/deploy/home/gitlab/connect-kakeibo.sh
bash connect-kakeibo.sh
```

GitHubの `main` から取得する形に戻すときは `bash connect-kakeibo.sh --github` を実行します。

## 日々の使い方

- **反映:** `main` のパイプラインで **release** を押す。結果は家計簿のコンテナで `journalctl -u kakeibo-update` を見る。
- **差し戻し:** 戻したいコミットのパイプラインで **release** を押す。データベースの形が変わった後は古い版が起動しないことがあるため、その場合はバックアップから戻す。
- **GitLabとRunnerの更新:** 版は [gitlab.yml](ansible/gitlab.yml) と [runner.yml](ansible/runner.yml) で固定している。変更を `main` に入れたら、両方のVMで `sudo kakeibo-ci-update` を実行する。
- **トークンと証明書:** `kakeibo-ci-update` が、期限の近いものを作り直す。トークンの期限は1年なので、少なくとも年に数回は実行する。
- **壊れたとき:** 正本はGitHubにあるため、VMを消して作り直せる。GitLabが止まっていても家計簿は動き続ける。

## 安全の境界

- 取得するのはフォーク本体のブランチだけで、他人のプルリクエストは取得しません。
- RunnerのVMからは、GitLab、DNS、インターネット以外への通信を、VM内のnftablesで止めます。
- テストは特権なしのコンテナで、開発者の権限で動きます。`production` ブランチと公開用のイメージには書けません。
- イメージ作成と反映のジョブはRunnerのVMのDockerを直接使うため、そのVMのrootと同じことができます。保護ブランチ（`main`）のジョブだけが使えます。
- 家計簿のコンテナに入る鍵は、GitLabにもRunnerにもありません。コンテナが持つのは読み取り用のトークンだけです。
