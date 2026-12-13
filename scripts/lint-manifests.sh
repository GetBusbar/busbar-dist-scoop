#!/bin/sh
# Lint Scoop manifests in a bucket directory (default: bucket/).
set -u
dir=${1:-bucket}
command -v jq >/dev/null || { echo "FAIL: jq is not installed on this host"; exit 1; }
display_filter='$path | @json | .[1:-1] | gsub("(?<control>[\u0080-\u009f\u2028\u2029])";
  if .control == "\u2028" then "\\u2028"
  elif .control == "\u2029" then "\\u2029"
  else (.control | explode[0] - 128) as $offset |
    "\\u00\("89"[($offset / 16 | floor):][:1])\("0123456789abcdef"[($offset % 16):][:1])"
  end)'
export LC_ALL=C
while :; do
  case $dir in
    /) break ;;
    */) dir=${dir%/} ;;
    */.) dir=${dir%/.}; dir=${dir:-/} ;;
    *) break ;;
  esac
done
display_dir=$(jq -nr --arg path "$dir" "$display_filter")
if [ -L "$dir" ]; then
  printf '%s: symlinked bucket root not allowed\n' "$display_dir" >&2
  exit 1
fi
if ! [ -d "$dir" ] || ! [ -r "$dir" ] || ! [ -x "$dir" ]; then
  printf '%s: expected a readable, searchable directory\n' "$display_dir" >&2
  exit 1
fi
filter="$(dirname "$0")/lint-manifest.jq"
printf 'lint-manifests: %s, %s/\n' "$(jq --version)" "$display_dir"

# Check collisions across the entire bucket, including across find batches.
# Encode each name so newlines in filenames cannot split collision records.
names=$(
  for path in "${dir%/}"/* "${dir%/}"/.[!.]* "${dir%/}"/..?*; do
    case $path in
      (*.[Jj][Ss][Oo][Nn])
        jq -nr --arg path "${path##*/}" "($display_filter) | ascii_downcase" || exit 1 ;;
    esac
  done
) || exit 1
if ! printf '%s\n' "$names" | DISPLAY_DIR="$display_dir" awk '
  seen[$0]++ { print ENVIRON["DISPLAY_DIR"] ": case-colliding manifest names: " $0; failed = 1 }
  END { exit failed }
' >&2; then
  exit 1
fi

# POSIX find propagates a failed invocation of -exec ... {} +. Pass paths
# directly as arguments so even filenames containing newlines stay intact.
case $dir in
  /*|./*|../*) scan=$dir ;;
  *) scan=./$dir ;;
esac
scan=${scan%/}
find -P "${scan:-/}" \( -name '*.[Jj][Ss][Oo][Nn]' -o -type l \) -exec sh -c '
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
        elif case $rel in [!a-z0-9]*|*[!a-z0-9._-]*) true ;; *) false ;; esac; then
          report "manifest filename must match [a-z0-9][a-z0-9._-]*.json"
        elif case ${rel%%.*} in con|prn|aux|nul|com[1-9]|lpt[1-9]) true ;; *) false ;; esac; then
          report "reserved Windows device name in manifest filename"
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
