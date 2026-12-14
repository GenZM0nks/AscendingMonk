#!/usr/bin/env bash
# Linux rehearsal. Use a disposable Git remote and the real Compose config command.
set -euo pipefail

cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/releases" "$work/source"
cp scripts/create-release-bundle.sh "$work/helper.sh"
cp -r compose.postgres.yaml compose.prod.yaml migrations "$work/source/"
echo 'BASE_URL=https://example.invalid' > "$work/smoke.env"
sed -i "s|/etc/ascendingmonk/prod-secrets.env|$work/smoke.env|" "$work/source/compose.prod.yaml"
sed -e "s|https://github.com/GenZM0nks/AscendingMonk.git|file://$work/source|" \
    -e "s|/opt/ascendingmonk-deploy/create-release-bundle.sh|$work/helper.sh|" \
    -e "s|/opt/ascendingmonk-releases|$work/releases|g" \
    -e "s|/etc/ascendingmonk/postgres.env|$work/fixture.env|g" \
    -e "s|/run/lock/ascendingmonk-deploy.lock|$work/lock|g" \
    scripts/deploy.sh > "$work/deploy.sh"

cd "$work/source"
git init -q -b main
git config uploadpack.allowFilter true
git add .
git -c user.name=Fixture -c user.email=test@example.invalid commit -qm fixture
sha=$(git rev-parse HEAD)
bash "$work/helper.sh" "$sha" "$work/reference"
read -r digest _ < "$work/reference/ascendingmonk-$sha.tar.sha256"
target="$work/releases/$sha"

expect_status() {
  local expected=$1 status=0
  shift
  bash "$work/deploy.sh" --prepare-release "$@" || status=$?
  if [[ "$status" != "$expected" ]]; then
    echo "Expected exit $expected, got $status" >&2
    exit 1
  fi
}

expect_status 2 short "$digest"
expect_status 1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$digest"
expect_status 1 "$sha" "$(printf '%064d' 0)"
expect_status 1 "$sha" "$digest"
[[ ! -e "$target" ]]

cat > "$work/fixture.env" <<'ENV'
POSTGRES_DB=fixture
POSTGRES_USER=fixture
POSTGRES_PASSWORD=fixture
APP_DB_USER=fixture
APP_DB_PASSWORD=fixture
MIGRATION_DB_USER=fixture
MIGRATION_DB_PASSWORD=fixture
ENV

expect_status 0 "$sha" "$digest"
cmp compose.prod.yaml "$target/compose.prod.yaml"
expect_status 0 "$sha" "$digest"
echo '# local change' >> "$target/compose.prod.yaml"
expect_status 1 "$sha" "$digest"
grep -qx '# local change' "$target/compose.prod.yaml"

echo "All seven preparation checks passed."

# Use the disposable Git repository created above.
check_version() {
  local version=$1 expected=$2 path="migrations/${1}_fixture.sql"
  echo 'SELECT 1;' > "$path"
  git add -- "$path"
  git -c user.name=Fixture -c user.email=test@example.invalid commit -qm "Test $version"

  local commit
  commit=$(git rev-parse HEAD)

  if bash "$work/helper.sh" "$commit" "$work/out" > "$work/result" 2>&1; then
    [[ $expected == valid ]]
  else
    [[ $expected != valid ]]
    grep -Fq "$expected" "$work/result"
  fi

  git rm -q -- "$path"
  echo "PASS migration version $version"
}

check_version 999999999999999999 valid
check_version 1000000000000000000 'Unexpected migration path'
check_version 00000 'Unexpected migration path'
check_version 1 'Duplicate migration version'
