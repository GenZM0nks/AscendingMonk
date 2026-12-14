#!/usr/bin/env bash
# Exercise both scripts with a private log and simulated external commands.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for script in rollback deploy; do
  sed -e 's|/opt/ascendingmonk-deploy|.|g' \
      -e 's|/opt/ascendingmonk-releases/|./|g' \
      -e 's|/etc/ascendingmonk/postgres.env|./fixture.env|g' \
      -e 's|/run/lock/ascendingmonk-deploy.lock|./lock|g' \
      -e 's|/var/log/ascendingmonk/deployments.log|./history|g' \
      "scripts/$script.sh" > "$work/$script.sh"
done
cp -r scripts/lib "$work/"
cp scripts/tests/postgres.fixture "$work/fixture.env"
cd "$work"
cat > running-release.sh <<'MOCK'
#!/usr/bin/env bash
if [[ $1 == "$live" ]]; then exit 3; fi
exit 0
MOCK
chmod +x deploy.sh running-release.sh
target=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export live=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
mkdir -p "$target/migrations"
for file in "$target/compose.postgres.yaml" "$target/compose.prod.yaml" \
    "$target/migrations/00001_first.sql" "$target/migrations/00002_second.sql"; do
  echo fixture > "$file"
done
printf 'D\t22\tdate\t%s\n' "$target" > original
for id in 23 24 25; do
  sha=$live
  if [[ "$id" == 23 ]]; then sha=$target; fi
  printf 'D\t%s\tdate\t%s\nP\t%s\t%s\t%s\t2\n' "$id" "$sha" "$id" "$sha" "$sha" >> original
done

flock() { [[ "$mock_lock" == free ]]; }
curl() { return 0; }
docker() {
  case "$1" in
    inspect)
      if [[ "$*" == *State.Health* ]]; then echo healthy; return; fi
      local image=ghcr.io/genzm0nks/ascendingmonk-postgres
      if [[ ${!#} == nginx ]]; then image+=-nginx; fi
      echo "running $image:sha-${IMAGE_SHA:?}" ;;
    image) [[ "$2" == inspect ]] ;;
    exec) printf '%s\n' "$mock_versions" ;;
    compose)
      case "$*" in
        *'config --quiet') return 0 ;;
        *'up -d --no-build --no-deps --pull never ascendingmonk nginx') echo "${IMAGE_SHA:?}" >> updates ;;
        *'ps -q '*) echo "${!#}" ;;
        *) echo forbidden >> updates; return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}
export -f flock curl docker
export mock_versions=$'0\n1\n2' mock_lock=free
unset ASCENDINGMONK_DEPLOY_LOCK_HELD ASCENDINGMONK_RECOVERY
check() {
  local name=$1 expected=$2 update=$3 status=0
  shift 3
  cp original history
  : > updates
  bash rollback.sh "$@" > output 2>&1 || status=$?
  if [[ "$status" != "$expected" || $(cat updates) != "$update" ]]; then
    cat output
    echo "FAIL $name: status $status" >&2
    exit 1
  fi
  if [[ -z "$update" ]]; then
    cmp history original
  else
    grep -q $'^P\t26\t' history
  fi
  echo "PASS $name"
}

check previous 0 '' previous
grep -q 'DEPLOY_ID 23' output
check rollback 0 "$target" rollback
check by_id 0 "$target" deploy 23
check by_sha 0 "$target" deploy "$target"
check legacy 1 '' deploy 22
check running 1 '' deploy 25
check missing 1 '' deploy 99
mock_versions=$'0\n1\n2\n3' check incompatible 1 '' rollback
mock_lock=busy check locked 1 '' deploy 23
mock_lock=busy check locked_preview 1 '' previous
live=$target check drift 1 '' previous
bash rollback.sh comment add 22 retained
bash rollback.sh comment replace 22 1 preserved
bash rollback.sh list > output
grep -q 'DEPLOY_ID 22' output
grep -q 'preserved' output
echo 'PASS legacy history and comments'

# Rehearse a cutover recovery without modifying the original legacy records.
config=cccccccccccccccccccccccccccccccccccccccc
mv "$target" "$config"
sed -i "s/$target\t$target/$target\t$config/" original
check unregistered 1 '' deploy 23
printf 'B\t%s\t%s\t1\n' "$target" "$config" >> original
check wrong_schema 1 '' deploy 23
sed -i '$d' original
printf 'B\t%s\t%s\t2\n' "$target" "$config" >> original
check cutover 0 "$target" deploy 23
grep -Fxq "$(printf 'P\t26\t%s\t%s\t2' "$target" "$config")" history
bash deploy.sh --check-rollback 26
echo 'PASS recovered release retains both SHAs'
printf 'B\t%s\t%s\t2\n' "$target" "$config" >> original
check duplicate_baseline 1 '' deploy 23
