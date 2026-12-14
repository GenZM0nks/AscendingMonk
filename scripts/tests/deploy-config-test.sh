#!/usr/bin/env bash
# Validate a disposable release with synthetic credentials and no running services.
set -euo pipefail

cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sha=$(git rev-parse HEAD)
bash scripts/create-release-bundle.sh "$sha" "$work"
mkdir "$work/$sha"
tar -xf "$work/ascendingmonk-$sha.tar" -C "$work/$sha"
# Redirect only the fixture's production paths, keeping the real CLI unchanged.
sed -e 's|/opt/ascendingmonk-releases/|./|g' \
    -e 's|/etc/ascendingmonk/postgres.env|./postgres.env|g' \
    scripts/deploy.sh > "$work/check.sh"
cd "$work"
sed -i 's|/etc/ascendingmonk/prod-secrets.env|./smoke.env|' "$sha/compose.prod.yaml"
echo 'BASE_URL=https://example.invalid' > "$sha/smoke.env"
cat > postgres.env <<'ENV'
POSTGRES_DB=fixture
POSTGRES_USER=fixture
POSTGRES_PASSWORD=fixture
APP_DB_USER=fixture
APP_DB_PASSWORD=fixture
MIGRATION_DB_USER=fixture
MIGRATION_DB_PASSWORD=fixture
ENV

expect_status() {
  local status=0
  bash check.sh --check-config "$2" || status=$?
  if [[ "$status" != "$1" ]]; then
    echo "Expected exit $1, got $status" >&2
    exit 1
  fi
}

expect_status 0 "$sha"
expect_status 2 short
mv "$sha/migrations" "$sha/removed"
expect_status 1 "$sha"
mv "$sha/removed" "$sha/migrations"
mv "$sha/compose.prod.yaml" "$sha/removed.yaml"
expect_status 1 "$sha"
echo "All four release configuration checks passed."
