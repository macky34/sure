#!/usr/bin/env bash
# Proxmox VE のホストで実行し、家計簿用のLXCコンテナを作って設置まで行う。
# 同じ名前のコンテナが既にあれば作り直さず、設置（ansible-pull）だけをやり直す。
#
#   bash create-lxc.sh
#   CTID=120 STORAGE=local-zfs IP=192.0.2.10/24 GW=192.0.2.1 bash create-lxc.sh
set -euo pipefail

NAME=${NAME:-kakeibo}
CTID=${CTID:-}
STORAGE=${STORAGE:-}
TEMPLATE_STORAGE=${TEMPLATE_STORAGE:-}
BRIDGE=${BRIDGE:-vmbr0}
IP=${IP:-dhcp}
GW=${GW:-}
CORES=${CORES:-2}
MEMORY=${MEMORY:-4096}
DISK_GB=${DISK_GB:-24}
# コンテナを消しても残るよう、バックアップはホスト側に置く
BACKUP_HOST_DIR=${BACKUP_HOST_DIR:-/var/lib/kakeibo-backup}
REPO=${REPO:-https://github.com/macky34/sure.git}
BRANCH=${BRANCH:-main}
# 指定すると、コンテナの中を操作する self-hosted runner をこの非公開リポジトリに登録する
RUNNER_REPO=${RUNNER_REPO:-}

log() { echo "[kakeibo] $*"; }
die() { echo "[kakeibo] エラー: $*" >&2; exit 1; }

command -v pct >/dev/null || die "Proxmox VE のホストで実行してください"
[ "$(id -u)" = 0 ] || die "root で実行してください"

first_storage() { pvesm status --content "$1" --enabled 1 | awk 'NR > 1 && $3 == "active" && !n++ { print $1 }'; }

existing=$(pct list | awk -v n="$NAME" 'NR > 1 && $NF == n && !c++ { print $1 }')
if [ -n "$existing" ]; then
  CTID=$existing
  log "コンテナ ${CTID}（${NAME}）は作成済みです。設置だけをやり直します"
else
  CTID=${CTID:-$(pvesh get /cluster/nextid)}
  STORAGE=${STORAGE:-$(first_storage rootdir)}
  TEMPLATE_STORAGE=${TEMPLATE_STORAGE:-$(first_storage vztmpl)}
  [ -n "$STORAGE" ] || die "コンテナを置けるストレージがありません。STORAGE= で指定してください"
  [ -n "$TEMPLATE_STORAGE" ] || die "テンプレートを置けるストレージがありません。TEMPLATE_STORAGE= で指定してください"

  pveam update >/dev/null
  template=$(pveam available --section system | awk '$2 ~ /^debian-13-standard_.*_amd64/ { t = $2 } END { print t }')
  [ -n "$template" ] || die "Debian 13 のテンプレートが見つかりません"
  downloaded=$(pveam list "$TEMPLATE_STORAGE")
  case "$downloaded" in
    *"$template"*) ;;
    *) pveam download "$TEMPLATE_STORAGE" "$template" ;;
  esac

  install -d -m 0700 "$BACKUP_HOST_DIR"
  # 非特権コンテナの root は、ホストでは uid 100000 になる
  chown 100000:100000 "$BACKUP_HOST_DIR"

  net="name=eth0,bridge=${BRIDGE},ip=${IP}"
  [ -z "$GW" ] || net="${net},gw=${GW}"

  log "コンテナ ${CTID}（${NAME}）を ${STORAGE} に作ります"
  # nesting と keyctl は、非特権コンテナの中で Docker を動かすために要る
  pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${template}" \
    --hostname "$NAME" --unprivileged 1 --features nesting=1,keyctl=1 \
    --cores "$CORES" --memory "$MEMORY" --swap 1024 \
    --rootfs "${STORAGE}:${DISK_GB}" --net0 "$net" \
    --mp0 "${BACKUP_HOST_DIR},mp=/opt/kakeibo/backups" \
    --onboot 1 --timezone Asia/Tokyo --tags kakeibo
fi

[ "$(pct status "$CTID")" = "status: running" ] || pct start "$CTID"

log "ネットワークを待っています"
for _ in $(seq 1 30); do
  if pct exec "$CTID" -- getent hosts github.com >/dev/null 2>&1; then online=1; break; fi
  sleep 2
done
[ -n "${online:-}" ] || die "コンテナから github.com の名前を引けません。IP と GW を確認してください"

pct exec "$CTID" -- env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 sh -c \
  'apt-get update -qq && apt-get install -y -qq --no-install-recommends ansible-core git ca-certificates curl'
pct exec "$CTID" -- env LC_ALL=C.UTF-8 \
  ansible-pull -U "$REPO" -C "$BRANCH" -d /opt/kakeibo-src -i localhost, deploy/home/ansible/site.yml

if [ -n "$RUNNER_REPO" ] && ! pct exec "$CTID" -- test -f /opt/actions-runner/.runner; then
  log "${RUNNER_REPO}/settings/actions/runners/new を開き、--token の後ろの値をコピーしてください"
  read -rsp "登録用トークン（画面には出ません）: " token </dev/tty
  echo
  pct exec "$CTID" -- env LC_ALL=C.UTF-8 /opt/kakeibo-src/deploy/home/install-runner.sh "$RUNNER_REPO" <<<"$token"
fi

address=$(pct exec "$CTID" -- hostname -I | awk '{ print $1 }')
log "完了しました。 http://${address}:3000 を開いてください"
log "コンテナに入るには: pct enter ${CTID}"
