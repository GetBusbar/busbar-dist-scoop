#!/bin/sh
# Lint Scoop manifests in a bucket directory (default: bucket/).
set -u
dir=${1:-bucket}
command -v jq >/dev/null || { echo "FAIL: jq is not installed on this host"; exit 1; }
display_filter='$path | @json | .[1:-1]'
display_dir=$(jq -nr --arg path "$dir" "$display_filter")
if ! [ -d "$dir" ] || ! [ -r "$dir" ] || ! [ -x "$dir" ]; then
  printf '%s: expected a readable, searchable directory\n' "$display_dir" >&2
  exit 1
fi
filter="$(dirname "$0")/lint-manifest.jq"
printf 'lint-manifests: %s, %s/\n' "$(jq --version)" "$display_dir"

# POSIX find propagates a failed invocation of -exec ... {} +. Pass paths
# directly as arguments so even filenames containing newlines stay intact.
case $dir in
  /*|./*|../*) scan=$dir ;;
  *) scan=./$dir ;;
esac
scan=${scan%/}
find -H "${scan:-/}" \( -name '*.[Jj][Ss][Oo][Nn]' -o -type l \) -exec sh -c '
  base=$1
  dir=$2
  filter=$3
  display_filter=$4
  shift 4
  fail=0
  report() {
    display=$(jq -nr --arg path "$f" "$display_filter")
    printf "%s: %s\n" "$display" "$1"
  }
  for path do
    [ "$path" != "${base:-/}" ] || continue
    rel=${path#"$base"/}
    f=${dir%/}/$rel
    case $rel in
      *.json)
        if [ -L "$path" ]; then
          if [ -e "$path" ]; then
            report "symlinked manifest not allowed"
          else
            report "dangling manifest symlink"
          fi
        elif [ "${rel#*/}" != "$rel" ]; then
          report "nested manifest not allowed"
        elif ! [ -f "$path" ] || ! [ -r "$path" ]; then
          report "manifest must be a readable regular file"
        else
          jq -ers --arg file "$f" -f "$filter" -- "$path" 2>/dev/null
          case $? in
            0) continue ;;
            1) ;;
            4|5) report "not valid JSON" ;;
            *) report "jq could not validate manifest" ;;
          esac
        fi
        fail=1 ;;
      *.[Jj][Ss][Oo][Nn])
        report "non-lowercase manifest extension not allowed"
        fail=1 ;;
      *)
        if [ -d "$path" ]; then
          report "symlinked manifest directory not allowed"
          fail=1
        fi ;;
    esac
  done
  exit "$fail"
' sh "$scan" "$dir" "$filter" "$display_filter" {} + || exit 1

for f in "$dir"/*.json "$dir"/.[!.]*.json "$dir"/..?*.json "$dir"/.json; do
  [ ! -f "$f" ] || exit 0
done
printf 'lint-manifests: no manifests in %s/ yet (the release commits bucket/busbar.json)\n' "$display_dir"
