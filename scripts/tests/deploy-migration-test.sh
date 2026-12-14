#!/usr/bin/env bash
# Exercise the migration decision without invoking any deployment entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -n '/^ensure_schema() {$/,/^}$/p' scripts/deploy.sh |
  sed 's|/usr/local/sbin/backup-postgres.sh|backup_fixture|' > "$work/function.sh"
# shellcheck source=/dev/null
source "$work/function.sh"

check_schema() {
  calls+=" check"
  pending_count=1
  if [[ "$scenario" == current || "$calls" == *" up check" && "$scenario" != incomplete ]]; then
    pending_count=0
  fi
  [[ "$scenario" != unhealthy ]]
}

release_compose() {
  [[ "$*" == "run --rm --no-deps -T goose "* ]] || return 1
  calls+=" ${!#}"
  [[ "$scenario" != "${!#}" ]]
}

backup_fixture() {
  calls+=" backup"
  [[ "$scenario" != backup ]]
}

# The extracted function invokes these test doubles indirectly.
export -f check_schema release_compose backup_fixture

check() {
  local scenario=$1 calls='' status=0 pending_count
  ensure_schema "$2" >/dev/null 2>&1 || status=$?
  if [[ "$status" != "$3" || "${calls# }" != "$4" ]]; then
    echo "FAIL $scenario ($status): $calls" >&2
    exit 1
  fi
  if [[ "$status" == 0 && "$2" != check ]]; then [[ "$pending_count" == 0 ]]; fi
  echo "PASS $scenario"
}

unset ASCENDINGMONK_RECOVERY
check pending check 0 check
check unhealthy check 1 check
check current forward 0 check
check unhealthy forward 1 check
check current repair 0 check
check pending repair 1 check
check unhealthy repair 1 check
check recovery recovery 1 check
check validate forward 1 "check validate"
check backup forward 1 "check validate backup"
check up forward 1 "check validate backup up"
check incomplete forward 1 "check validate backup up check"
check pending forward 0 "check validate backup up check"
check invalid unknown 2 ''
ASCENDINGMONK_RECOVERY=1 check recovery_flag forward 1 check
