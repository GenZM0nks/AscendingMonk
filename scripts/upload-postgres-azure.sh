#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C

die() {
    echo "PostgreSQL upload: $*" >&2
    exit 1
}

[[ $# == 1 ]] || die "Expected hourly or daily"
case "$1" in
    hourly|daily) tier=$1 ;;
    *) die "Expected hourly or daily" ;;
esac

# Supplied by systemd EnvironmentFile=/etc/ascendingmonk/backup.env
: "${BACKUP_ACCOUNT:?Missing BACKUP_ACCOUNT}"
: "${BACKUP_CONTAINER:?Missing BACKUP_CONTAINER}"

exec 9>/run/lock/ascendingmonk-postgres-upload.lock
flock -w 60 9 || die "Upload lock unavailable"

directory=/var/backups/ascendingmonk-postgres
cd "$directory"
shopt -s nullglob
files=(ascendingmonk-????????T??????Z.dump)
(( ${#files[@]} )) || die "No completed backup"
file=${files[-1]}
[[ -f "$file" && -s "$file" && ! -L "$file" ]] || die "Invalid backup"

# UTC filenames sort chronologically, including across midnight.
[[ $file =~ ^ascendingmonk-([0-9]{8})T([0-9]{6})Z[.]dump$ ]] || die "Invalid filename"
day=${BASH_REMATCH[1]}
clock=${BASH_REMATCH[2]}
folder="${day:0:4}-${day:4:2}-${day:6:2}"
stamp=$(date -u -d "$folder ${clock:0:2}:${clock:2:2}:${clock:4:2}" +%s)
age=$(( $(date -u +%s) - stamp ))
(( age >= 0 && age <= 1800 )) || die "Backup age outside 0-1800 seconds ($age)"

blob="postgresql/$tier/$folder/$file"
scratch=$(mktemp -d "$directory/.upload.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
export AZURE_CONFIG_DIR="$scratch/azure"

az login --identity --output none --only-show-errors
args=(--account-name "$BACKUP_ACCOUNT" --container-name "$BACKUP_CONTAINER"
      --name "$blob" --auth-mode login --only-show-errors)

exists=$(az storage blob exists "${args[@]}" --query exists --output tsv)
case "${exists,,}" in
    false)
        az storage blob upload "${args[@]}" --file "$file" \
            --overwrite false --if-none-match '*' --output none
        ;;
    true) echo "Checking existing blob before accepting retry" ;;
    *) die "Unexpected existence check result" ;;
esac

# Verify actual remote bytes, including on retries.
az storage blob download "${args[@]}" --file "$scratch/check.dump" --output none
cmp -s -- "$file" "$scratch/check.dump" || die "Downloaded backup differs: $blob"
echo "Verified Azure backup: $blob"
