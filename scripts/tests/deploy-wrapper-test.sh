#!/usr/bin/env bash
# Run both real scripts with a disposable log and simulated external services.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for script in deploy deploy-with-rollback; do
  sed -e 's|/opt/ascendingmonk-deploy|.|g' \
      -e 's|/opt/ascendingmonk-releases|./releases|g' \
      -e 's|/etc/ascendingmonk/prod-secrets.env|./smoke.env|g' \
      -e 's|/etc/ascendingmonk/postgres.env|./fixture.env|g' \
      -e 's|/var/log/ascendingmonk/deployments.log|./history|g' \
      -e 's|/run/lock/ascendingmonk-deploy.lock|./lock|g' \
      -e 's|/usr/local/sbin/backup-postgres.sh|backup_fixture|g' \
      -e "/^prepare_release() (/,/^)$/c\\prepare_release() { [[ \"\$scenario\" != prepare ]] || return 20; }" \
      "scripts/$script.sh" > "$work/$script.sh"
done
cp -r scripts/lib "$work/"
cp scripts/tests/postgres.fixture "$work/fixture.env"
cd "$work"
cat > running-release.sh <<'MOCK'
#!/usr/bin/env bash
observed=${live:-$old}

if [[ -s updates ]]; then
  [[ "$scenario" != mixed ]] || exit 0
  observed=$(tail -n 1 updates)
fi

if [[ "$scenario" != drift && $1 == "$observed" ]]; then exit 3; fi
exit 0
MOCK
chmod +x deploy.sh running-release.sh
export old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
new=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
digest=$(printf '%064d' 0)
touch docker-cutover-complete
for sha in "$old" "$new"; do
  mkdir -p "releases/$sha/migrations"
  for file in compose.postgres.yaml compose.prod.yaml migrations/00001_first.sql; do
    echo fixture > "releases/$sha/$file"
  done
done
flock() { [[ "$scenario" != locked ]]; }
backup_fixture() { [[ "$scenario" != backup ]]; }
curl() { return 0; }
docker() {
  case "$1" in
    inspect)
      if [[ "$*" == *State.Health* ]]; then echo healthy; return; fi
      local image=ghcr.io/genzm0nks/ascendingmonk-postgres
      if [[ ${!#} == nginx ]]; then image+=-nginx; fi
      echo "running $image:sha-${IMAGE_SHA:?}" ;;
    exec) cat versions ;;
    image) [[ "$2" == inspect ]] ;;
    compose)
      case "$*" in
        *'config --quiet'|*'goose validate') return 0 ;;
        *'pull ascendingmonk nginx playwright') [[ "$scenario" != pull ]] ;;
        *'goose up') [[ "$scenario" != migration ]] || return 1; echo 2 >> versions ;;
        *'up -d --no-build --no-deps --pull never ascendingmonk nginx')
          [[ "$scenario" != compose_early ]] || return 1
          echo "${IMAGE_SHA:?}" >> updates
          [[ "$scenario" != recovery_failure || "$IMAGE_SHA" != "$old" ]] ;;
        *'ps -q '*) echo "${!#}" ;;
        *' playwright')
          if [[ "$scenario" == readonly_log ]]; then
            chmod 400 history
            return
          fi
          [[ "$scenario" == success || "$scenario" == history_* ]]
          ;;
        *) echo forbidden >> updates; return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}
# Simulate a failed publication with an incomplete temporary record.
mv() {
  if [[ ${!#} == ./history ]] &&
     [[ $scenario == recovery_log || ( $scenario == history_* && $IMAGE_SHA != "$old" ) ]]; then
    truncate -s -8 -- "${@: -2:1}"
    return 1
  fi

  command mv "$@"
}

export -f flock backup_fixture curl docker mv
unset ASCENDINGMONK_RECOVERY ASCENDINGMONK_DEPLOY_LOCK_HELD
check() {
  local scenario=$1 expected=$2 status=0 sql="releases/$new/migrations/00002_next.sql"
  export scenario
  printf '0\n1\n' > versions
  printf 'D\t22\tdate\t%s\n' "$old" > history
  if [[ "$scenario" != legacy ]]; then
    printf 'P\t22\t%s\t%s\t1\n' "$old" "$old" >> history
  fi
  case "$scenario" in
    backup|migration|changed|history_changed) echo fixture > "$sql" ;;
    *) rm -f "$sql" ;;
  esac
  : > updates
  echo original > smoke.env

  local password="fixture \$HOME \"quoted\" # test"

  [[ $scenario != empty ]] || password=''

  printf '%s\0%s\0' fixture "$password" > input

  if [[ $scenario == truncated ]]; then
    printf 'fixture\0partial' > input
  fi

  bash deploy-with-rollback.sh "$new" "$digest" \
    < input > output 2>&1 || status=$?

  case "$scenario" in
    empty|truncated|locked)
      grep -qx original smoke.env
      ;;
    success)
      grep -Fxq 'TEST_USERNAME="fixture"' smoke.env
      # Verify literal dollar signs without shell expansion.
      # shellcheck disable=SC2016
      grep -Fxq 'TEST_PASSWORD="fixture $$HOME \"quoted\" # test"' smoke.env
      grep -Fxq 'BASE_URL=https://ascendingmonk.dk' smoke.env
      ;;
  esac
  if [[ "$status" != "$expected" || "$(paste -sd ' ' updates)" != "$3" ]] ||
      ! grep -q "$4" history; then
    cat output history updates
    echo "FAIL $scenario ($status)" >&2
    exit 1
  fi
  echo "PASS $scenario"
}

check empty 1 '' '^D'
check truncated 1 '' '^D'
check success 0 "$new" DEPLOYMENT_SUCCEEDED
check legacy 1 '' '^D'
check drift 1 '' '^D'
check locked 1 '' '^D'
check prepare 1 '' DEPLOYMENT_FAILED
check pull 1 '' DEPLOYMENT_FAILED
check backup 1 '' DEPLOYMENT_FAILED
check migration 1 '' DEPLOYMENT_FAILED
check smoke 1 "$new $old" ROLLBACK_SUCCEEDED
check history_write 1 "$new $old" ROLLBACK_SUCCEEDED
grep -Fq 'Error: could not record successful deployment' output
# The failed release must not appear in successful deployment metadata.
if grep -Fq "$new" < <(grep -E '^[DP]' history); then
  echo "FAIL: incomplete deployment record published"
  exit 1
fi

if compgen -G './history.????????' >/dev/null; then
  echo "FAIL: temporary history file was not removed"
  exit 1
fi
check history_changed 1 "$new" ROLLBACK_BLOCKED
grep -Fq 'Error: could not record successful deployment' output

check recovery_log 1 "$new $old" ROLLBACK_SUCCEEDED
grep -Fq 'Warning: could not record recovery deployment' output
# Some environments do not enforce Unix file permissions.
touch permission_probe
chmod 400 permission_probe

if [[ ! -w permission_probe ]]; then
  check readonly_log 1 "$new $old" '^D'
  chmod 600 history

  grep -Fq 'Previous release restored' output
  grep -Fq 'deployment log unavailable during recovery' output
else
  echo "SKIP readonly_log: file mode does not restrict this user"
fi
check changed 1 "$new" ROLLBACK_BLOCKED
check recovery_failure 1 "$new $old" ROLLBACK_FAILED

# Exercise forward repair using simulated deployment history.
repair() {
  local scenario=$1 status=0
  export scenario
  : > updates

  bash deploy-with-rollback.sh "$2" "$digest" --repair \
    < input > output 2>&1 || status=$?

  if [[ $status != "$3" || $(cat updates) != "$4" ]]; then
    cat output history updates
    exit 1
  fi

  echo "PASS repair $1"
}

fix=cccccccccccccccccccccccccccccccccccccccc
retry=dddddddddddddddddddddddddddddddddddddddd

repair no_failure "$fix" 1 ''

check changed 1 "$new" ROLLBACK_BLOCKED

cp -r "releases/$new" "releases/$fix"
cp -r "releases/$new" "releases/$retry"

repair drift "$fix" 1 ''

export live="$new"

repair locked "$fix" 1 ''

echo fixture > "releases/$fix/migrations/00003_pending.sql"

repair pending "$fix" 1 ''
grep -q REPAIR_REJECTED history

rm "releases/$fix/migrations/00003_pending.sql"
# Compose fails before replacing either container.
repair compose_early "$fix" 1 ''
tail -n 1 history | grep -q 'REPAIR_REJECTED$'

# An unconfirmed replacement must not promote the repair.
repair mixed "$fix" 1 "$fix"
tail -n 1 history | grep -q 'REPAIR_REJECTED$'

# Unexplained running image drift must still prevent repair.
live=unknown repair drift_retry "$fix" 1 ''
grep -q 'does not match the live images' output
repair smoke "$fix" 1 "$fix"
grep -q REPAIR_FAILED history

live=$fix

repair success "$retry" 0 "$retry"
grep -q DEPLOYMENT_SUCCEEDED history

live=$retry

repair stale "$fix" 1 ''
