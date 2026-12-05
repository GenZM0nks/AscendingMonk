#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ENV_FILE=".env.test"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: $ENV_FILE does not exist." >&2
    exit 1
fi

# Load and validate test database configuration.
# shellcheck source=scripts/lib/postgres-env.sh
source "$ROOT_DIR/scripts/lib/postgres-env.sh"

load_postgres_env "$ENV_FILE" test

compose=(
    docker compose
    --env-file "$ENV_FILE"
    -f compose.test.yaml
)

echo "Starting PostgreSQL test infrastructure..."

"${compose[@]}" up -d --wait postgres-test

echo "Provisioning test role and databases..."

"${compose[@]}" exec -T \
    -e TEST_POSTGRES_ADMIN_PASSWORD \
    -e TEST_POSTGRES_PASSWORD \
    postgres-test \
    psql -X -U postgres -d postgres \
    -v ON_ERROR_STOP=1 <<'SQL'

\getenv admin_password TEST_POSTGRES_ADMIN_PASSWORD
\getenv test_password TEST_POSTGRES_PASSWORD

-- Reconcile credentials for the disposable test environment.
ALTER ROLE postgres PASSWORD :'admin_password';

SELECT format(
    'CREATE ROLE ascendingmonk_test LOGIN PASSWORD %L',
    :'test_password'
)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname = 'ascendingmonk_test'
)
\gexec

ALTER ROLE ascendingmonk_test
    LOGIN PASSWORD :'test_password'
    NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

SELECT format(
    'CREATE DATABASE %I OWNER ascendingmonk_test',
    name
)
FROM (
    VALUES
        ('ascendingmonk_app_test'),
        ('ascendingmonk_import_test'),
        ('ascendingmonk_e2e_test')
) AS test_databases(name)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_database
    WHERE datname = name
)
\gexec

SQL

for db in \
    ascendingmonk_app_test \
    ascendingmonk_import_test \
    ascendingmonk_e2e_test
do
    echo "Preparing $db..."

    "${compose[@]}" exec -T postgres-test \
        psql -X -U postgres -d "$db" \
        -v ON_ERROR_STOP=1 <<'SQL'

CREATE SCHEMA IF NOT EXISTS migration
    AUTHORIZATION ascendingmonk_test;

SQL

    GOOSE_DBSTRING="postgres://ascendingmonk_test:${TEST_POSTGRES_PASSWORD}@postgres-test:5432/${db}?sslmode=disable" \
        "${compose[@]}" run --rm --no-deps \
        -e GOOSE_DBSTRING \
        goose-test up
done

echo "PostgreSQL test infrastructure is ready."
