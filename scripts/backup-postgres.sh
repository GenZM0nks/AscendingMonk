#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

container=ascendingmonk-deploy-postgres-1

# shellcheck source=scripts/lib/postgres-env.sh
source /opt/ascendingmonk-deploy/lib/postgres-env.sh

target=$(postgres_target /etc/ascendingmonk/postgres.env)
read -r database role <<< "$target"

directory=/var/backups/ascendingmonk-postgres
lock=/run/lock/ascendingmonk-postgres-backup.lock

exec 9>"$lock"
flock -n 9 || {
    echo "PostgreSQL backup lock unavailable" >&2
    exit 1
}

install -d -m 700 "$directory"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$directory/ascendingmonk-$stamp.dump"
temp=$(mktemp "$directory/.backup.XXXXXXXX")
trap 'rm -f -- "$temp"' EXIT

# Use the database container's matching client over its local socket.
docker exec "$container" pg_dump --no-password --format=custom \
    --username="$role" --dbname="$database" > "$temp"

# Check the archive directory. A separate restore test verifies recovery.
test -s "$temp" || {
    echo "PostgreSQL dump is empty" >&2
    exit 1
}
docker exec -i "$container" pg_restore --list < "$temp" > /dev/null

# Publish atomically without replacing an existing backup.
ln -T -- "$temp" "$final"
echo "Published $final"

# Only expire scheduled dumps after a new backup succeeds.
find "$directory" -maxdepth 1 -type f \
    -regextype posix-extended \
    -regex '.*/ascendingmonk-[0-9]{8}T[0-9]{6}Z[.]dump' \
    -mmin +1440 -delete
