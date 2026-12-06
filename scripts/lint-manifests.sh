#!/bin/sh
# Lint Scoop manifests in a bucket directory (default: bucket/).
# Pass --release to check production package bindings (busbar-lite and
# busbar-migrate bindings are always checked) and matching engine versions.
# Pass --require-manifests (or REQUIRE_MANIFESTS=1) to fail if no manifests exist.
set -u
release=0
require_manifests=${REQUIRE_MANIFESTS:-0}
case $require_manifests in
  0|1) ;;
  *) echo "FAIL: REQUIRE_MANIFESTS must be 0 or 1" >&2; exit 1 ;;
esac
while [ "$#" -gt 0 ]; do
  case $1 in
    --require-manifests) require_manifests=1; shift ;;
    --release) release=1; shift ;;
    --) shift; break ;;
    -*) printf 'FAIL: unknown option: %s\n' "$1" >&2; exit 1 ;;
    *) break ;;
  esac
done
if [ "$#" -gt 1 ]; then
  echo "FAIL: expected at most one bucket directory argument" >&2
  exit 1
fi
if [ "$#" -eq 0 ]; then
  dir=bucket
elif [ -z "$1" ]; then
  echo "FAIL: bucket directory argument must not be empty" >&2
  exit 1
else
  dir=$1
fi
origin=$(pwd -P) || exit 1
resolve_tool() {
  tool=$(command -v "$1") || return 1
  case $tool in
    /*) printf '%s\n' "$tool" ;;
    *) printf '%s/%s\n' "$origin" "$tool" ;;
  esac
}
jq_failed() { echo "FAIL: jq could not execute manifest lint setup" >&2; exit 1; }
jq_bin=$(resolve_tool jq) || jq_failed
jq_version=$("$jq_bin" --version) || jq_failed
awk_bin=$(resolve_tool awk) &&
wc_bin=$(resolve_tool wc) &&
tr_bin=$(resolve_tool tr) || { echo "FAIL: awk, wc, and tr are required to lint manifests" >&2; exit 1; }
if ! printf '%s\n' "$jq_version" | LC_ALL=C "$awk_bin" -F '[-.]' '
  /^jq-[0-9]+\.[0-9]+([.-]|$)/ && ($2 > 1 || ($2 == 1 && $3 >= 7)) { supported = 1 }
  END { exit !supported }
'; then
  printf 'FAIL: jq 1.7 or newer is required (found %s)\n' "$jq_version" >&2
  exit 1
fi
if ! iconv_bin=$(resolve_tool iconv); then
  echo "FAIL: iconv is required to validate manifest UTF-8" >&2
  exit 1
fi
if ! perl_bin=$(resolve_tool perl); then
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
display_dir=$("$jq_bin" -nr --arg path "$dir" "$display_filter") || jq_failed
scripts_dir=$(dirname "$0") || exit 1
case $scripts_dir in
  /*) ;;
  *) scripts_dir="$origin/$scripts_dir" ;;
esac
snapshot_dir=
child=
cancelled=0
trap 'if [ -n "$snapshot_dir" ]; then rm -rf "$snapshot_dir"; fi' 0
cancel_validation() {
  cancelled=1
  if [ -n "$child" ]; then
    trap '' HUP INT TERM
    # Signal the PID first in case the child is still setting up its group.
    kill -TERM "$child" 2>/dev/null || true
    kill -TERM "-$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
    exit 1
  fi
}
trap cancel_validation HUP INT TERM
snapshot_dir=$(mktemp -d "${TMPDIR:-/tmp}/lint-manifests.XXXXXX") || exit 1
if [ "$cancelled" -ne 0 ]; then
  exit 1
fi
case $snapshot_dir in
  /*) ;;
  *) snapshot_dir="$origin/$snapshot_dir" ;;
esac
printf 'lint-manifests: %s, %s/\n' "$jq_version" "$display_dir"

# Pin the bucket before enumeration. The validation shell and its snapshot
# reader inherit this directory as their cwd even if the original path moves.
"$perl_bin" -e '
  use strict;
  use warnings;
  use Fcntl qw(O_RDONLY O_NONBLOCK O_NOFOLLOW);
  use POSIX qw(setsid);

  defined(setsid()) or die "FAIL: could not isolate manifest validation: $!\n";
  my ($dir, $display_dir, @command) = @ARGV;
  my $directory_flag = eval { Fcntl::O_DIRECTORY() } // 0;
  my $bucket;
  if (!sysopen($bucket, $dir, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | $directory_flag)
      || !-d $bucket || !chdir($bucket)) {
    my $reason = -l $dir ? "symlinked bucket root not allowed" : "expected a readable, searchable directory";
    print STDERR "$display_dir: $reason\n";
    exit 1;
  }
  exec @command or die "FAIL: could not start manifest validation: $!\n";
' -- "$dir" "$display_dir" /bin/sh -c '
  set -u
  dir=$1
  display_dir=$2
  filter=$3
  strict_filter=$4
  display_filter=$5
  max_bytes=$6
  snap=$7
  snapshot_program=$8
  json_tokens_program=$9
  shift 9
  require_manifests=$1
  jq_bin=$2
  awk_bin=$3
  perl_bin=$4
  iconv_bin=$5
  wc_bin=$6
  tr_bin=$7
  release=$8
  busbar_version=
  lite_version=
  lite_file=
  digests=
  fail=0
  found=
  has_busbar=0

  # Enumerate existing entries once so collision checks and validation inspect
  # the same set and a manifest removed after enumeration fails loudly.
  set --
  for candidate in ./* ./.[!.]* ./..?*; do
    [ -e "$candidate" ] || [ -L "$candidate" ] || continue
    set -- "$@" "$candidate"
  done
  names=$(
    for path do
      case $path in
        (*.[Jj][Ss][Oo][Nn])
          "$jq_bin" -nr --arg path "${path#./}" "($display_filter) | ascii_downcase" || exit 1 ;;
      esac
    done
  ) || { echo "FAIL: jq could not format manifest names" >&2; exit 1; }
  if ! printf "%s\n" "$names" | DISPLAY_DIR="$display_dir" "$awk_bin" "
    seen[\$0]++ { print ENVIRON[\"DISPLAY_DIR\"] \": case-colliding manifest names: \" \$0; failed = 1 }
    END { exit failed }
  " >&2; then
    exit 1
  fi
  report() {
    display=$("$jq_bin" -nr --arg path "$f" "$display_filter") ||
      { echo "FAIL: jq could not format manifest path" >&2; exit 1; }
    printf "%s: %s\n" "$display" "$1"
  }
  snapshot() {
    "$perl_bin" -e "$snapshot_program" -- "$path" "$((max_bytes + 1))" > "$snap"
    case $? in
      0) return 0 ;;
      2) report "manifest must be a readable regular file" ;;
      *) report "could not snapshot manifest" ;;
    esac
    return 1
  }
  strict_json() {
    "$jq_bin" -n --stream -f "$strict_filter" -- "$snap" >/dev/null 2>&1
    case $? in
      0)
        if "$perl_bin" -0777 -ne "$json_tokens_program" < "$snap"; then return 0; fi
        report "not valid JSON" ;;
      4|5) report "not valid JSON" ;;
      10) report "not valid JSON: duplicate object key" ;;
      11) report "not valid JSON: non-finite number" ;;
      *) report "jq could not validate manifest" ;;
    esac
    return 1
  }
  for path do
    rel=${path#./}
    f=${dir%/}/$rel
    case $rel in
      *.json)
        if [ -L "$path" ]; then
          if [ -e "$path" ]; then
            report "symlinked manifest not allowed"
          else
            report "dangling manifest symlink"
          fi
        elif case $rel in [!a-z0-9]*|*[!a-z0-9._-]*) true ;; *) false ;; esac; then
          report "manifest filename must match [a-z0-9][a-z0-9._-]*.json"
        elif case ${rel%.json} in *.) true ;; *) false ;; esac; then
          report "manifest filename stem must not end in a period"
        elif case ${rel%%.*} in con|prn|aux|nul|com[1-9]|lpt[1-9]) true ;; *) false ;; esac; then
          report "reserved Windows device name in manifest filename"
        elif ! snapshot; then
          : # snapshot already reported the failure
        elif ! bytes=$("$wc_bin" -c < "$snap"); then
          report "could not measure manifest size"
        elif [ "$bytes" -gt "$max_bytes" ]; then
          report "manifest exceeds maximum size of $max_bytes bytes"
        elif [ "$("$tr_bin" -d "\000" < "$snap" | "$wc_bin" -c)" != "$bytes" ]; then
          report "manifest contains NUL byte"
        elif ! "$iconv_bin" -f UTF-8 -t UTF-8 < "$snap" >/dev/null 2>&1; then
          report "manifest contains invalid UTF-8"
        elif ! strict_json; then
          : # strict_json already reported the failure
        else
          "$jq_bin" -ers --arg file "$f" --arg release "$release" -f "$filter" -- "$snap" 2>/dev/null
          case $? in
            0)
              case $rel in
                busbar.json|busbar-lite.json|busbar-migrate.json)
                  if [ "$release" = 1 ]; then
                    current=$("$jq_bin" -er .version "$snap") || exit 1
                    digest=$("$jq_bin" -er ".architecture[\"64bit\"].hash" "$snap") || exit 1
                    case $rel in
                      busbar.json) busbar_version=$current ;;
                      busbar-lite.json) lite_version=$current; lite_file=$f ;;
                    esac
                    case " $digests " in
                      *" $digest "*) report "duplicate Busbar package checksum"; fail=1 ;;
                    esac
                    digests="$digests $digest"
                  fi ;;
              esac
              found=1
              [ "$rel" = "busbar.json" ] && has_busbar=1
              continue ;;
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
        if [ -L "$path" ]; then
          if [ -d "$path" ]; then
            report "symlinked manifest directory not allowed"
          else
            report "symlinked bucket entry not allowed"
          fi
        elif [ -d "$path" ]; then
          report "nested manifests not allowed (unexpected subdirectory)"
        elif [ "$rel" = .gitkeep ] && [ -f "$path" ]; then
          continue
        else
          report "unexpected bucket entry; expected a regular .json manifest or .gitkeep"
        fi
        fail=1 ;;
    esac
  done
  if [ "$release" = 1 ] && [ -n "$busbar_version" ] && [ -n "$lite_version" ] && [ "$lite_version" != "$busbar_version" ]; then
    f=$lite_file
    report "Busbar package versions must match"
    fail=1
  fi
  [ "$fail" = 0 ] || exit 1
  if [ -n "$found" ]; then
    if [ "$has_busbar" = 0 ]; then
      printf "%s: populated bucket must contain busbar.json\n" "$display_dir" >&2
      exit 1
    fi
    exit 0
  fi
  if [ "$require_manifests" = 1 ]; then
    printf "%s: no manifests found in %s/\n" "$display_dir" "$display_dir" >&2
    exit 1
  fi
  printf "lint-manifests: no manifests in %s/ yet (the release commits bucket/busbar.json)\n" "$display_dir"
' sh "$dir" "$display_dir" "$scripts_dir/lint-manifest.jq" "$scripts_dir/check-strict-json.jq" \
  "$display_filter" "$max_bytes" "$snapshot_dir/manifest.json" "$snapshot_program" \
  "$json_tokens_program" "$require_manifests" "$jq_bin" "$awk_bin" "$perl_bin" "$iconv_bin" "$wc_bin" "$tr_bin" "$release" &
child=$!
[ "$cancelled" = 0 ] || cancel_validation
wait "$child"
