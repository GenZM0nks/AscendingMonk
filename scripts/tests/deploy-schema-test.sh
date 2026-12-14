#!/usr/bin/env bash
# No database or Docker daemon required.
set -euo pipefail

cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
sed 's|/opt/ascendingmonk-releases/|./|g' scripts/deploy.sh > "$work/check.sh"
cd "$work"
mkdir -p "$sha/migrations"
echo 'SELECT 1;' > "$sha/migrations/00001_first.sql"
echo 'SELECT 2;' > "$sha/migrations/00002_second.sql"

docker() {
  case "$1" in
    inspect) echo "$mock_health" ;;
    exec)
      [[ "$*" == *default_transaction_read_only=on* && "$mock_history" != fail ]] || return 1
      printf '%s\n' "$mock_history"
      ;;
    *) return 1 ;;
  esac
}
export -f docker

check() {
  local mock_health=$2 mock_history=$3 result status=0
  export mock_health mock_history
  result=$(bash check.sh --check-schema "$sha" 2>&1) || status=$?
  if [[ "$status" != "$4" || "$result" != *"${5:-}"* ]]; then
    echo "FAIL $1 ($status): $result" >&2
    exit 1
  fi
  echo "PASS $1"
}

check current healthy $'0\n1\n2' 0 'Schema: 2. Pending migrations: 0.'
check pending healthy $'0\n1' 0 'Schema: 1. Pending migrations: 1.'
check unhealthy unhealthy 0 1
check unavailable healthy fail 1
check empty healthy '' 1
check gap healthy $'0\n2' 1
check ahead healthy $'0\n1\n2\n3' 1
check unexpected healthy $'0\n1\ninvalid' 1
echo 'SELECT 3;' > "$sha/migrations/2_duplicate.sql"
check duplicate healthy 0 1
mv "$sha/migrations" "$sha/missing"
check missing healthy 0 1
