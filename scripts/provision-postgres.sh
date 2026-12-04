#!/usr/bin/env bash

set -euo pipefail

# Resolve the repository root independently of the working directory.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ENV_FILE="${1:-.env.postgres}"
PROJECT_NAME="${2:-ascendingmonk-postgres}"

if [[ "$ENV_FILE" != ".env.postgres" && -z "${2:-}" ]]; then
    echo "Error: An explicit Compose project is required when using an alternative environment file." >&2
    exit 1
fi

if [[ "$ENV_FILE" != ".env.postgres" &&
      "$PROJECT_NAME" == "ascendingmonk-postgres" ]]; then
    echo "Error: Alternative environment files must not target the development project." >&2
    exit 1
fi

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: $ENV_FILE does not exist." >&2
    exit 1
fi

# Load and export database configuration.
set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

# Validate required configuration.
: "${POSTGRES_DB:?POSTGRES_DB is required}"
: "${POSTGRES_USER:?POSTGRES_USER is required}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"
: "${MIGRATION_DB_USER:?MIGRATION_DB_USER is required}"
: "${MIGRATION_DB_PASSWORD:?MIGRATION_DB_PASSWORD is required}"
: "${APP_DB_USER:?APP_DB_USER is required}"
: "${APP_DB_PASSWORD:?APP_DB_PASSWORD is required}"

if [[ "$POSTGRES_USER" == "$MIGRATION_DB_USER" ||
      "$POSTGRES_USER" == "$APP_DB_USER" ||
      "$MIGRATION_DB_USER" == "$APP_DB_USER" ]]; then
    echo "Error: Database roles must be distinct." >&2
    exit 1
fi

# Validate values used in the Goose connection URI.
if [[ ! "$MIGRATION_DB_PASSWORD" =~ ^[a-zA-Z0-9]+$ ]]; then
    echo "Error: Migration database password must be alphanumeric." >&2
    exit 1
fi

if [[ ! "$MIGRATION_DB_USER" =~ ^[a-zA-Z0-9_]+$ ||
      ! "$POSTGRES_DB" =~ ^[a-zA-Z0-9_]+$ ]]; then
    echo "Error: Migration role and database names must contain only letters, digits and underscores." >&2
    exit 1
fi

echo "Provisioning PostgreSQL database roles..."

docker compose \
    --project-name "$PROJECT_NAME" \
    --env-file "$ENV_FILE" \
    -f compose.postgres.yaml \
    exec -T \
    -e MIGRATION_DB_USER \
    -e MIGRATION_DB_PASSWORD \
    -e APP_DB_USER \
    -e APP_DB_PASSWORD \
    postgres \
    psql -X \
    -U "$POSTGRES_USER" \
    -d "$POSTGRES_DB" \
    -v ON_ERROR_STOP=1 <<'SQL'

\getenv db_name POSTGRES_DB
\getenv migration_user MIGRATION_DB_USER
\getenv migration_password MIGRATION_DB_PASSWORD
\getenv app_user APP_DB_USER
\getenv app_password APP_DB_PASSWORD

BEGIN;

-- Create the migration role if it does not exist.
SELECT format(
    'CREATE ROLE %I LOGIN PASSWORD %L',
    :'migration_user',
    :'migration_password'
)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname = :'migration_user'
)
\gexec

-- Create the application role if it does not exist.
SELECT format(
    'CREATE ROLE %I LOGIN PASSWORD %L',
    :'app_user',
    :'app_password'
)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname = :'app_user'
)
\gexec

-- Restrict administrative privileges.
ALTER ROLE :"migration_user"
    NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

ALTER ROLE :"app_user"
    NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

-- Restrict database access.
REVOKE ALL ON DATABASE :"db_name" FROM PUBLIC;

GRANT CONNECT ON DATABASE :"db_name"
    TO :"migration_user", :"app_user";

-- Configure the application schema.
REVOKE ALL ON SCHEMA public FROM PUBLIC;

GRANT USAGE, CREATE ON SCHEMA public
    TO :"migration_user";

GRANT USAGE ON SCHEMA public
    TO :"app_user";

-- Separate migration metadata from application data.
CREATE SCHEMA IF NOT EXISTS migration
    AUTHORIZATION :"migration_user";

REVOKE ALL ON SCHEMA migration FROM PUBLIC;
REVOKE ALL ON SCHEMA migration FROM :"app_user";

-- Grant access to future application tables.
ALTER DEFAULT PRIVILEGES
    FOR ROLE :"migration_user"
    IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE
    ON TABLES TO :"app_user";

-- Grant access to future application sequences.
ALTER DEFAULT PRIVILEGES
    FOR ROLE :"migration_user"
    IN SCHEMA public
    GRANT USAGE ON SEQUENCES TO :"app_user";

COMMIT;

SQL

echo "PostgreSQL role provisioning completed."
