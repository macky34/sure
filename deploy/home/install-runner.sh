#!/usr/bin/env bash
# コンテナの中で、GitHub Actions の self-hosted runner を登録する。
# create-lxc.sh に RUNNER_REPO を渡すと呼ばれる。登録用トークンは標準入力から読む。
#   install-runner.sh <リポジトリのURL>
#   install-runner.sh --download-only <フォルダ>
#
# runner のジョブは、このコンテナの root と同じことができる。公開リポジトリには
# 登録しない。他人のプルリクエストのコードが動くおそれがある。
set -euo pipefail

die() { echo "[runner] エラー: $*" >&2; exit 1; }

download() {
  local dir=$1 tmp asset name url digest
  tmp=$(mktemp -d)
  curl -fsSL --retry 3 -o "$tmp/release.json" https://api.github.com/repos/actions/runner/releases/latest
  asset=$(python3 - "$tmp/release.json" <<'PY'
import json, re, sys
for asset in json.load(open(sys.argv[1]))["assets"]:
    if re.fullmatch(r"actions-runner-linux-x64-[\d.]+\.tar\.gz", asset["name"]):
        print(asset["name"], asset["browser_download_url"], (asset.get("digest") or "").removeprefix("sha256:"))
PY
)
  read -r name url digest <<<"$asset"
  [ "${#digest}" = 64 ] || die "runner の配布物かチェックサムが見つかりません"
  curl -fsSL --retry 3 -o "$tmp/$name" "$url"
  echo "$digest  $tmp/$name" | sha256sum --check --quiet || die "チェックサムが一致しません"
  install -d "$dir"
  tar -xzf "$tmp/$name" -C "$dir"
  rm -rf "$tmp"
}

if [ "${1:-}" = "--download-only" ]; then
  download "${2:?フォルダを指定してください}"
  exit 0
fi

repo=${1:?リポジトリのURLを指定してください}
dir=/opt/actions-runner
user=ops-runner

[ "$(id -u)" = 0 ] || die "root で実行してください"
if [ -f "$dir/.runner" ]; then
  echo "[runner] 登録済みです"
  exit 0
fi
# 未認証で見えるなら公開リポジトリ
if curl -fsS -o /dev/null "$repo" 2>/dev/null; then
  die "${repo} は公開リポジトリです。runner は非公開リポジトリにだけ登録します"
fi
read -r token
[ -n "$token" ] || die "登録用トークンがありません"

DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends sudo >/dev/null
id "$user" >/dev/null 2>&1 || useradd --system --create-home --shell /bin/bash "$user"
echo "$user ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/ops-runner
chmod 0440 /etc/sudoers.d/ops-runner

download "$dir"
chown -R "$user:" "$dir"
cd "$dir"
./bin/installdependencies.sh >/dev/null
sudo -u "$user" ./config.sh --unattended --replace --url "$repo" --token "$token" --name kakeibo --labels kakeibo
./svc.sh install "$user"
./svc.sh start
