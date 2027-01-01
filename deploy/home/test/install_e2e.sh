#!/bin/sh
# 設置、再実行、バックアップ、復元を実際の Docker で確かめる。
#   sudo sh deploy/home/test/install_e2e.sh <手元にあるイメージのタグ>
# /opt/kakeibo と /usr/local/sbin に書き込むので、使い捨ての環境だけで動かす。
set -eu

tag=$1
root=$(cd "$(dirname "$0")/../../.." && pwd)
dir=/opt/kakeibo
[ ! -e "$dir" ] || { echo "$dir が既にあります。使い捨ての環境で動かしてください" >&2; exit 1; }

install() {
  ansible-playbook -i localhost, "$root/deploy/home/ansible/site.yml" \
    -e "kakeibo_image_tag=$tag" -e kakeibo_pull=false
}
sql() { docker compose exec -T db psql -qtA -U sure_user -d sure_production -c "$1"; }

install
cd "$dir"
[ "$(stat -c %a .env)" = 600 ]
secrets=$(grep -E '^(SECRET_KEY_BASE|POSTGRES_PASSWORD)=' .env | sha256sum)

echo "== 再実行しても変わらない"
install | tee /tmp/kakeibo-second-run.log
grep -q 'changed=0 ' /tmp/kakeibo-second-run.log
[ "$secrets" = "$(grep -E '^(SECRET_KEY_BASE|POSTGRES_PASSWORD)=' .env | sha256sum)" ]

echo "== バックアップから戻せる"
sql "CREATE TABLE e2e_marker AS SELECT 'before' AS value"
docker compose run --rm backup create
sql "UPDATE e2e_marker SET value = 'after'"
docker compose stop web worker
docker compose run --rm backup restore latest --yes
/usr/local/sbin/kakeibo-up
[ "$(sql 'SELECT value FROM e2e_marker')" = before ]
curl --fail --silent --show-error --retry 30 --retry-delay 2 --retry-all-errors -o /dev/null http://127.0.0.1:3000/up

echo "== すべて成功しました"
