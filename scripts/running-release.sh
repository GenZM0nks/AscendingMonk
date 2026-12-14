#!/usr/bin/env bash
set -euo pipefail

PROJECT=ascendingmonk-deploy
SHA_PATTERN='^[0-9a-f]{40}$'

if [[ $# -ne 1 ]]; then
  echo "Usage: running-release.sh <40-character Git commit SHA>" >&2
  exit 2
fi

IMAGE_SHA="$1"

if [[ ! "$IMAGE_SHA" =~ $SHA_PATTERN ]]; then
  echo "Error: release must be a 40-character lowercase hexadecimal SHA." >&2
  exit 2
fi

# Duplicate image check only. Rollback eligibility also requires verified
# configuration and schema information from the deployment script.
running_count=0

for service in ascendingmonk nginx; do
  if ! ids=$(docker ps --quiet --no-trunc \
    --filter "label=com.docker.compose.project=$PROJECT" \
    --filter "label=com.docker.compose.service=$service" \
    --filter "status=running"); then
    echo "Error: could not list running $service containers." >&2
    exit 1
  fi

  [[ -n "$ids" ]] || continue
  if [[ "$ids" == *$'\n'* ]]; then
    echo "Error: multiple running containers for $service." >&2
    exit 1
  fi

  if ! actual=$(docker inspect --type container \
    --format '{{.State.Status}} {{.Config.Image}}' "$ids"); then
    echo "Error: could not inspect $service." >&2
    exit 1
  fi

  if [[ "$actual" != "running "?* ]]; then
    echo "Error: unexpected state while inspecting $service." >&2
    exit 1
  fi

  image=ghcr.io/genzm0nks/ascendingmonk-postgres
  if [[ "$service" == nginx ]]; then
    image+=-nginx
  fi

  if [[ "$actual" == "running $image:sha-$IMAGE_SHA" ]]; then
    running_count=$((running_count + 1))
  fi
done

if ((running_count == 2)); then
  exit 3
fi

exit 0
