#!/usr/bin/env bash
# Simulate Docker locally without accessing a daemon or production credentials.
set -euo pipefail

script="$(dirname "$0")/../running-release.sh"
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

docker() {
  local image=ghcr.io/genzm0nks/ascendingmonk-postgres
  case "$1" in
    ps)
      [[ "$scenario" != unavailable ]] || return 1
      [[ "$*" == *"project=ascendingmonk-deploy "* ]] || return 1
      case "$*" in
        *service=ascendingmonk*) echo app ;;
        *service=nginx*)
          case "$scenario" in
            missing) return 0 ;;
            duplicate) printf 'web1\nweb2\n' ;;
            *) echo web ;;
          esac ;;
        *) return 1 ;;
      esac ;;
    inspect)
      [[ "$scenario" != failed ]] || return 1
      if [[ "${!#}" == web ]]; then
        image+=-nginx
      fi
      case "$scenario" in
        stopped) echo "exited $image:sha-$sha" ;;
        legacy) echo "running ${image/-postgres/}:sha-$sha" ;;
        *) echo "running $image:sha-$sha" ;;
      esac ;;
    *) return 1 ;;
  esac
}

export -f docker
export sha

check() {
  local status=0
  local scenario="$1"
  export scenario
  bash "$script" "$2" 2>/dev/null || status=$?
  if [[ "$status" != "$3" ]]; then
    echo "FAIL $1 expected $3, got $status" >&2
    exit 1
  fi
  echo "PASS $1"
}

check matching "$sha" 3
check different bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 0
check missing "$sha" 0
check legacy "$sha" 0
check invalid short 2
check duplicate "$sha" 1
check unavailable "$sha" 1
check failed "$sha" 1
check stopped "$sha" 1
