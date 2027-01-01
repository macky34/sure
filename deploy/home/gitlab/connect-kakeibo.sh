#!/usr/bin/env bash
# Proxmox VE のホストで実行し、家計簿のコンテナの取得元を自宅のGitLabに切り替える。
# 先にGitLabで「release」のボタンを押し、反映する版を決めておく。
#
#   bash connect-kakeibo.sh            GitLabから取得する
#   bash connect-kakeibo.sh --github   GitHubの main から取得する設定に戻す
set -euo pipefail

NAME=${NAME:-kakeibo}
STATE=${STATE:-/root/kakeibo-ci}

log() { echo "[kakeibo-ci] $*"; }
die() { echo "[kakeibo-ci] エラー: $*" >&2; exit 1; }

command -v pct >/dev/null || die "Proxmox VE のホストで実行してください"
id=$(pct list | awk -v n="$NAME" 'NR > 1 && $NF == n && !c++ { print $1 }')
[ -n "$id" ] || die "コンテナ ${NAME} がありません。先に create-lxc.sh で設置してください"
inside() { pct exec "$id" -- env LC_ALL=C.UTF-8 "$@"; }
# 途中で止まっても元の取得元のまま動くよう、設定は最後に置く。--clean は版が前に戻る切り替えのため
update() {
  inside ansible-pull --clean -U "$1" -C "$2" -d /opt/kakeibo-src -i localhost, deploy/home/ansible/site.yml "${@:3}"
}

if [ "${1:-}" = "--github" ]; then
  update https://github.com/macky34/sure.git main
  inside rm -f /etc/kakeibo/source.json
  log "GitHubの main から取得する設定に戻しました"
  exit 0
fi

gitlab=$(cat "$STATE/gitlab-address") || die "先に create-vms.sh を実行してください"
gitlab_ssh() {
  ssh -i "$STATE/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile="$STATE/known_hosts" \
    "debian@$gitlab" "$@"
}
repo=https://$gitlab/kakeibo/sure.git

credentials=$(gitlab_ssh sudo kakeibo-gitlab-bootstrap --new-deploy-token)
field() { python3 -c 'import json, sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1" <<<"$credentials"; }
user=$(field username)
token=$(field token)

inside install -d -m 0755 /etc/kakeibo "/etc/docker/certs.d/$gitlab:5050"
gitlab_ssh sudo cat /srv/gitlab/config/ssl/ca.crt | inside tee /etc/kakeibo/gitlab-ca.crt "/etc/docker/certs.d/$gitlab:5050/ca.crt" >/dev/null
inside git config --global "http.https://$gitlab/.sslCAInfo" /etc/kakeibo/gitlab-ca.crt
inside git config --global "credential.https://$gitlab.helper" "store --file /etc/kakeibo/gitlab-credentials"
echo "https://$user:$token@$gitlab" | inside sh -c 'umask 077; cat > /etc/kakeibo/gitlab-credentials'
echo "$token" | inside docker login --username "$user" --password-stdin "$gitlab:5050" >/dev/null

[ -n "$(inside git ls-remote "$repo" refs/heads/production)" ] \
  || die "反映する版が決まっていません。https://$gitlab/kakeibo/sure/-/pipelines で release のボタンを押してください"

inside sh -c 'umask 077; cat > /etc/kakeibo/source.json.new' <<JSON
{"kakeibo_repo": "$repo", "kakeibo_branch": "production", "kakeibo_image": "$gitlab:5050/kakeibo/sure",
 "kakeibo_auto_update": true}
JSON
update "$repo" production -e @/etc/kakeibo/source.json.new
inside mv /etc/kakeibo/source.json.new /etc/kakeibo/source.json
log "完了しました。これからは release のボタンを押すと、5分以内に反映されます"
