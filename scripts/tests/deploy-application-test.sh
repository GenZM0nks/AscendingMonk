#!/usr/bin/env bash
# Load only the new function. All external operations are simulated.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed -n '/^deploy_application() {$/,/^}$/p' scripts/deploy.sh > "$work/app.sh"
# shellcheck source=/dev/null
source "$work/app.sh"
current_schema=2
export current_schema
IMAGE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

export release_dir="./$IMAGE_SHA"

step() {
  echo "$1" >> "$work/events"
  [[ "$scenario" != "$1" ]]
}

check_release_config() { step config; }
ensure_schema() { [[ "$1" == "$expected_mode" ]] && step schema; }
record_deployment() { [[ "$1" == "$IMAGE_SHA" && "$2" == 2 ]] && step record; }
curl() { step health; }
sleep() { :; }

release_compose() {
  case "$*" in
    '--profile smoke pull ascendingmonk nginx playwright') step pull ;;
    'up -d --no-build --no-deps --pull never ascendingmonk nginx') step update ;;
    'ps -q ascendingmonk') echo aabbcc112233 ;;
    'ps -q nginx') echo ddeeff445566 ;;
    'run --rm --no-deps -T --pull never playwright') step smoke ;;
    *) echo unexpected >> "$work/events"; return 1 ;;
  esac
}

docker() {
  local image=ghcr.io/genzm0nks/ascendingmonk-postgres
  if [[ "$1 $2" == 'image inspect' ]]; then
    step cached
    return
  fi
  [[ "$1" == inspect ]] || return 1
  case "${!#}" in
    aabbcc112233) ;;
    ddeeff445566) image+=-nginx ;;
    *) return 1 ;;
  esac
  if [[ "$scenario" == mismatch ]]; then image=wrong; fi
  echo "running $image:sha-$IMAGE_SHA"
}

# The extracted function invokes these test doubles indirectly.
export -f check_release_config ensure_schema record_deployment curl sleep release_compose docker

check() {
  local scenario=$1 expected_mode=$2 status=0 events
  : > "$work/events"
  deploy_application "$expected_mode" >/dev/null 2>&1 || status=$?
  events=$(uniq "$work/events" | paste -sd ' ' -)
  if [[ "$status" != "$3" || "$events" != "$4" ]]; then
    echo "FAIL $scenario ($status): $events" >&2
    exit 1
  fi
  echo "PASS $scenario"
}

check preview check 0 'config schema'
check schema check 1 'config schema'
check success forward 0 'config pull schema update health smoke record'
check success repair 0 'config pull schema update health smoke record'
check schema repair 1 'config pull schema'
check smoke repair 1 'config pull schema update health smoke'
check config forward 1 'config'
check pull forward 1 'config pull'
check schema forward 1 'config pull schema'
check update forward 1 'config pull schema update'
check mismatch forward 1 'config pull schema update'
check health forward 1 'config pull schema update health'
check smoke forward 1 'config pull schema update health smoke'
check record forward 1 'config pull schema update health smoke record'
check cached recovery 1 'config cached'
check recovery recovery 0 'config cached schema update health record'
