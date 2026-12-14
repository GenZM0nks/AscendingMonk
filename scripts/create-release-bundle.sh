#!/usr/bin/env bash
# Run from the repository root. Only committed release inputs are packaged.
set -euo pipefail

if [[ $# != 2 || ! $1 =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: $0 <full commit SHA> <output directory>" >&2
    exit 1
fi

sha=$1
out=$2
[[ $(git rev-parse --verify "$sha^{commit}") == "$sha" ]] || exit 1

files=(compose.postgres.yaml compose.prod.yaml)
declare -A seen_versions=()
sql=$(git ls-tree -r --name-only "$sha" -- migrations/)
while IFS= read -r path; do
    [[ $path == migrations/*.sql ]] || continue
    if [[ ! $path =~ ^migrations/0*([1-9][0-9]{0,17})_[a-zA-Z0-9_-]+\.sql$ ]]; then
        echo "Unexpected migration path: $path" >&2
        exit 1
    fi

    version=${BASH_REMATCH[1]}

    if [[ -n ${seen_versions[$version]:-} ]]; then
        echo "Duplicate migration version: $version" >&2
        exit 1
    fi

    seen_versions[$version]=1
    files+=("$path")
done <<< "$sql"

if (( ${#files[@]} == 2 )); then
    echo "No SQL migrations found" >&2
    exit 1
fi

mkdir -p -- "$out"
name="ascendingmonk-$sha.tar"
tmp=$(mktemp -d "$out/.bundle.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

git -c core.autocrlf=false archive --format=tar "$sha" -- "${files[@]}" > "$tmp/$name"
tar -tf "$tmp/$name" > "$tmp/list"
printf '%s\n' "${files[@]}" migrations/ | LC_ALL=C sort > "$tmp/expected"
LC_ALL=C sort "$tmp/list" | diff -u "$tmp/expected" -

for path in "${files[@]}"; do
    entry=$(git ls-tree "$sha" -- "$path")
    if [[ $entry != "100644 blob "* ]]; then
        echo "Expected a regular file: $path" >&2
        exit 1
    fi
    tar -xOf "$tmp/$name" "$path" | cmp - <(git cat-file blob "$sha:$path")
done

(cd "$tmp" && sha256sum "$name" > "$name.sha256")
mv -- "$tmp/$name" "$tmp/$name.sha256" "$out/"
echo "Verified and packaged $out/$name"
