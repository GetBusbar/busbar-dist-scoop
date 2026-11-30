#!/bin/sh
# Lint every Scoop manifest in a bucket directory (default: bucket/).
set -eu
dir=${1:-bucket}
for f in "$dir"/*.json; do
  [ -e "$f" ] || continue
  jq -e 'has("version") and has("homepage") and has("license") and (.architecture | type == "object")' "$f" >/dev/null
done
