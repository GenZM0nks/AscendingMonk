#!/usr/bin/env bash
set -euo pipefail

DEPLOY_DIR=/opt/ascendingmonk-deploy
DEPLOY_SCRIPT="$DEPLOY_DIR/deploy.sh"
RUNNING_RELEASE_CHECK="$DEPLOY_DIR/running-release.sh"
LOCK_FILE=/run/lock/ascendingmonk-deploy.lock
DEPLOY_LOG=/var/log/ascendingmonk/deployments.log
SHA_PATTERN='^[0-9a-f]{40}$'

if [[ $# -ne 2 || ! $2 =~ ^[0-9a-f]{64}$ ]]; then
  echo "Usage: deploy-with-rollback.sh <full commit SHA> <bundle SHA-256>" >&2
  exit 2
fi

IMAGE_SHA="$1"

if [[ ! "$IMAGE_SHA" =~ $SHA_PATTERN ]]; then
  echo "Error: release must be a 40-character lowercase hexadecimal SHA." >&2
  exit 2
fi

if [[ ! -x "$DEPLOY_SCRIPT" ]]; then
  echo "Error: deployment script is not executable: $DEPLOY_SCRIPT" >&2
  exit 1
fi

require_healthy_log() {
  if [[ ! -f "$DEPLOY_LOG" ]]; then
    echo "Error: deployment log is missing: $DEPLOY_LOG" >&2
    echo "Deployment aborted before images were pulled." >&2
    exit 1
  fi

  if [[ ! -r "$DEPLOY_LOG" || ! -w "$DEPLOY_LOG" ]]; then
    echo "Error: deployment log is not readable and writable: $DEPLOY_LOG" >&2
    echo "Deployment aborted before images were pulled." >&2
    exit 1
  fi

  if ! awk -F '\t' '
    $1 == "D" && $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9a-f]{40}$/ { found = 1 }
    END { exit(found ? 0 : 1) }
  ' "$DEPLOY_LOG"; then
    echo "Error: deployment log has no valid successful deployment record." >&2
    echo "Deployment aborted before images were pulled." >&2
    exit 1
  fi
}

require_healthy_log

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  echo "Error: another deployment, rollback, or comment operation is already running." >&2
  exit 1
fi

if [[ ! -x "$RUNNING_RELEASE_CHECK" ]]; then
  echo "Error: running-release check is not executable: $RUNNING_RELEASE_CHECK" >&2
  exit 1
fi

set +e
"$RUNNING_RELEASE_CHECK" "$IMAGE_SHA"
running_status=$?
set -e

if ((running_status == 3)); then
  echo "Error: SHA $IMAGE_SHA is already running." >&2
  echo "Deployment aborted: no containers or deployment log entries were changed." >&2
  exit 3
fi

if ((running_status != 0)); then
  echo "Error: could not determine whether SHA $IMAGE_SHA is already running." >&2
  exit 1
fi

timestamp() {
  date -u '+%Y-%m-%dT%H:%M:%SZ'
}

append_event() {
  local event="$1"
  local sha="$2"
  local status="$3"

  printf '%s\t%s\t%s\t%s\n' \
    "$event" \
    "$(timestamp)" \
    "$sha" \
    "$status" >> "$DEPLOY_LOG"
}

try_append_event() {
  if ! append_event "$@"; then
    echo "Warning: could not write deployment event to $DEPLOY_LOG." >&2
  fi
}

# Capture the actual fallback before an attempted update can append records.
previous=$(awk -F '\t' '$1 == "D" { last=$0 } END { print last }' "$DEPLOY_LOG")
IFS=$'\t' read -r _ previous_id _ previous_sha <<< "$previous"
if [[ ! "$previous_id" =~ ^[1-9][0-9]*$ || ! "$previous_sha" =~ $SHA_PATTERN ]]; then
  echo "Error: invalid latest deployment record." >&2
  exit 1
fi
live_status=0
"$RUNNING_RELEASE_CHECK" "$previous_sha" || live_status=$?
if ((live_status != 3)); then
  echo "Error: last deployment does not match the live images." >&2
  exit 1
fi
"$DEPLOY_SCRIPT" --check-rollback "$previous_id"

write_smoke_credentials() (
  set -euo pipefail
  umask 077

  file=/etc/ascendingmonk/prod-secrets.env

  if ! IFS= read -r -t 15 -d '' username ||
     ! IFS= read -r -t 15 -d '' password ||
     [[ -z $username || -z $password ||
        $username == *[[:cntrl:]]* ||
        $password == *[[:cntrl:]]* ]]; then
    echo "Error: missing or invalid smoke credentials." >&2
    exit 1
  fi

  tmp=$(mktemp "$file.XXXXXXXX")
  trap 'rm -f -- "$tmp"' EXIT

  compose_value() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//\$/\$\$}
    printf '%s="%s"\n' "$2" "$value"
  }

  {
    compose_value "$username" TEST_USERNAME
    compose_value "$password" TEST_PASSWORD
    echo 'BASE_URL=https://ascendingmonk.dk'
  } > "$tmp"

  mv -fT -- "$tmp" "$file"
)

write_smoke_credentials

append_event A "$IMAGE_SHA" STARTED
export ASCENDINGMONK_DEPLOY_LOCK_HELD=1
status=0
"$DEPLOY_SCRIPT" --forward "$IMAGE_SHA" "$2" || status=$?
if ((status == 0)); then
  try_append_event S "$IMAGE_SHA" DEPLOYMENT_SUCCEEDED
  exit 0
fi

try_append_event F "$IMAGE_SHA" DEPLOYMENT_FAILED
if ((status != 20)); then
  echo "Error: deployment failed without an application recovery signal. Inspect the release." >&2
  exit 1
fi

# A successful migration may have invalidated the previous schema.
if ! "$DEPLOY_SCRIPT" --check-rollback "$previous_id"; then
  try_append_event R "$previous_sha" ROLLBACK_BLOCKED
  echo "Error: recovery preflight failed. Manual intervention required." >&2
  exit 1
fi
try_append_event R "$previous_sha" ROLLBACK_STARTED
if ASCENDINGMONK_RECOVERY=1 "$DEPLOY_SCRIPT" --recover-id "$previous_id"; then
  try_append_event R "$previous_sha" ROLLBACK_SUCCEEDED
  echo "Previous release restored. Requested deployment failed." >&2
else
  try_append_event R "$previous_sha" ROLLBACK_FAILED
  echo "Error: recovery failed. Manual intervention required." >&2
fi
exit 1
