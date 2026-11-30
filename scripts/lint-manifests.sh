#!/bin/sh
# Lint every Scoop manifest in a bucket directory (default: bucket/). A manifest must be valid JSON with
# version, homepage and license, and must say where to download and how to verify: url and hash either at
# the top level or under every architecture entry (Scoop accepts both forms). Each failure names the file.
set -u
dir=${1:-bucket}
command -v jq >/dev/null || { echo "FAIL: jq is not installed on this host"; exit 1; }
echo "lint-manifests: $(jq --version), $dir/"
fail=0
found=0
for f in "$dir"/*.json; do
  [ -e "$f" ] || continue
  found=$((found + 1))
  if ! jq empty "$f" >/dev/null 2>&1; then
    echo "FAIL: $f: not valid JSON: $(jq empty "$f" 2>&1 | head -n 1)"
    fail=1
    continue
  fi
  problems=$(jq -r '
    def need($o; $k; $where): if ($o | has($k)) and ($o[$k] != null) and ($o[$k] != "") then empty else "missing \($k)\($where)" end;
    need(.; "version"; ""), need(.; "homepage"; ""), need(.; "license"; ""),
    if has("architecture") then
      if (.architecture | type) == "object" and (.architecture | length) > 0 then
        (.architecture | to_entries[] | .key as $a | (need(.value; "url"; " under architecture.\($a)"), need(.value; "hash"; " under architecture.\($a)")))
      else "architecture must be a non-empty object" end
    else need(.; "url"; " (top level, no architecture block)"), need(.; "hash"; " (top level, no architecture block)") end
  ' "$f")
  if [ -n "$problems" ]; then
    printf '%s\n' "$problems" | while IFS= read -r p; do echo "FAIL: $f: $p"; done
    fail=1
  else
    echo "ok: $f"
  fi
done
[ "$found" -gt 0 ] || echo "lint-manifests: no manifests in $dir/ yet (the release commits bucket/busbar.json)"
exit "$fail"
