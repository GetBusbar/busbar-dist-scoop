#!/bin/sh
# Lint Scoop manifests in a bucket directory (default: bucket/).
# Pass --require-manifests (or REQUIRE_MANIFESTS=1) to fail if no manifests exist.
set -u
require_manifests=${REQUIRE_MANIFESTS:-0}
case $require_manifests in
  0|1) ;;
  *) echo "FAIL: REQUIRE_MANIFESTS must be 0 or 1" >&2; exit 1 ;;
esac
while [ "$#" -gt 0 ]; do
  case $1 in
    --require-manifests) require_manifests=1; shift ;;
    --) shift; break ;;
    -*) printf 'FAIL: unknown option: %s\n' "$1" >&2; exit 1 ;;
    *) break ;;
  esac
done
if [ "$#" -gt 1 ]; then
  echo "FAIL: expected at most one bucket directory argument" >&2
  exit 1
fi
dir=${1:-bucket}
jq_failed() { echo "FAIL: jq could not execute manifest lint setup" >&2; exit 1; }
jq_version=$(jq --version) || jq_failed
if ! printf '%s\n' "$jq_version" | LC_ALL=C awk -F '[-.]' '
  /^jq-[0-9]+\.[0-9]+([.-]|$)/ && ($2 > 1 || ($2 == 1 && $3 >= 7)) { supported = 1 }
  END { exit !supported }
'; then
  printf 'FAIL: jq 1.7 or newer is required (found %s)\n' "$jq_version" >&2
  exit 1
fi
if ! command -v iconv >/dev/null 2>&1; then
  echo "FAIL: iconv is required to validate manifest UTF-8" >&2
  exit 1
fi
if ! command -v perl >/dev/null 2>&1; then
  echo "FAIL: perl is required to snapshot manifests safely" >&2
  exit 1
fi
max_bytes=1048576
snapshot_program='
  use strict;
  use warnings;
  use Fcntl qw(O_RDONLY O_NONBLOCK O_NOFOLLOW);
  use Errno qw(EINTR);

  my ($path, $remaining) = @ARGV;
  sysopen(my $input, $path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) or exit 2;
  -f $input or exit 2;
  binmode STDOUT or exit 1;
  while ($remaining > 0) {
    my $size = sysread($input, my $chunk, $remaining < 65536 ? $remaining : 65536);
    if (!defined $size) {
      next if $! == EINTR;
      exit 1;
    }
    last if $size == 0;
    print STDOUT $chunk or exit 1;
    $remaining -= $size;
  }
  close STDOUT or exit 1;
'
# jq also accepts non-JSON number spellings. Check the original tokens,
# keeping quoted text intact. The manifest parser checks their structure.
json_tokens_program='
  while (/\G(?:
    [\x20\t\r\n{}\[\]:,]++ |
    "(?:[^"\\\x00-\x1f]++|\\(?:["\\\/bfnrt]|u[0-9a-fA-F]{4}))*+" |
    (?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)
      (?=[\x20\t\r\n{}\[\]:,]|\z)
  )/gcx) {}
  exit(/\G\z/gc ? 0 : 1);
'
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
display_dir=$(jq -nr --arg path "$dir" "$display_filter") || jq_failed
if [ -L "$dir" ]; then
  printf '%s: symlinked bucket root not allowed\n' "$display_dir" >&2
  exit 1
fi
if ! [ -d "$dir" ] || ! [ -r "$dir" ] || ! [ -x "$dir" ]; then
  printf '%s: expected a readable, searchable directory\n' "$display_dir" >&2
  exit 1
fi
scripts_dir=$(dirname "$0")
filter="$scripts_dir/lint-manifest.jq"
strict_filter="$scripts_dir/check-strict-json.jq"
printf 'lint-manifests: %s, %s/\n' "$jq_version" "$display_dir"

# Check collisions across the entire bucket, including across find batches.
# Encode each name so newlines in filenames cannot split collision records.
names=$(
  for path in "${dir%/}"/* "${dir%/}"/.[!.]* "${dir%/}"/..?*; do
    case $path in
      (*.[Jj][Ss][Oo][Nn])
        jq -nr --arg path "${path##*/}" "($display_filter) | ascii_downcase" || exit 1 ;;
    esac
  done
) || jq_failed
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
snapshot_dir=$(mktemp -d) || exit 1
trap 'rm -rf "$snapshot_dir"' 0
trap 'exit 1' HUP INT TERM
# Keep diagnostics on the original stdout and capture one marker per
# successful batch containing a manifest.
exec 3>&1
manifests=$(find -P "${scan:-/}" \( -name '*.[Jj][Ss][Oo][Nn]' -o -type l \) -exec sh -c '
  base=$1
  dir=$2
  filter=$3
  display_filter=$4
  max_bytes=$5
  snap=$6
  snapshot_program=$7
  strict_filter=$8
  json_tokens_program=$9
  shift 9
  fail=0
  found=
  report() {
    display=$(jq -nr --arg path "$f" "$display_filter") ||
      { echo "FAIL: jq could not format manifest path" >&2; exit 1; }
    printf "%s: %s\n" "$display" "$1" >&3
  }
  snapshot() {
    perl -e "$snapshot_program" -- "$path" "$((max_bytes + 1))" > "$snap"
    case $? in
      0) return 0 ;;
      2) report "manifest must be a readable regular file" ;;
      *) report "could not snapshot manifest" ;;
    esac
    return 1
  }
  strict_json() {
    jq -n --stream -f "$strict_filter" -- "$snap" >/dev/null 2>&1
    case $? in
      0)
        if perl -0777 -ne "$json_tokens_program" < "$snap"; then return 0; fi
        report "not valid JSON" ;;
      4|5) report "not valid JSON" ;;
      10) report "not valid JSON: duplicate object key" ;;
      11) report "not valid JSON: non-finite number" ;;
      *) report "jq could not validate manifest" ;;
    esac
    return 1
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
        elif case ${rel%.json} in *.) true ;; *) false ;; esac; then
          report "manifest filename stem must not end in a period"
        elif case ${rel%%.*} in con|prn|aux|nul|com[1-9]|lpt[1-9]) true ;; *) false ;; esac; then
          report "reserved Windows device name in manifest filename"
        elif ! snapshot; then
          : # snapshot already reported the failure
        elif ! bytes=$(wc -c < "$snap"); then
          report "could not measure manifest size"
        elif [ "$bytes" -gt "$max_bytes" ]; then
          report "manifest exceeds maximum size of $max_bytes bytes"
        elif [ "$(tr -d "\000" < "$snap" | wc -c)" != "$bytes" ]; then
          report "manifest contains NUL byte"
        elif ! iconv -f UTF-8 -t UTF-8 < "$snap" >/dev/null 2>&1; then
          report "manifest contains invalid UTF-8"
        elif ! strict_json; then
          : # strict_json already reported the failure
        else
          jq -ers --arg file "$f" -f "$filter" -- "$snap" >&3 2>/dev/null
          case $? in
            0) found=1; continue ;;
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
  printf "%s" "$found"
  exit "$fail"
' sh "$scan" "$dir" "$filter" "$display_filter" "$max_bytes" "$snapshot_dir/manifest.json" "$snapshot_program" \
  "$strict_filter" "$json_tokens_program" {} +) || exit 1
exec 3>&-

[ -z "$manifests" ] || exit 0
if [ "$require_manifests" = 1 ]; then
  printf '%s: no manifests found in %s/\n' "$display_dir" "$display_dir" >&2
  exit 1
fi
printf 'lint-manifests: no manifests in %s/ yet (the release commits bucket/busbar.json)\n' "$display_dir"
