#!/bin/sh
set -eu

header_path=${SCRIPT_OUTPUT_FILE_0:?Missing prefix header output path}
git_hash=$(git -C "$SRCROOT" rev-parse --short=7 HEAD 2>/dev/null) || git_hash=""

mkdir -p "$(dirname "$header_path")"
temporary_header=$(mktemp "${header_path}.XXXXXX")
trap 'rm -f "$temporary_header"' EXIT

printf '#define KIRIRIN_GIT_COMMIT_HASH %s\n' "$git_hash" > "$temporary_header"
if [ -f "$header_path" ] && cmp -s "$temporary_header" "$header_path"; then
    exit 0
fi
mv "$temporary_header" "$header_path"
