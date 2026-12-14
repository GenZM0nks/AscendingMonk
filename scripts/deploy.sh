#!/usr/bin/env bash
set -euo pipefail

# Check an already trusted release directory. This does not authorise deployment.
release_compose() {
  docker compose \
    --project-name ascendingmonk-deploy \
    --project-directory "$release_dir" \
    --env-file "$postgres_env" \
    -f "$release_dir/compose.postgres.yaml" \
    -f "$release_dir/compose.prod.yaml" "$@"
}

check_release_config() {
  local file
  for file in "$release_dir/compose.postgres.yaml" "$release_dir/compose.prod.yaml" \
    "$postgres_env" "$release_dir"/migrations/*.sql; do
    if [[ ! -f "$file" || ! -s "$file" || -L "$file" ]]; then
      echo "Error: missing or invalid release input: $file" >&2
      return 1
    fi
  done

  release_compose --profile migration --profile smoke config --quiet
}

# Read-only preflight for an existing PostgreSQL deployment. Applied versions
# must form a prefix of the release's ordered SQL versions.
check_schema() {
  local container=ascendingmonk-deploy-postgres-1
  local health history path name version ordered
  local -a versions=() applied=() available=()
  health=$(docker inspect --type container --format '{{.State.Health.Status}}' "$container") || return 1
  if [[ "$health" != healthy ]]; then
    echo "Error: PostgreSQL is not healthy." >&2
    return 1
  fi

  for path in "$release_dir"/migrations/*.sql; do
    name=${path##*/}
    if [[ ! -s "$path" || ! -f "$path" || -L "$path" ||
          ! "$name" =~ ^0*([1-9][0-9]{0,17})_[a-zA-Z0-9_-]+\.sql$ ]]; then
      echo "Error: invalid or missing SQL migration: $name" >&2
      return 1
    fi
    versions+=("${BASH_REMATCH[1]}")
  done
  ordered=$(printf '%s\n' "${versions[@]}" | sort -nu) || return 1
  mapfile -t available <<< "$ordered"
  if (( ${#available[@]} != ${#versions[@]} )); then
    echo "Error: duplicate migration version." >&2
    return 1
  fi

  history=$(docker exec -e PGOPTIONS=--default_transaction_read_only=on "$container" \
    psql -X -w -At -v ON_ERROR_STOP=1 -U ascendingmonk_migration -d ascendingmonk \
    -c "SELECT CASE WHEN is_applied THEN version_id::text ELSE 'invalid' END
        FROM migration.goose_db_version ORDER BY id") || return 1
  mapfile -t applied <<< "$history"
  if [[ ${applied[0]} != 0 ]]; then
    echo "Error: missing Goose baseline." >&2
    return 1
  fi

  local index=0
  current_schema=0
  for version in "${applied[@]:1}"; do
    if [[ "$version" != "${available[index]:-missing}" ]]; then
      echo "Error: applied Goose history does not match this release." >&2
      return 1
    fi
    current_schema=$version
    index=$((index + 1))
  done
  pending_count=$((${#available[@]} - index))
  echo "PostgreSQL healthy. Schema: $current_schema. Pending migrations: $pending_count."
}

# Called under the deployment lock after release verification. Recovery must
# never advance the schema, even if a selected release contains newer SQL.
ensure_schema() {
  local mode=${1:-}
  case "$mode" in
    check) check_schema || return 1; return 0 ;;
    forward|recovery) ;;
    *) echo "Error: unknown schema operation." >&2; return 2 ;;
  esac

  check_schema || return 1
  if ((pending_count == 0)); then
    return 0
  fi
  if [[ "$mode" == recovery || ${ASCENDINGMONK_RECOVERY:-0} == 1 ]]; then
    echo "Error: recovery requires an already compatible schema." >&2
    return 1
  fi

  release_compose run --rm --no-deps -T goose validate || return 1
  if ! /usr/local/sbin/backup-postgres.sh; then
    echo "Error: pre-migration backup failed. Goose up was not started." >&2
    return 1
  fi
  if ! release_compose run --rm --no-deps -T goose up; then
    echo "Error: migration failed. Inspect the schema before retrying." >&2
    return 1
  fi
  check_schema || return 1
  if ((pending_count != 0)); then
    echo "Error: migrations remain pending after Goose up." >&2
    return 1
  fi
}

# The caller holds the deployment lock and has checked release eligibility.
deploy_application() {
  local mode=$1 service container_id actual expected
  local registry=ghcr.io/genzm0nks/ascendingmonk-postgres
  local attempt

  check_release_config || return 1
  case "$mode" in
    check)
      ensure_schema check || return 1
      return 0
      ;;
    forward)
      release_compose --profile smoke pull ascendingmonk nginx playwright || return 1
      ;;
    recovery)
      # Recovery must work with retained images, even if GHCR is unavailable.
      docker image inspect "$registry:sha-$IMAGE_SHA" "$registry-nginx:sha-$IMAGE_SHA" >/dev/null || return 1
      ;;
    *) return 2 ;;
  esac

  ensure_schema "$mode" || return 1
  release_compose up -d --no-build --no-deps --pull never ascendingmonk nginx || return 1

  for service in ascendingmonk nginx; do
    container_id=$(release_compose ps -q "$service") || return 1
    [[ -n "$container_id" && "$container_id" != *$'\n'* ]] || return 1
    actual=$(docker inspect --type container --format '{{.State.Status}} {{.Config.Image}}' "$container_id") || return 1
    expected=$registry
    if [[ "$service" == nginx ]]; then
      expected+=-nginx
    fi
    if [[ "$actual" != "running $expected:sha-$IMAGE_SHA" ]]; then
      echo "Error: $service is not running the expected image." >&2
      return 1
    fi
  done

  for ((attempt = 1; attempt <= 12; attempt++)); do
    if curl --fail --silent --show-error \
      --resolve ascendingmonk.dk:443:127.0.0.1 \
      --max-time 5 --output /dev/null https://ascendingmonk.dk/; then
      break
    fi
    if ((attempt == 12)); then
      echo "Error: application health check failed." >&2
      return 1
    fi
    sleep 5
  done

  if [[ "$mode" == forward ]]; then
    release_compose run --rm --no-deps -T --pull never playwright || return 1
  fi
  record_deployment "$IMAGE_SHA" "$current_schema"
}

if [[ ${1:-} == --check-schema ]]; then
  if [[ $# != 2 || ! $2 =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: deploy.sh --check-schema <full commit SHA>" >&2
    exit 2
  fi
  release_dir="/opt/ascendingmonk-releases/$2"
  check_schema
  exit 0
fi

# Forward releases only. Recovery must use a previously verified local release.
prepare_release() (
  set -euo pipefail
  umask 077
  local repository=https://github.com/GenZM0nks/AscendingMonk.git
  local helper=/opt/ascendingmonk-deploy/create-release-bundle.sh
  local work archive target="$release_dir"
  work=$(mktemp -d "$release_root/.prepare.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  export GIT_TERMINAL_PROMPT=0

  git -c credential.helper= clone --quiet --depth 1 --no-tags --no-checkout \
    --single-branch --filter=blob:none --branch main "$repository" "$work/repo"
  if [[ $(git -C "$work/repo" rev-parse HEAD) != "$IMAGE_SHA" ]]; then
    echo "Error: requested release is not the current main commit." >&2
    exit 1
  fi

  # Execute only the administrator-installed helper, never the fetched copy.
  (cd "$work/repo" && bash "$helper" "$IMAGE_SHA" "$work/out")
  archive="$work/out/ascendingmonk-$IMAGE_SHA.tar"
  printf '%s  %s\n' "$1" "$archive" | sha256sum --check --status || {
    echo "Error: local bundle differs from the verified delivery artifact." >&2
    exit 1
  }

  release_dir="$work/release"
  mkdir "$release_dir"
  tar -xf "$archive" -C "$release_dir"
  chmod 755 "$release_dir" "$release_dir/migrations"
  chmod 644 "$release_dir"/*.yaml "$release_dir"/migrations/*.sql
  check_release_config

  if [[ -e "$target" || -L "$target" ]]; then
    if [[ ! -d "$target" || -L "$target" ]] ||
      ! diff -qr --no-dereference "$release_dir" "$target" >/dev/null; then
      echo "Error: existing release differs. Refusing to overwrite it." >&2
      exit 1
    fi
    echo "Release already prepared: $IMAGE_SHA"
  else
    mv -T -- "$release_dir" "$target"
    echo "Prepared release: $IMAGE_SHA"
  fi
)

if [[ ${1:-} == --prepare-release ]]; then
  if [[ $# != 3 || ! $2 =~ ^[0-9a-f]{40}$ || ! $3 =~ ^[0-9a-f]{64}$ ]]; then
    echo "Usage: deploy.sh --prepare-release <full commit SHA> <bundle SHA-256>" >&2
    exit 2
  fi
  export IMAGE_SHA="$2"
  release_root=/opt/ascendingmonk-releases
  release_dir="$release_root/$IMAGE_SHA"
  postgres_env=/etc/ascendingmonk/postgres.env
  exec 9>/run/lock/ascendingmonk-deploy.lock
  flock -n 9 || { echo "Deployment lock unavailable" >&2; exit 1; }
  prepare_release "$3"
  exit 0
fi

if [[ ${1:-} == --check-config || ${1:-} == --check-release ]]; then
  if [[ $# != 2 || ! $2 =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: deploy.sh $1 <full commit SHA>" >&2
    exit 2
  fi
  export IMAGE_SHA="$2"
  release_dir="/opt/ascendingmonk-releases/$IMAGE_SHA"
  postgres_env=/etc/ascendingmonk/postgres.env
  if [[ $1 == --check-release ]]; then
    deploy_application check
    exit 0
  fi
  check_release_config
  echo "Compose configuration valid for $IMAGE_SHA"
  exit 0
fi

DEPLOY_DIR=/opt/ascendingmonk-deploy
COMPOSE_FILE="$DEPLOY_DIR/compose.prod.yaml"
LOCK_FILE=/run/lock/ascendingmonk-deploy.lock
DEPLOY_LOG=/var/log/ascendingmonk/deployments.log
RUNNING_RELEASE_CHECK="$DEPLOY_DIR/running-release.sh"

# A D line alone can describe SQLite. Require one matching PostgreSQL record.
# P <deployment ID> <image SHA> <configuration SHA> <Goose version>
check_rollback() {
  local metadata recorded_schema config_sha registry
  metadata=$(awk -F '\t' -v id="$1" '
    $1 == "D" && $2 == id { deployments++; image=$4 }
    $1 == "P" && $2 == id {
      records++; fields=NF; release=$3; config=$4; schema=$5
    }
    END {
      if (deployments != 1 || records != 1 || fields != 5 ||
          "x" image != "x" release || image !~ /^[0-9a-f]+$/ || length(image) != 40 ||
          "x" config != "x" image || schema !~ /^[1-9][0-9]*$/) exit 1
      print image, config, schema
    }
  ' "$DEPLOY_LOG") || {
    echo "Error: no unambiguous PostgreSQL release for deployment $1." >&2
    return 1
  }
  read -r IMAGE_SHA config_sha recorded_schema <<< "$metadata"
  export IMAGE_SHA
  release_dir="/opt/ascendingmonk-releases/$config_sha"
  postgres_env=/etc/ascendingmonk/postgres.env
  check_release_config || return 1
  check_schema || return 1
  if [[ "$current_schema" != "$recorded_schema" || "$pending_count" != 0 ]]; then
    echo "Error: incompatible PostgreSQL schema." >&2
    return 1
  fi
  registry=ghcr.io/genzm0nks/ascendingmonk-postgres
  docker image inspect "$registry:sha-$IMAGE_SHA" "$registry-nginx:sha-$IMAGE_SHA" >/dev/null || return 1
  echo "Deployment $1 passed PostgreSQL preflight at schema $current_schema."
}

if [[ ${1:-} == --check-rollback ]]; then
  if [[ $# != 2 || ! $2 =~ ^[1-9][0-9]*$ ]]; then
    echo "Usage: deploy.sh --check-rollback <deployment ID>" >&2
    exit 2
  fi
  check_rollback "$2"
  exit 0
fi

if [[ ${1:-} == --recover-id ]]; then
  if [[ $# != 2 || ! $2 =~ ^[1-9][0-9]*$ ]]; then
    echo "Usage: deploy.sh --recover-id <deployment ID>" >&2
    exit 2
  fi
elif [[ $# == 1 && $1 =~ ^[0-9a-f]{40}$ ]]; then
  export IMAGE_SHA="$1"
else
  echo "Error: expected a full commit SHA or --recover-id <deployment ID>." >&2
  exit 2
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

if [[ "${ASCENDINGMONK_DEPLOY_LOCK_HELD:-0}" != "1" ]]; then
  exec 9>"$LOCK_FILE"
  if ! flock -n 9; then
    echo "Error: another deployment, rollback, or comment operation is already running." >&2
    exit 1
  fi
fi

record_deployment() {
  local deployment_id previous_id

  if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
    if [[ ! -f "$DEPLOY_LOG" || ! -r "$DEPLOY_LOG" || ! -w "$DEPLOY_LOG" ]]; then
      echo "Warning: deployment log unavailable during recovery; restoration will continue." >&2
      return 0
    fi
  else
    require_healthy_log
  fi

  if ! deployment_id="$(
    awk -F '\t' '
      $1 == "D" && $2 ~ /^[0-9]+$/ && $2 > highest { highest = $2 }
      END { print highest + 1 }
    ' "$DEPLOY_LOG"
  )"; then
    if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
      echo "Warning: could not read deployment log during recovery." >&2
      return 0
    fi

    echo "Error: could not read deployment log: $DEPLOY_LOG." >&2
    return 1
  fi

  local record
  printf -v record 'D\t%s\t%s\t%s' \
    "$deployment_id" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$IMAGE_SHA"
  # Only the verified PostgreSQL path supplies configuration and schema.
  if (( $# > 0 )); then
    [[ $# == 2 && $1 == "$IMAGE_SHA" && $2 =~ ^[1-9][0-9]*$ ]] || return 1
    printf -v record '%s\nP\t%s\t%s\t%s\t%s' \
      "$record" "$deployment_id" "$IMAGE_SHA" "$1" "$2"
  fi
  if ! printf '%s\n' "$record" >> "$DEPLOY_LOG"; then
    if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
      echo "Warning: could not record recovery deployment in $DEPLOY_LOG." >&2
      return 0
    fi

    echo "Error: could not record successful deployment in $DEPLOY_LOG." >&2
    return 1
  fi

  previous_id="$(
    awk -F '\t' -v wanted="$IMAGE_SHA" -v current="$deployment_id" \
      '$1 == "D" && $4 == wanted && $2 != current { print $2; exit }' \
      "$DEPLOY_LOG"
  )"

  if [[ -n "$previous_id" ]]; then
    if ! printf 'I\t%s\t%s\tSHA previously deployed as DEPLOY_ID %s\n' \
      "$deployment_id" \
      "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
      "$previous_id" >> "$DEPLOY_LOG"; then
      if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
        echo "Warning: could not record repeated-SHA information during recovery." >&2
        return 0
      fi

      echo "Error: could not record repeated-SHA information in $DEPLOY_LOG." >&2
      return 1
    fi
    echo "Informational note added: SHA was previously deployed as DEPLOY_ID $previous_id."
  fi

  echo "Recorded successful deployment as DEPLOY_ID $deployment_id."
}

if [[ $1 == --recover-id ]]; then
  require_healthy_log
  check_rollback "$2"
  deploy_application recovery
  exit 0
fi

if [[ "${ASCENDINGMONK_RECOVERY:-0}" != "1" ]]; then
  require_healthy_log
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
  if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
    echo "Recovery target SHA $IMAGE_SHA is already running; no container change is needed."
    exit 0
  fi

  echo "Error: SHA $IMAGE_SHA is already running." >&2
  echo "Deployment aborted: no containers or deployment log entries were changed." >&2
  exit 3
fi

if ((running_status != 0)); then
  echo "Error: could not determine whether SHA $IMAGE_SHA is already running." >&2
  exit 1
fi

echo "Validating release: $IMAGE_SHA"

docker compose \
  --project-directory "$DEPLOY_DIR" \
  --env-file /dev/null \
  -f "$COMPOSE_FILE" \
  config --quiet

echo "Compose validation passed."

CUTOVER_MARKER="$DEPLOY_DIR/docker-cutover-complete"

if [[ ! -f "$CUTOVER_MARKER" ]]; then
  echo "Error: Docker cutover has not been completed." >&2
  echo "Routine deployment is blocked until the supervised cutover." >&2
  exit 3
fi

echo "Docker cutover marker found."
echo "Pulling images for release: $IMAGE_SHA"

if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
  echo "Pulling application images for recovery: $IMAGE_SHA"
  docker compose \
    --project-directory "$DEPLOY_DIR" \
    --env-file /dev/null \
    -f "$COMPOSE_FILE" \
    pull ascendingmonk nginx
else
  echo "Pulling images for release: $IMAGE_SHA"
  docker compose \
    --project-directory "$DEPLOY_DIR" \
    --env-file /dev/null \
    -f "$COMPOSE_FILE" \
    pull
fi

echo "Images pulled successfully."
echo "Updating Docker Compose services..."

docker compose \
  --project-directory "$DEPLOY_DIR" \
  --env-file /dev/null \
  -f "$COMPOSE_FILE" \
  up -d --no-build --remove-orphans ascendingmonk nginx

echo "Docker Compose services updated."
echo "Checking Docker Compose services..."

for service in ascendingmonk nginx; do
  container_id="$(
    docker compose \
      --project-directory "$DEPLOY_DIR" \
      --env-file /dev/null \
      -f "$COMPOSE_FILE" \
      ps -q "$service"
  )"

  if [[ -z "$container_id" ]]; then
    echo "Error: no running container found for $service." >&2
    exit 1
  fi

  container_state="$(
    docker inspect \
      --format '{{.State.Status}}' \
      "$container_id"
  )"

  if [[ "$container_state" != "running" ]]; then
    echo "Error: $service is $container_state, not running." >&2
    exit 1
  fi

  echo "$service is running."
done

if [[ "${ASCENDINGMONK_RECOVERY:-0}" == "1" ]]; then
  echo "Skipping Playwright tests during recovery."
else
  if docker compose \
    --project-directory "$DEPLOY_DIR" \
    --env-file /dev/null \
    -f "$COMPOSE_FILE" \
    up --no-build --exit-code-from playwright playwright
  then
    echo "Playwright tests passed."
  else
    status=$?
    echo "Deployment playwright test failed (docker compose exit code: $status)." >&2
    exit "$status"
  fi
fi

echo "Checking deployed image references..."

for service in ascendingmonk nginx; do
  container_id="$(
    docker compose \
      --project-directory "$DEPLOY_DIR" \
      --env-file /dev/null \
      -f "$COMPOSE_FILE" \
      ps -q "$service"
  )"

  actual_image="$(
    docker inspect \
      --format '{{.Config.Image}}' \
      "$container_id"
  )"

  case "$service" in
    ascendingmonk)
      expected_image="ghcr.io/genzm0nks/ascendingmonk:sha-$IMAGE_SHA"
      ;;
    nginx)
      expected_image="ghcr.io/genzm0nks/ascendingmonk-nginx:sha-$IMAGE_SHA"
      ;;
    *)
      echo "Error: Unexpected service: $service" >&2
      exit 1
      ;;
  esac

  if [[ "$actual_image" != "$expected_image" ]]; then
    echo "Error: $service is using an unexpected image." >&2
    echo "Expected: $expected_image" >&2
    echo "Actual:   $actual_image" >&2
    exit 1
  fi

  echo "$service uses the expected release image."
done

echo "Checking application health..."

HEALTH_URL="https://ascendingmonk.dk/"
HEALTH_ATTEMPTS=12
HEALTH_DELAY=5

for ((attempt = 1; attempt <= HEALTH_ATTEMPTS; attempt++)); do
  if curl --fail --silent --show-error \
    --resolve ascendingmonk.dk:443:127.0.0.1 \
    --max-time 5 \
    --output /dev/null \
    "$HEALTH_URL"; then
    echo "Health check passed."
    record_deployment
    exit 0
  fi

  echo "Health check attempt $attempt/$HEALTH_ATTEMPTS failed."

  if ((attempt < HEALTH_ATTEMPTS)); then
    sleep "$HEALTH_DELAY"
  fi
done

echo "Error: application health check failed." >&2
exit 1
