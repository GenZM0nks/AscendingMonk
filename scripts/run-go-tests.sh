#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "Running configuration loader tests..."

bash scripts/tests/postgres-env-test.sh

ENV_FILE=".env.test"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: $ENV_FILE does not exist." >&2
    echo "Create it using .env.test.example." >&2
    exit 1
fi

# Load and validate test database configuration.
# shellcheck source=scripts/lib/postgres-env.sh
source "$ROOT_DIR/scripts/lib/postgres-env.sh"

load_postgres_env "$ENV_FILE" test

bash scripts/provision-test-postgres.sh

echo "Running complete Go test suite..."

go test -count=1 "$@" ./...
