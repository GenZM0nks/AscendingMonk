#!/usr/bin/env bash
# Synthetic history and simulated Docker only. No access to production files.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -e 's|/opt/ascendingmonk-deploy|.|g' \
    -e 's|/opt/ascendingmonk-releases/|./|g' \
    -e 's|/etc/ascendingmonk/postgres.env|./fixture.env|g' \
    -e 's|/var/log/ascendingmonk/deployments.log|./history|g' \
    scripts/deploy.sh > "$work/check.sh"
cp -r scripts/lib "$work/"
cp scripts/tests/postgres.fixture "$work/fixture.env"
cd "$work"
IMAGE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
DEPLOY_LOG=./history
unset ASCENDINGMONK_RECOVERY
mkdir -p "$IMAGE_SHA/migrations"
for file in "$IMAGE_SHA/compose.postgres.yaml" "$IMAGE_SHA/compose.prod.yaml" \
    "$IMAGE_SHA/migrations/00001_first.sql" "$IMAGE_SHA/migrations/00002_second.sql"; do
  echo fixture > "$file"
done
printf 'D\t22\tdate\t%s\nC\t22\t1\tdate\tADD\tkeep\n' "$IMAGE_SHA" > history
cp history original
sed -n -e '/^release_pair_allowed() {$/,/^}$/p' -e '/^require_healthy_log() {$/,/^}$/p' -e '/^record_deployment() {$/,/^}$/p' check.sh > functions.sh
# shellcheck source=/dev/null
source ./functions.sh
export DEPLOY_LOG IMAGE_SHA
record_deployment "$IMAGE_SHA" 2
head -n 2 history | cmp - original
cp history valid

docker() {
  case "$1" in
    compose) [[ "$*" == *"config --quiet" ]] ;;
    inspect) echo healthy ;;
    exec) printf '%s\n' "$mock_history" ;;
    image) [[ "$2" == inspect && "$mock_cached" == yes ]] ;;
    *) return 1 ;;
  esac
}
export -f docker
check() {
  local status=0
  bash check.sh --check-rollback "$2" >/dev/null 2>&1 || status=$?
  if [[ "$status" != "$3" ]]; then
    echo "FAIL $1 expected $3 got $status" >&2
    exit 1
  fi
  echo "PASS $1"
}

export mock_history=$'0\n1\n2' mock_cached=yes
check legacy 22 1
check compatible 23 0
check unknown 24 1
check invalid bad 2
mock_cached=no check unavailable 23 1
mock_history=$'0\n1' check pending 23 1
mock_history=$'0\n1\n2\n3' check newer 23 1
cmp valid history
awk -F '\t' 'BEGIN { OFS=FS } $1=="P" { $5=3 } { print }' valid > history
check mismatch 23 1
grep '^P' valid >> history
check duplicate 23 1
cp valid history
mv "$IMAGE_SHA" absent
check missing 23 1

# Forward repair requires a verified schema advancement.
mv absent "$IMAGE_SHA"
failed=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
cp -r "$IMAGE_SHA" "$failed"

repair_check() {
  local status=0
  bash check.sh --check-repair 23 "$failed" >/dev/null 2>&1 || status=$?

  [[ $status == "$2" ]] || { echo "FAIL $1 ($status)"; exit 1; }

  echo "PASS $1"
}

repair_check unchanged 1

echo fixture > "$failed/migrations/00003_next.sql"
export mock_history=$'0\n1\n2\n3'
repair_check advanced 0

grep '^P' valid >> history
repair_check ambiguous 1
cp valid history

echo fixture > "$failed/migrations/00004_pending.sql"
repair_check pending_repair 1
