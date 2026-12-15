#!/usr/bin/env bash
set -euo pipefail

sdk=node_modules/libaribhtml5
if [ -f "$sdk/dist/sdk/libaribhtml5.mjs" ] && [ -f "$sdk/dist/types/index.d.ts" ]; then
  exit 0
fi

# TypeScript skips declaration output for imports inside node_modules.
# Build next to it so the SDK uses the tools installed by our npm ci.
build_dir=$(mktemp -d ./.libaribhtml5.XXXXXXXX)
trap 'rm -rf "$build_dir"' EXIT
cp -R "$sdk/." "$build_dir/"
npm --offline --prefix "$build_dir" run build:sdk
mkdir -p "$sdk/dist"
cp -R "$build_dir/dist/." "$sdk/dist/"
