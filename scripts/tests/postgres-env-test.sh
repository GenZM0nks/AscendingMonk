#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck source=scripts/lib/postgres-env.sh
source "$ROOT_DIR/scripts/lib/postgres-env.sh"

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEMP_DIR"' EXIT

ENV_FILE="$TEMP_DIR/test.env"
ERROR_FILE="$TEMP_DIR/error.log"
PASSED=0

pass() {
    printf 'PASS: %s\n' "$1"
    PASSED=$((PASSED + 1))
}

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

write_valid_test_env() {
    cat > "$ENV_FILE" <<'ENV'
# Synthetic test configuration

TEST_POSTGRES_ADMIN_PASSWORD=Admin123
TEST_POSTGRES_PASSWORD=Test123
ENV
}

write_valid_postgres_env() {
    cat > "$ENV_FILE" <<'ENV'
POSTGRES_DB=ascendingmonk_test
POSTGRES_USER=postgres
POSTGRES_PASSWORD=Admin123
MIGRATION_DB_USER=ascendingmonk_migrator
MIGRATION_DB_PASSWORD=Migration123
APP_DB_USER=ascendingmonk_app
APP_DB_PASSWORD=Application123
ENV
}

expect_rejection() {
    local description="$1"
    local profile="$2"

    if load_postgres_env "$ENV_FILE" "$profile" 2>"$ERROR_FILE"; then
        fail "$description"
    fi

    if [[ ! -s "$ERROR_FILE" ]]; then
        fail "$description: missing error message"
    fi

    pass "$description"
}

# Valid test configuration, including comments and blank lines.
write_valid_test_env

load_postgres_env "$ENV_FILE" test

[[ "$TEST_POSTGRES_ADMIN_PASSWORD" == "Admin123" ]] ||
    fail "Test administrator password"

[[ "$TEST_POSTGRES_PASSWORD" == "Test123" ]] ||
    fail "Test role password"

pass "Valid test configuration"

# Valid PostgreSQL configuration.
write_valid_postgres_env

load_postgres_env "$ENV_FILE" postgres

[[ "$POSTGRES_DB" == "ascendingmonk_test" ]] ||
    fail "PostgreSQL database name"

[[ "$APP_DB_PASSWORD" == "Application123" ]] ||
    fail "Application password"

pass "Valid PostgreSQL configuration"

# Windows line endings.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\r\nTEST_POSTGRES_PASSWORD=Test123\r\n' \
    > "$ENV_FILE"

load_postgres_env "$ENV_FILE" test

[[ "$TEST_POSTGRES_PASSWORD" == "Test123" ]] ||
    fail "CRLF line endings"

pass "CRLF line endings"

# File without a final newline.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\nTEST_POSTGRES_PASSWORD=Test123' \
    > "$ENV_FILE"

load_postgres_env "$ENV_FILE" test

pass "File without final newline"

# Optional GHCR configuration and paths containing spaces.
write_valid_postgres_env

cat >> "$ENV_FILE" <<'ENV'
IMAGE_SHA=0123456789abcdef0123456789abcdef01234567
SQLITE_SOURCE_PATH=../local data/example.sqlite
ENV

load_postgres_env "$ENV_FILE" postgres

[[ "$SQLITE_SOURCE_PATH" == "../local data/example.sqlite" ]] ||
    fail "Path containing spaces"

[[ "$IMAGE_SHA" == "0123456789abcdef0123456789abcdef01234567" ]] ||
    fail "Image SHA"

pass "Optional GHCR configuration"

# Optional page import role.
write_valid_postgres_env

cat >> "$ENV_FILE" <<'ENV'
IMPORTER_DB_USER=ascendingmonk_importer
IMPORTER_DB_PASSWORD=Importer123
ENV

load_postgres_env "$ENV_FILE" postgres

[[ "$IMPORTER_DB_USER" == "ascendingmonk_importer" &&
   "$IMPORTER_DB_PASSWORD" == "Importer123" ]] ||
    fail "Import role"

pass "Optional import role"

write_valid_postgres_env
echo 'IMPORTER_DB_USER=invalid-name' >> "$ENV_FILE"

expect_rejection "Invalid import role name" postgres

write_valid_postgres_env
echo 'IMPORTER_DB_PASSWORD=invalid!' >> "$ENV_FILE"

expect_rejection "Invalid import role password" postgres

# File values override inherited values.
write_valid_test_env

export TEST_POSTGRES_PASSWORD=Inherited123

load_postgres_env "$ENV_FILE" test

[[ "$TEST_POSTGRES_PASSWORD" == "Test123" ]] ||
    fail "Configuration precedence"

pass "File overrides inherited value"

# Missing required values must not fall back to inherited values.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\n' > "$ENV_FILE"

expect_rejection "Missing required key" test

# Empty password.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\nTEST_POSTGRES_PASSWORD=\n' \
    > "$ENV_FILE"

expect_rejection "Empty password" test

# Unsupported password syntax.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\nTEST_POSTGRES_PASSWORD=two words\n' \
    > "$ENV_FILE"

expect_rejection "Password containing spaces" test

# Duplicate configuration key.
write_valid_test_env

printf 'TEST_POSTGRES_PASSWORD=Duplicate123\n' >> "$ENV_FILE"

expect_rejection "Duplicate key" test

# Unknown configuration key.
write_valid_test_env

printf 'UNKNOWN_KEY=Unknown123\n' >> "$ENV_FILE"

expect_rejection "Unknown key" test

# Invalid database name.
write_valid_postgres_env

sed 's/^POSTGRES_DB=.*/POSTGRES_DB=invalid-name/' \
    "$ENV_FILE" > "$TEMP_DIR/invalid.env"

mv "$TEMP_DIR/invalid.env" "$ENV_FILE"

expect_rejection "Invalid database name" postgres

# Shell command substitution must never execute.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\n' > "$ENV_FILE"

# Write the command substitution literally to test rejection.
# shellcheck disable=SC2016
printf 'TEST_POSTGRES_PASSWORD=$(touch "%s")\n' \
    "$TEMP_DIR/executed" >> "$ENV_FILE"

expect_rejection "Shell command substitution" test

[[ ! -e "$TEMP_DIR/executed" ]] ||
    fail "Configuration executed a shell command"

pass "No shell execution"

# Invalid configuration must not expose sensitive values.
printf 'TEST_POSTGRES_ADMIN_PASSWORD=Admin123\nTEST_POSTGRES_PASSWORD=synthetic-secret!\n' \
    > "$ENV_FILE"

expect_rejection "Invalid sensitive value" test

if grep -Fq 'synthetic-secret!' "$ERROR_FILE"; then
    fail "Sensitive value exposed in error message"
fi

pass "Sensitive value excluded from diagnostics"

# Invalid configuration must not partially update variables.
export TEST_POSTGRES_ADMIN_PASSWORD=OriginalAdmin123
export TEST_POSTGRES_PASSWORD=OriginalTest123

printf 'TEST_POSTGRES_ADMIN_PASSWORD=ChangedAdmin123\nTEST_POSTGRES_PASSWORD=invalid!\n' \
    > "$ENV_FILE"

expect_rejection "Reject incomplete validation" test

[[ "$TEST_POSTGRES_ADMIN_PASSWORD" == "OriginalAdmin123" &&
   "$TEST_POSTGRES_PASSWORD" == "OriginalTest123" ]] ||
    fail "Partial environment update"

pass "No partial environment update"

# The target lookup must leave the caller's environment unchanged.
write_valid_postgres_env
echo 'IMAGE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' >> "$ENV_FILE"

(
    export IMAGE_SHA=selected POSTGRES_PASSWORD=original
    postgres_target "$ENV_FILE" > "$TEMP_DIR/target"
    [[ "$IMAGE_SHA" == selected && "$POSTGRES_PASSWORD" == original ]]
) || fail "Target lookup changed the caller"

[[ $(cat "$TEMP_DIR/target") == "ascendingmonk_test ascendingmonk_migrator" ]] ||
    fail "Unexpected PostgreSQL target"

pass "Configured target and isolated environment"

echo 'POSTGRES_DB=duplicate' >> "$ENV_FILE"

if postgres_target "$ENV_FILE" > "$TEMP_DIR/target" 2>"$ERROR_FILE"; then
    fail "Invalid target accepted"
fi

[[ ! -s "$TEMP_DIR/target" ]] ||
    fail "Invalid target returned values"

pass "Invalid target rejected without output"

printf '\nAll %s checks passed.\n' "$PASSED"
