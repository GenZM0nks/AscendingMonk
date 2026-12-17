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

# Load and validate database configuration.
# shellcheck source=scripts/lib/postgres-env.sh
source "$ROOT_DIR/scripts/lib/postgres-env.sh"

# The optional import role comes from the file only, never the caller.
unset IMPORTER_DB_USER IMPORTER_DB_PASSWORD

load_postgres_env "$ENV_FILE" postgres

# Database roles must have separate responsibilities.
if [[ "$POSTGRES_USER" == "$MIGRATION_DB_USER" ||
      "$POSTGRES_USER" == "$APP_DB_USER" ||
      "$MIGRATION_DB_USER" == "$APP_DB_USER" ]]; then
    echo "Error: Database roles must be distinct." >&2
    exit 1
fi

compose_env=(
    -e MIGRATION_DB_USER
    -e MIGRATION_DB_PASSWORD
    -e APP_DB_USER
    -e APP_DB_PASSWORD
)

# The import role is optional, but needs both a name and a password.
if [[ -n "${IMPORTER_DB_USER:-}" || -n "${IMPORTER_DB_PASSWORD:-}" ]]; then
    if [[ -z "${IMPORTER_DB_USER:-}" || -z "${IMPORTER_DB_PASSWORD:-}" ]]; then
        echo "Error: IMPORTER_DB_USER and IMPORTER_DB_PASSWORD must be set together." >&2
        exit 1
    fi

    if [[ "$IMPORTER_DB_USER" == "$POSTGRES_USER" ||
          "$IMPORTER_DB_USER" == "$MIGRATION_DB_USER" ||
          "$IMPORTER_DB_USER" == "$APP_DB_USER" ]]; then
        echo "Error: Database roles must be distinct." >&2
        exit 1
    fi

    compose_env+=(-e IMPORTER_DB_USER -e IMPORTER_DB_PASSWORD)
fi

echo "Provisioning PostgreSQL database roles..."

docker compose \
    --project-name "$PROJECT_NAME" \
    --env-file "$ENV_FILE" \
    -f compose.postgres.yaml \
    exec -T \
    "${compose_env[@]}" \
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
\getenv importer_user IMPORTER_DB_USER
\getenv importer_password IMPORTER_DB_PASSWORD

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

-- Optional page import role: may only stage rows in temporary tables and
-- read, add and update pages.
\if :{?importer_user}

SELECT format(
    'CREATE ROLE %I LOGIN PASSWORD %L',
    :'importer_user',
    :'importer_password'
)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname = :'importer_user'
)
\gexec

ALTER ROLE :"importer_user"
    NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

GRANT CONNECT, TEMPORARY ON DATABASE :"db_name"
    TO :"importer_user";

GRANT USAGE ON SCHEMA public
    TO :"importer_user";

REVOKE ALL ON SCHEMA migration FROM :"importer_user";

-- pages is created by a migration, so it is missing on a fresh database.
SELECT to_regclass('public.pages') IS NULL AS pages_missing
\gset

\if :pages_missing
\echo 'Note: public.pages does not exist yet. Run provisioning again after the migrations to grant the import role access to it.'
\else
GRANT SELECT, INSERT, UPDATE ON public.pages
    TO :"importer_user";
\endif

-- An existing role is reused as it is. Reject it, rolling back this run,
-- if it can do more than read, add and update pages, for example through
-- a manual grant, a role membership or a table it owns.
SELECT set_config('ascendingmonk.importer_user', :'importer_user', true)
    AS importer_setting
\gset

DO $check$
DECLARE
    importer text := current_setting('ascendingmonk.importer_user');
    excess text;
BEGIN
    SELECT string_agg(item, ', ' ORDER BY item) INTO excess
    FROM (
        SELECT format('member of %s', m.roleid::regrole) AS item
        FROM pg_auth_members m
        JOIN pg_roles r ON r.oid = m.member
        WHERE r.rolname = importer

        UNION ALL

        SELECT format('%s on %s', p.priv, c.oid::regclass)
        FROM pg_class c
        CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE',
                                'TRUNCATE', 'REFERENCES', 'TRIGGER',
                                'MAINTAIN']) AS p(priv)
        WHERE c.relnamespace = 'public'::regnamespace
          AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
          AND has_table_privilege(importer, c.oid, p.priv)
          AND NOT (c.relname = 'pages' AND p.priv IN ('SELECT', 'INSERT', 'UPDATE'))
    ) AS found;

    IF excess IS NOT NULL THEN
        RAISE EXCEPTION 'Import role % has privileges beyond the documented set: %. Nothing was changed. Remove them manually, then run provisioning again.',
                        quote_ident(importer), excess;
    END IF;
END
$check$;

\endif

COMMIT;

SQL

echo "PostgreSQL role provisioning completed."
