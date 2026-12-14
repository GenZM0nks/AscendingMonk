#!/usr/bin/env bash
# Local, disposable Compose project. Never load the production Compose override.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
project="migration-test-$$-$RANDOM-$RANDOM"
cp compose.postgres.yaml "$work/"
mkdir "$work/migrations"
cp migrations/00001_initial_schema.sql "$work/migrations/"
cp migrations/00002_page_timestamp_timezone.sql "$work/migrations/"
export POSTGRES_DB=ascendingmonk POSTGRES_USER=fixture_admin POSTGRES_PASSWORD=fixture
export MIGRATION_DB_USER=ascendingmonk_migration MIGRATION_DB_PASSWORD=fixture
unset ASCENDINGMONK_RECOVERY

release_compose() {
  docker compose -p "$project" --env-file "$work/test.env" -f "$work/compose.postgres.yaml" "$@"
}
cleanup() {
  release_compose down --volumes || echo "Check temporary project $project" >&2
  rm -rf -- "$work"
}
postgres_env="$work/test.env"

cat > "$postgres_env" <<'ENV'
POSTGRES_DB=ascendingmonk
POSTGRES_USER=fixture_admin
POSTGRES_PASSWORD=fixture
MIGRATION_DB_USER=ascendingmonk_migration
MIGRATION_DB_PASSWORD=fixture
APP_DB_USER=fixture_app
APP_DB_PASSWORD=fixture
ENV
trap cleanup EXIT
release_compose up -d --wait postgres
db=$(release_compose ps -q postgres)
[[ "$db" =~ ^[0-9a-f]{12,64}$ ]]

# The temporary initialization server accepts socket connections only.
for attempt in {1..30}; do
  if docker exec "$db" pg_isready -q -t 1 \
      -h 127.0.0.1 -U fixture_admin -d ascendingmonk; then
    break
  fi

  if ((attempt == 30)); then
    echo "PostgreSQL did not become ready over TCP." >&2
    exit 1
  fi

  sleep 1
done

sql() {
  docker exec -i "$db" psql -X -w -At -v ON_ERROR_STOP=1 -U fixture_admin -d ascendingmonk "$@"
}
sql <<'SQL'
CREATE ROLE ascendingmonk_migration LOGIN PASSWORD 'fixture';
CREATE SCHEMA migration AUTHORIZATION ascendingmonk_migration;
GRANT CREATE ON SCHEMA public TO ascendingmonk_migration;
SQL
release_compose run --rm --no-deps -T goose up
sql -c "INSERT INTO public.pages(title,url,content) VALUES ('fixture','https://example.invalid','keep')"

# Use only the two reviewed functions. Redirect their database and backup targets.
sed -n -e '/^check_schema() {$/,/^}$/p' -e '/^ensure_schema() {$/,/^}$/p' scripts/deploy.sh |
  sed -e "s/ascendingmonk-deploy-postgres-1/$db/" \
      -e 's|/opt/ascendingmonk-deploy/lib/postgres-env.sh|scripts/lib/postgres-env.sh|g' \
      -e 's|/usr/local/sbin/backup-postgres.sh|backup_fixture|' > "$work/functions.sh"
# shellcheck source=/dev/null
source "$work/functions.sh"
export release_dir=$work
current_schema=unknown
pending_count=unknown
backups=0
backup_fixture() {
  backups=$((backups + 1))
  docker exec "$db" pg_dump -w -Fc -U ascendingmonk_migration -d ascendingmonk > "$work/pre.dump" || return 1
  docker exec -i "$db" pg_restore --list < "$work/pre.dump" >/dev/null
}

export -f backup_fixture

ensure_schema forward
[[ "$backups" == 0 && "$current_schema" == 2 ]]
cat > "$work/migrations/00003_fixture.sql" <<'SQL'
-- +goose Up
ALTER TABLE public.pages ADD COLUMN fixture_note TEXT;
-- +goose Down
ALTER TABLE public.pages DROP COLUMN fixture_note;
SQL
ensure_schema forward
[[ "$backups" == 1 && "$current_schema" == 3 ]]
ensure_schema forward
[[ "$backups" == 1 ]]
cat > "$work/migrations/00004_failure.sql" <<'SQL'
-- +goose Up
SELECT 1 / 0;
-- +goose Down
SELECT 1;
SQL
if ensure_schema forward; then
  echo "Expected the deliberately failing migration to be rejected" >&2
  exit 1
fi
check_schema
[[ "$backups" == 2 && "$current_schema" == 3 && "$pending_count" == 1 ]]
[[ $(sql -c "SELECT content FROM public.pages WHERE title='fixture'") == keep ]]
echo "PASS: backup, migration, no-op, deliberate failure and data preservation"
