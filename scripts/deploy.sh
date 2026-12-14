#!/usr/bin/env bash
set -euo pipefail

# Check an already trusted release directory. This does not authorise deployment.
release_compose() (
  unset POSTGRES_DB MIGRATION_DB_USER
  docker compose \
    --project-name ascendingmonk-deploy \
    --project-directory "$release_dir" \
    --env-file "$postgres_env" \
    -f "$release_dir/compose.postgres.yaml" \
    -f "$release_dir/compose.prod.yaml" "$@"
)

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
  local target database role

  # shellcheck source=scripts/lib/postgres-env.sh
  source /opt/ascendingmonk-deploy/lib/postgres-env.sh || return 1

  target=$(postgres_target "$postgres_env") || return 1
  read -r database role <<< "$target" || return 1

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
    psql -X -w -At -v ON_ERROR_STOP=1 -U "$role" -d "$database" \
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

  # Repair requires the recorded schema to precede the current schema.
  if [[ -n ${1:-} ]]; then
    if [[ "$current_schema" == "$1" ]] || ! grep -Fxq -- "$1" <<< "$history"; then
      echo "Error: schema has not advanced from the recorded version." >&2
      return 1
    fi
  fi

  pending_count=$((${#available[@]} - index))
  echo "PostgreSQL healthy. Schema: $current_schema. Pending migrations: $pending_count."
}

# Called under the deployment lock after release verification. Recovery must
# never advance the schema, even if a selected release contains newer SQL.
ensure_schema() {
  local mode=${1:-}
  case "$mode" in
    check) check_schema || return 1; return 0 ;;
    forward|repair|recovery) ;;
    *) echo "Error: unknown schema operation." >&2; return 2 ;;
  esac

  check_schema || return 1
  if ((pending_count == 0)); then
    return 0
  fi
  if [[ "$mode" != forward || ${ASCENDINGMONK_RECOVERY:-0} == 1 ]]; then
    echo "Error: repair or recovery requires an already compatible schema." >&2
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
    forward|repair)
      release_compose --profile smoke pull ascendingmonk nginx playwright || return 1
      ;;
    recovery)
      # Recovery must work with retained images, even if GHCR is unavailable.
      docker image inspect "$registry:sha-$IMAGE_SHA" "$registry-nginx:sha-$IMAGE_SHA" >/dev/null || return 1
      ;;
    *) return 2 ;;
  esac

  ensure_schema "$mode" || return 1
  update_started=1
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

  if [[ "$mode" == forward || "$mode" == repair ]]; then
    release_compose run --rm --no-deps -T --pull never playwright || return 1
  fi
  record_deployment "${release_dir##*/}" "$current_schema" || return 1
  update_started=0
}

if [[ ${1:-} == --check-schema ]]; then
  if [[ $# != 2 || ! $2 =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: deploy.sh --check-schema <full commit SHA>" >&2
    exit 2
  fi
  release_dir="/opt/ascendingmonk-releases/$2"
  postgres_env=/etc/ascendingmonk/postgres.env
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
LOCK_FILE=/run/lock/ascendingmonk-deploy.lock
DEPLOY_LOG=/var/log/ascendingmonk/deployments.log

# Ordinary releases share a commit. Only the original cutover may mix commits.
# One administrator-verified B line records the image, configuration and schema.
release_pair_allowed() {
  [[ $1 =~ ^[0-9a-f]{40}$ && $2 =~ ^[0-9a-f]{40}$ && $3 =~ ^[1-9][0-9]*$ ]] || return 1
  if [[ "$1" == "$2" ]]; then return 0; fi
  local expected baseline
  printf -v expected 'B\t%s\t%s\t%s' "$1" "$2" "$3"
  baseline=$(awk -F '\t' '$1 == "B" { print }' "$DEPLOY_LOG") || return 1
  [[ "$baseline" == "$expected" ]]
}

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
          config !~ /^[0-9a-f]+$/ || length(config) != 40 || schema !~ /^[1-9][0-9]*$/) exit 1
      print image, config, schema
    }
  ' "$DEPLOY_LOG") || {
    echo "Error: no unambiguous PostgreSQL release for deployment $1." >&2
    return 1
  }
  read -r IMAGE_SHA config_sha recorded_schema <<< "$metadata"
  if ! release_pair_allowed "$IMAGE_SHA" "$config_sha" "$recorded_schema"; then
    echo "Error: unverified configuration for deployment $1." >&2
    return 1
  fi

  # Repair checks the failed release against the advanced database.
  if [[ -n ${2:-} ]]; then
    IMAGE_SHA=$2
    config_sha=$2
  fi

  export IMAGE_SHA
  release_dir="/opt/ascendingmonk-releases/$config_sha"
  postgres_env=/etc/ascendingmonk/postgres.env
  check_release_config || return 1

  if [[ -n ${2:-} ]]; then
    check_schema "$recorded_schema" || return 1
    [[ "$pending_count" == 0 ]] || return 1
    return 0
  fi

  check_schema || return 1
  if [[ "$current_schema" != "$recorded_schema" || "$pending_count" != 0 ]]; then
    echo "Error: incompatible PostgreSQL schema." >&2
    return 1
  fi
  registry=ghcr.io/genzm0nks/ascendingmonk-postgres
  docker image inspect "$registry:sha-$IMAGE_SHA" "$registry-nginx:sha-$IMAGE_SHA" >/dev/null || return 1
  echo "Deployment $1 passed PostgreSQL preflight at schema $current_schema."
}

if [[ ${1:-} == --check-repair ]]; then
  [[ $# == 3 && $2 =~ ^[1-9][0-9]*$ && $3 =~ ^[0-9a-f]{40}$ ]] || exit 2
  check_rollback "$2" "$3"
  exit 0
fi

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
elif [[ ( ${1:-} == --forward || ${1:-} == --repair ) &&
        $# == 3 && $2 =~ ^[0-9a-f]{40}$ &&
        $3 =~ ^[0-9a-f]{64}$ ]]; then
  if [[ ${ASCENDINGMONK_DEPLOY_LOCK_HELD:-0} != 1 ]]; then
    echo "Error: forward deployment requires the deployment wrapper." >&2
    exit 1
  fi
  export IMAGE_SHA="$2"
else
  echo "Error: use deploy-with-rollback.sh for forward deployments." >&2
  exit 2
fi

require_healthy_log() {
  if [[ ! -f "$DEPLOY_LOG" ]]; then
    echo "Error: deployment log is missing: $DEPLOY_LOG" >&2
    echo "Deployment aborted before images were pulled." >&2
    return 1
  fi

  if [[ ! -r "$DEPLOY_LOG" || ( ${1:-0} != 1 && ! -w "$DEPLOY_LOG" ) ]]; then
    echo "Error: insufficient access to deployment log: $DEPLOY_LOG" >&2
    echo "Deployment aborted before images were pulled." >&2
    return 1
  fi

  if ! awk -F '\t' '
    $1 == "D" && $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9a-f]{40}$/ { found = 1 }
    END { exit(found ? 0 : 1) }
  ' "$DEPLOY_LOG"; then
    echo "Error: deployment log has no valid successful deployment record." >&2
    echo "Deployment aborted before images were pulled." >&2
    return 1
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
    require_healthy_log || return 1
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
    [[ $# == 2 ]] || return 1
    release_pair_allowed "$IMAGE_SHA" "$1" "$2" || return 1
    printf -v record '%s\nP\t%s\t%s\t%s\t%s' \
      "$record" "$deployment_id" "$IMAGE_SHA" "$1" "$2"
  fi
  # Publish the complete deployment record under the existing lock.
  if ! (
    tmp=$(mktemp "${DEPLOY_LOG}.XXXXXXXX") || exit 1
    trap 'rm -f -- "$tmp"' EXIT

    cp --preserve=mode,ownership -- "$DEPLOY_LOG" "$tmp" || exit 1

    if [[ -e /sys/fs/selinux/enforce ]]; then
      chcon --reference="$DEPLOY_LOG" "$tmp" || exit 1
    fi

    printf '%s\n' "$record" >> "$tmp" || exit 1
    mv -fT -- "$tmp" "$DEPLOY_LOG" || exit 1
  ); then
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
  require_healthy_log "${ASCENDINGMONK_RECOVERY:-0}" || exit 1
  check_rollback "$2"
  deploy_application recovery
  exit 0
fi

require_healthy_log
if [[ ! -f "$DEPLOY_DIR/docker-cutover-complete" ]]; then
  echo "Error: Docker cutover marker missing." >&2
  exit 1
fi

release_root=/opt/ascendingmonk-releases
release_dir="$release_root/$IMAGE_SHA"
postgres_env=/etc/ascendingmonk/postgres.env
# A preparation command must never propagate the recovery signal.
trap 'exit 1' ERR
prepare_release "$3"
trap - ERR

# Reserve 20 for failures during application replacement or its checks.
# History write failures also require a recovery decision.
update_started=0
if ! deploy_application "${1#--}"; then
  if ((update_started)); then exit 20; fi
  exit 1
fi
