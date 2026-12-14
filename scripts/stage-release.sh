#!/usr/bin/env bash
# Run on the deployment runner after verification. Never install or extract as monkdeploy.
set -euo pipefail

if [[ $# != 2 || ! $1 =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: $0 <full commit SHA> <verified bundle directory>" >&2
    exit 1
fi

sha=$1
name="ascendingmonk-$sha.tar"
bundle="$2/$name"
digest=$(sha256sum < "$bundle")
digest=${digest%% *}
if [[ $(cat "$bundle.sha256") != "$digest  $name" ]]; then
    echo "Release checksum mismatch" >&2
    exit 1
fi

umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
printf '%s\n' "${AZURE_SSH_PRIVATE_KEY:?}" > "$tmp/key"
unset AZURE_SSH_PRIVATE_KEY
printf '%s %s\n' "${AZURE_SSH_HOST:?}" "${AZURE_SSH_HOST_KEY:?}" > "$tmp/known_hosts"

# Only validated hexadecimal arguments enter the remote command.
receiver=$(cat <<'REMOTE'
set -euo pipefail
umask 077
dir="$HOME/ascendingmonk-incoming"
mkdir -p "$dir"
cd "$dir"
target="ascendingmonk-$1.tar"
part=$(mktemp .incoming.XXXXXXXX)
trap 'rm -f -- "$part"' EXIT
cat > "$part"
printf '%s  %s\n' "$2" "$part" | sha256sum --check --status
if ! ln -T -- "$part" "$target" 2>/dev/null; then
    [[ -f "$target" && ! -L "$target" ]] && cmp -s "$part" "$target" || {
        echo "Cannot stage release or existing archive differs" >&2
        exit 1
    }
fi
echo "Staged $target"
REMOTE
)

ssh -T -i "$tmp/key" -o BatchMode=yes -o IdentitiesOnly=yes \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$tmp/known_hosts" \
    "monkdeploy@$AZURE_SSH_HOST" \
    "set -- $sha $digest
$receiver" < "$bundle"
