#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Load and validate test database configuration.
# shellcheck source=scripts/lib/postgres-env.sh
source "$ROOT_DIR/scripts/lib/postgres-env.sh"

load_postgres_env ".env.test" test

bash scripts/provision-test-postgres.sh

compose=(
    docker compose
    --env-file .env.test
    -f compose.test.yaml
    -f compose.e2e.yaml
)

echo "Stopping existing E2E application..."

"${compose[@]}" stop ascendingmonk-e2e

echo "Preparing synthetic E2E test data..."

"${compose[@]}" exec -T postgres-test \
    psql -X -U postgres \
    -d ascendingmonk_e2e_test \
    -v ON_ERROR_STOP=1 <<'SQL'

BEGIN;

TRUNCATE TABLE
    public.session_tokens,
    public.pages,
    public.users
RESTART IDENTITY;

INSERT INTO public.pages (
    title,
    url,
    language,
    last_updated,
    content
)
VALUES (
    'Fortran',
    'https://example.invalid/fortran',
    'en',
    CURRENT_TIMESTAMP,
    'Fortran...'
);

COMMIT;

SQL

echo "Starting E2E application..."

"${compose[@]}" up -d --build --force-recreate ascendingmonk-e2e

echo "E2E application started."
echo "Base URL: http://127.0.0.1:8082"
