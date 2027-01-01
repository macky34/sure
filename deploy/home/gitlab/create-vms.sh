#!/usr/bin/env bash
# Proxmox VE のホストで実行し、GitLabとRunnerのVMを作って設置まで行う。
# 同じ名前のVMが既にあれば作り直さず、設置だけをやり直す。
#
#   GITLAB_IP=192.0.2.11/24 RUNNER_IP=192.0.2.12/24 GW=192.0.2.1 bash create-vms.sh
set -euo pipefail

GITLAB_IP=${GITLAB_IP:-}
RUNNER_IP=${RUNNER_IP:-}
GW=${GW:-}
DNS=${DNS:-$(awk '$1 == "nameserver" && $2 !~ /:/ && !n++ { print $2 }' /etc/resolv.conf)}
STORAGE=${STORAGE:-}
BRIDGE=${BRIDGE:-vmbr0}
# メモリは上限と下限（_MIN）。ホストの空きが減ると、バルーニングで下限まで返す
GITLAB_CORES=${GITLAB_CORES:-4}
GITLAB_MEMORY=${GITLAB_MEMORY:-6144}
GITLAB_MEMORY_MIN=${GITLAB_MEMORY_MIN:-3072}
GITLAB_DISK_GB=${GITLAB_DISK_GB:-100}
RUNNER_CORES=${RUNNER_CORES:-8}
RUNNER_MEMORY=${RUNNER_MEMORY:-8192}
RUNNER_MEMORY_MIN=${RUNNER_MEMORY_MIN:-2048}
RUNNER_DISK_GB=${RUNNER_DISK_GB:-150}
REPO=${REPO:-https://github.com/macky34/sure.git}
BRANCH=${BRANCH:-main}
# VMに入るためのSSH鍵。このホストだけに置く
STATE=${STATE:-/root/kakeibo-ci}
IMAGE_URL=https://cloud.debian.org/images/cloud/trixie/latest
IMAGE=debian-13-genericcloud-amd64.qcow2

log() { echo "[kakeibo-ci] $*"; }
die() { echo "[kakeibo-ci] エラー: $*" >&2; exit 1; }

command -v qm >/dev/null || die "Proxmox VE のホストで実行してください"
[ "$(id -u)" = 0 ] || die "root で実行してください"
for value in "$GITLAB_IP" "$RUNNER_IP"; do
  [[ $value =~ ^[0-9.]+/[0-9]+$ ]] || die "GITLAB_IP と RUNNER_IP を 192.0.2.11/24 の形で指定してください"
done
[[ $GW =~ ^[0-9.]+$ ]] || die "GW（ルーターのアドレス）を指定してください"
[[ $DNS =~ ^[0-9.]+$ ]] || die "DNS を指定してください"
gitlab=${GITLAB_IP%/*}
runner=${RUNNER_IP%/*}

install -d -m 0700 "$STATE"
[ -f "$STATE/id_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -C kakeibo-ci -f "$STATE/id_ed25519"

vm_ssh() {
  local address=$1
  shift
  ssh -i "$STATE/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE/known_hosts" "debian@$address" "$@"
}

fetch_image() {
  local sum
  [ ! -f "$STATE/$IMAGE" ] || return 0
  log "Debian 13 のイメージを取得します"
  curl -fsSL --retry 3 -o "$STATE/$IMAGE.part" "$IMAGE_URL/$IMAGE"
  sum=$(curl -fsSL --retry 3 "$IMAGE_URL/SHA512SUMS" | awk -v n="$IMAGE" '$2 == n { print $1 }')
  echo "$sum  $STATE/$IMAGE.part" | sha512sum --check --quiet || die "イメージのチェックサムが一致しません"
  mv "$STATE/$IMAGE.part" "$STATE/$IMAGE"
}

create_vm() {
  local name=$1 cidr=$2 cores=$3 memory=$4 balloon=$5 disk=$6 id
  id=$(qm list | awk -v n="$name" 'NR > 1 && $2 == n && !c++ { print $1 }')
  if [ -n "$id" ]; then
    log "VM ${id}（${name}）は作成済みです"
    [ "$(qm status "$id")" = "status: running" ] || qm start "$id"
    return
  fi
  ! ping -c 1 -W 1 "${cidr%/*}" >/dev/null 2>&1 || die "${cidr%/*} は既に使われています"
  [ -n "$STORAGE" ] || STORAGE=$(pvesm status --content images --enabled 1 | awk 'NR > 1 && $3 == "active" && !n++ { print $1 }')
  [ -n "$STORAGE" ] || die "VMを置けるストレージがありません。STORAGE= で指定してください"
  fetch_image
  id=$(pvesh get /cluster/nextid)
  log "VM ${id}（${name}）を ${STORAGE} に作ります"
  qm create "$id" --name "$name" --ostype l26 --cpu host --cores "$cores" --memory "$memory" --balloon "$balloon" \
    --scsihw virtio-scsi-single --scsi0 "${STORAGE}:0,import-from=${STATE}/${IMAGE},discard=on,iothread=1" \
    --ide2 "${STORAGE}:cloudinit" --boot order=scsi0 --serial0 socket --vga serial0 \
    --net0 "virtio,bridge=${BRIDGE}" --ipconfig0 "ip=${cidr},gw=${GW}" --nameserver "$DNS" \
    --ciuser debian --sshkeys "$STATE/id_ed25519.pub" --onboot 1 --tags kakeibo
  qm disk resize "$id" scsi0 "${disk}G"
  ssh-keygen -q -R "${cidr%/*}" -f "$STATE/known_hosts" >/dev/null 2>&1 || true
  created+=" $name"
  qm start "$id"
}

prepare() {
  local address=$1 i
  log "${address} の起動を待っています"
  for i in $(seq 1 60); do
    if vm_ssh "$address" true 2>/dev/null; then break; fi
    [ "$i" -lt 60 ] || die "${address} にSSHで入れません"
    sleep 5
  done
  vm_ssh "$address" "cloud-init status --wait >/dev/null || [ \$? = 2 ]"
  vm_ssh "$address" "sudo env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 sh -c \
    'apt-get update -qq && apt-get install -y -qq --no-install-recommends ansible-core git ca-certificates curl openssl python3'" >/dev/null
}

# 設定を標準入力から渡し、プロセスの一覧にトークンを出さない
configure() {
  vm_ssh "$1" "sudo sh -c 'umask 077; cat > /etc/kakeibo-ci.json'"
}

pull() {
  vm_ssh "$1" "sudo env LC_ALL=C.UTF-8 ansible-pull -U '$REPO' -C '$BRANCH' -d /opt/kakeibo-src -i localhost, \
    deploy/home/gitlab/ansible/$2.yml -e @/etc/kakeibo-ci.json"
}

created=""
create_vm kakeibo-gitlab "$GITLAB_IP" "$GITLAB_CORES" "$GITLAB_MEMORY" "$GITLAB_MEMORY_MIN" "$GITLAB_DISK_GB"
create_vm kakeibo-runner "$RUNNER_IP" "$RUNNER_CORES" "$RUNNER_MEMORY" "$RUNNER_MEMORY_MIN" "$RUNNER_DISK_GB"
echo "$gitlab" > "$STATE/gitlab-address"

prepare "$gitlab"
configure "$gitlab" <<JSON
{"gitlab_host": "$gitlab", "ci_repo": "$REPO", "ci_branch": "$BRANCH"}
JSON
log "GitLabを設置します（初回は15分ほどかかることがあります）"
pull "$gitlab" gitlab

prepare "$runner"
# GitLabを作り直したときは、前のトークンが使えないので登録し直す
if [ -n "$created" ] || ! vm_ssh "$runner" "sudo test -s /etc/kakeibo-ci.json"; then
  log "Runnerを登録します"
  tokens=$(vm_ssh "$gitlab" "sudo kakeibo-gitlab-bootstrap --new-runners")
  ca=$(vm_ssh "$gitlab" "sudo cat /srv/gitlab/config/ssl/ca.crt" | awk '{ printf "%s\\n", $0 }')
  configure "$runner" <<JSON
{"gitlab_host": "$gitlab", "gitlab_ip": "$gitlab", "dns_servers": ["$DNS"], "gitlab_ca": "$ca",
 "runner_tokens": $tokens, "ci_repo": "$REPO", "ci_branch": "$BRANCH"}
JSON
fi
log "Runnerを設置します"
pull "$runner" runner

log "完了しました。 https://${gitlab} を開いてください"
log "ユーザー名は root です。最初のパスワード（24時間で消えます）は、次のコマンドで見られます"
log "  ssh -i $STATE/id_ed25519 debian@${gitlab} sudo grep ^Password: /srv/gitlab/config/initial_root_password"
