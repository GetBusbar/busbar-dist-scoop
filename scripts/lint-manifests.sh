#!/bin/sh
# Lint Scoop manifests in a bucket directory (default: bucket/).
set -u
dir=${1:-bucket}
if ! [ -d "$dir" ] || ! [ -r "$dir" ] || ! [ -x "$dir" ]; then
  printf '%s: expected a readable, searchable directory\n' "$dir" >&2
  exit 1
fi
command -v jq >/dev/null || { echo "FAIL: jq is not installed on this host"; exit 1; }
filter="$(dirname "$0")/lint-manifest.jq"
echo "lint-manifests: $(jq --version), $dir/"

# POSIX find propagates a failed invocation of -exec ... {} +. Pass paths
# directly as arguments so even filenames containing newlines stay intact.
case $dir in
  /*|./*|../*) scan=$dir ;;
  *) scan=./$dir ;;
esac
scan=${scan%/}
find -H "${scan:-/}" \( -name '*.json' -o -type l \) -exec sh -c '
  base=$1
  dir=$2
  filter=$3
  shift 3
  fail=0
  for path do
    [ "$path" != "${base:-/}" ] || continue
    rel=${path#"$base"/}
    f=${dir%/}/$rel
    case $rel in
      *.json)
        if [ -L "$path" ] && [ ! -e "$path" ]; then
          printf "%s: dangling manifest symlink\n" "$f"
        elif [ "${rel#*/}" != "$rel" ]; then
          printf "%s: nested manifest not allowed\n" "$f"
        elif ! [ -f "$path" ] || ! [ -r "$path" ]; then
          printf "%s: manifest must be a readable regular file\n" "$f"
        else
          jq -ers --arg file "$f" -f "$filter" -- "$path" 2>/dev/null
          case $? in
            0) continue ;;
            1) ;;
            4|5) printf "%s: not valid JSON\n" "$f" ;;
            *) printf "%s: jq could not validate manifest\n" "$f" ;;
          esac
        fi
        fail=1 ;;
      *)
        if [ -d "$path" ]; then
          printf "%s: symlinked manifest directory not allowed\n" "$f"
          fail=1
        fi ;;
    esac
  done
  exit "$fail"
' sh "$scan" "$dir" "$filter" {} + || exit 1

for f in "$dir"/*.json "$dir"/.[!.]*.json "$dir"/..?*.json "$dir"/.json; do
  [ ! -f "$f" ] || exit 0
done
echo "lint-manifests: no manifests in $dir/ yet (the release commits bucket/busbar.json)"
