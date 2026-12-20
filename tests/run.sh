#!/bin/sh
# Self-test of scripts/lint-manifests.sh against tests/fixtures: each case must pass or fail as named, and a
# failure must name the manifest and the reason. Runs in CI even while bucket/ holds no manifest yet.
set -u
unset CI_COMMIT_BRANCH CI_COMMIT_TAG
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
if [ "${1:-}" = --print-root ]; then
  printf '%s\n' "$root"
  exit 0
fi
lint="$root/scripts/lint-manifests.sh"
fx="$root/tests/fixtures"
fail=0

# A relative invocation can make cd print a second copy of the root via CDPATH.
if out=$(CDPATH= cd -- "$root" && CDPATH=. sh tests/run.sh --print-root) &&
  [ "$out" = "$root" ]; then
  echo "ok: root discovery with inherited CDPATH"
else
  echo "FAIL: root discovery with inherited CDPATH returned: $out"
  fail=1
fi

display_path() {
  jq -nr --arg path "$1" '$path | @json | .[1:-1] | gsub("(?<control>[\u0080-\u009f\u2028\u2029])";
    if .control == "\u2028" then "\\u2028"
    elif .control == "\u2029" then "\\u2029"
    else (.control | explode[0] - 128) as $offset |
      "\\u00\("89"[($offset / 16 | floor):][:1])\("0123456789abcdef"[($offset % 16):][:1])"
    end)'
}

expect_pass() {
  base=${2:-$fx}
  expected_path=$(display_path "$base/$1/busbar.json") || exit 1
  if out=$(sh "$lint" "$base/$1" 2>&1) &&
    printf '%s\n' "$out" | grep -Fxq "ok: $expected_path"; then
    echo "ok: $1 passes"
  else
    echo "FAIL: $1 must lint its manifest: $out"
    fail=1
  fi
}

expect_fail() {
  base=${3:-$fx}
  expected_path=$(display_path "$base/$1/busbar.json") || exit 1
  if out=$(sh "$lint" "$base/$1" 2>&1); then
    echo "FAIL: $1 must be refused"
    fail=1
  elif printf '%s\n' "$out" |
    PREFIX="$expected_path: $2" awk 'index($0, ENVIRON["PREFIX"]) == 1 { found=1 } END { exit !found }'; then
    echo "ok: $1 refused ($2)"
  else
    echo "FAIL: $1 refused without the expected file diagnostic ($2): $out"
    fail=1
  fi
}

# Positive cases
expect_pass toplevel          # url and hash at the top level: Scoop needs no architecture block
expect_pass arch              # url and hash per architecture
expect_pass release-full      # full release manifest shape with checkver and autoupdate
expect_pass bin-alias-extract # prerelease semver, license object, [target, alias] bin pair, safe extract_dir

# Negative cases: JSON, required metadata, semver
expect_fail bad-json "not valid JSON"
expect_fail no-version "missing version"
expect_fail bad-semver "version must be valid semver:"
expect_fail no-description "missing description"
expect_fail no-license "missing license"

# Negative cases: URL scheme and hash format
expect_fail arch-no-url "missing url under architecture.64bit"
expect_fail no-hash "missing hash"
expect_fail http-homepage "homepage must be an https:// URL"
expect_fail http-url "url (top level, no architecture block) must be an https:// URL"
expect_fail http-autoupdate 'autoupdate.hash.url must be an https:// URL ending in /SHA256SUMS after expansion'
expect_fail bad-hash-short "hash (top level, no architecture block) must be a 64-char lowercase hex sha256"
expect_fail bad-hash-upper "hash (top level, no architecture block) must be a 64-char lowercase hex sha256"

# Negative cases: bin presence, path traversal, unexpected executables, extract_dir traversal
expect_fail no-bin "missing bin"
expect_fail empty-bin "bin must be non-empty"
expect_fail bin-traversal "unsafe path in bin"
expect_fail bin-drive-path "unsafe path in bin"
expect_fail bin-script-ext "unexpected executable in bin"
expect_fail bin-system-exe "disallowed system executable in bin"
expect_fail bin-tuple-args "bin tuple must be [target, alias] strings without extra arguments"
expect_fail extract-dir-traversal "unsafe path in extract_dir"
expect_fail extract-dir-abs "unsafe path in extract_dir"

# An empty bucket passes, but says so instead of passing silently.
out=$(REQUIRE_MANIFESTS=0 sh "$lint" "$fx/empty" 2>&1) && case $out in *"no manifests"*) echo "ok: empty bucket announced" ;; *) echo "FAIL: empty bucket passed silently"; fail=1 ;; esac || { echo "FAIL: empty bucket refused: $out"; fail=1; }

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM

# Generate single-purpose manifest fixtures from the checked-in release shapes.
fixture() {
  mkdir -p "$work/$1" &&
    jq "$3" "$fx/$2/busbar.json" > "$work/$1/busbar.json" || exit 1
}
reject() {
  fixture "$1" "$2" "$3"
  expect_fail "$1" "$4" "$work"
}
accept() {
  fixture "$1" "$2" "$3"
  expect_pass "$1" "$work"
}
# Validate a generic (non-busbar.json) manifest alongside busbar.json in a bucket.
accept_generic() {
  mkdir -p "$work/$1" &&
    cp "$fx/release-full/busbar.json" "$work/$1/busbar.json" &&
    jq "$3" "$fx/$2/busbar.json" > "$work/$1/pkg.json" || exit 1
  expect_pass "$1" "$work"
}
# Refuse a generic manifest alongside busbar.json. Optional $5 must not be reported.
reject_generic() {
  mkdir -p "$work/$1" &&
    cp "$fx/release-full/busbar.json" "$work/$1/busbar.json" &&
    jq "$3" "$fx/$2/busbar.json" > "$work/$1/pkg.json" || exit 1
  generic_path=$(display_path "$work/$1/pkg.json") || exit 1
  if out=$(sh "$lint" "$work/$1" 2>&1); then
    echo "FAIL: $1 must be refused"
    fail=1
  elif ! printf '%s\n' "$out" |
    PREFIX="$generic_path: $4" awk 'index($0, ENVIRON["PREFIX"]) == 1 { found=1 } END { exit !found }'; then
    echo "FAIL: $1 refused without the expected file diagnostic ($4): $out"
    fail=1
  elif [ -n "${5:-}" ] && printf '%s\n' "$out" | grep -Fq -- "$5"; then
    echo "FAIL: $1 must not report ($5): $out"
    fail=1
  else
    echo "ok: $1 refused ($4)"
  fi
}

# The app, separators, sanitized URL and .download take 63 characters.
cache_url='.url = "https://getbusbar.com/busbar.zip?x=1#/payload.zip"'
accept max-cache-filename toplevel "$cache_url"' | .version = "1.6.0+" + ("a" * 186)'
reject oversized-cache-filename toplevel "$cache_url"' | .version = "1.6.0+" + ("a" * 187)' "Scoop temporary cache filename exceeds 255 characters"
# The fresh cache name uses 32 UTF-16 units before counting the percent signs.
# The legacy key collapses the supplementary character and percent signs to one underscore.
fresh_cache_url='.url = "https://getbusbar.com/busbar.exe?x=.\ud83d\ude00" + '
accept max-fresh-cache-filename toplevel "$fresh_cache_url"'("%" * 223)'
reject oversized-fresh-cache-filename toplevel "$fresh_cache_url"'("%" * 224)' "Scoop fresh temporary cache filename exceeds 255 characters"
reject cache-extension-query toplevel '.url = "https://getbusbar.com/busbar.zip?source=cdn"' "invalid Windows Scoop cache filename extension"
for bracket in '[' ']' '[stable]'; do
  reject cache-extension-brackets toplevel \
    ".url = \"https://getbusbar.com/busbar.exe?etag=.$bracket\"" \
    "invalid Windows Scoop cache filename extension"
done
reject windows-invalid-url-path toplevel '.url = "https://getbusbar.com/dl/a|b/busbar.zip"' "url (top level, no architecture block) must be an https:// URL"
reject zero-hash toplevel '.hash = "0" * 64' "hash (top level, no architecture block) must be a 64-char lowercase hex sha256"
reject wheel-bin-mismatch toplevel '.url = "https://getbusbar.com/busbar.whl"' "bin target does not match a download destination filename"
reject system-bin-alias toplevel '.bin = [["busbar.exe", "sh"]]' "disallowed system executable in bin alias"
reject system-bin-alias-extension toplevel '.bin = [["busbar.exe", "PowerShell.EXE"]]' "disallowed system executable in bin alias"
accept plain-download-bin toplevel '.url = "https://getbusbar.com/build.exe#/BUSBAR.EXE" | .bin = [["busbar.exe", "busbar"]]'
reject plain-download-bin-mismatch toplevel '.url = "https://getbusbar.com/busbar-windows.exe" | .bin = "busbar.exe"' "bin target does not match a download destination filename"
reject archive-suffix-exe-bin-mismatch toplevel '.url = "https://getbusbar.com/busbar.tar.exe" | .bin = "busbar.exe"' "bin target does not match a download destination filename"
reject inherited-plain-download-bin-mismatch toplevel '.url = "https://getbusbar.com/busbar.exe" | .architecture = {"64bit":{"bin":"different.exe"}}' "bin target does not match a download destination filename under architecture.64bit"
reject surplus-extract-directories toplevel '.extract_dir = ["docs", "bin"]' "extract_dir has more entries than extractable downloads"
reject inherited-surplus-extract-directories toplevel '.extract_dir = ["docs", "bin"] | .architecture = {"64bit":{}}' "extract_dir has more entries than extractable downloads under architecture.64bit"
reject surplus-extract-directories-with-plain-download toplevel '.url = [.url, "https://getbusbar.com/readme.txt"] | .hash = [.hash, ("2" * 64)] | .extract_dir = ["docs", "bin"]' "extract_dir has more entries than extractable downloads"

escaped_dir=$(printf 'escaped-"\\\n\302\205\342\200\250')
accept "$escaped_dir/pass" toplevel '.'
reject "$escaped_dir/fail" toplevel 'del(.version)' "missing version"

mkdir -p "$work/empty-json" "$work/multiple-json" "$work/nested/windows" \
  "$work/dangling" "$work/directory-link" "$work/manifest-link" "$work/case" || exit 1
: > "$work/empty-json/busbar.json"
cat "$fx/toplevel/busbar.json" "$fx/toplevel/busbar.json" > "$work/multiple-json/busbar.json"
cp "$fx/toplevel/busbar.json" "$work/nested/windows/busbar.json" || exit 1
ln -s missing.json "$work/dangling/busbar.json" || exit 1
ln -s "$fx/toplevel" "$work/directory-link/windows" || exit 1
ln -s "$fx/toplevel/busbar.json" "$work/manifest-link/busbar.json" || exit 1
ln -s "$fx/toplevel" "$work/bucket-link" || exit 1
for suffix in '' / // /. /./ /././; do
  if out=$(sh "$lint" "$work/bucket-link$suffix" 2>&1) ||
    ! printf '%s\n' "$out" | grep -Fxq "$work/bucket-link: symlinked bucket root not allowed"; then
    echo "FAIL: symlinked bucket root must be refused: $out"
    fail=1
  fi
done
expect_fail empty-json "empty manifest file" "$work"
expect_fail multiple-json "manifest must contain exactly one JSON object" "$work"

# Preserve raw tokens and duplicate keys by editing the text before jq reads it.
raw_manifest() {
  mkdir -p "$work/$1" &&
    sed "$3" "$fx/$2/busbar.json" > "$work/$1/busbar.json" || exit 1
}
raw_manifest overwritten-nan toplevel '1a\
  "notes": nan, "notes": "Release notes",
'
expect_fail overwritten-nan "not valid JSON" "$work"
raw_manifest duplicate-root-key toplevel '/"description":/c\
  "description": "a", "description": "b",
'
expect_fail duplicate-root-key "not valid JSON: duplicate object key" "$work"
raw_manifest duplicate-arch-key release-full '/"64bit": {/a\
      "extract_dir": "a", "extract_dir": "b",
'
expect_fail duplicate-arch-key "not valid JSON: duplicate object key" "$work"
raw_manifest duplicate-container-key toplevel '1a\
  "notes": {"item": []}, "notes": "Release notes",
'
expect_fail duplicate-container-key "not valid JSON: duplicate object key" "$work"
for literal in Infinity -Infinity NaN -NaN nan -nan inf +1 01 1. .1; do
  raw_manifest "invalid-json-number-$literal" toplevel "1a\\
  \"notes\": [\"release\", $literal],
"
  expect_fail "invalid-json-number-$literal" "not valid JSON" "$work"
done
raw_manifest missing-json-comma toplevel '1a\
  "notes": [{} []],
'
expect_fail missing-json-comma "not valid JSON" "$work"
accept sibling-json-objects release-full '
  .architecture.arm64 = (.architecture["64bit"] | .url |= sub("x86_64"; "aarch64")) |
  .autoupdate.architecture.arm64 = (.autoupdate.architecture["64bit"] | .url |= sub("x86_64"; "aarch64")) |
  .notes = ["Infinity and nan are valid text", "a quote: \" and a backslash: \\"]
'
# The manifest schema has no arrays of objects, so test the stream check directly.
if printf '%s\n' '[{"entry":{"key":1}},{"entry":{"key":2}}, {}, {"entry":[]}]' |
    jq -n --stream -e -f "$root/scripts/check-strict-json.jq" >/dev/null; then
  echo "ok: strict JSON allows shared keys in sibling array objects"
else
  echo "FAIL: strict JSON must allow shared keys in sibling array objects"
  fail=1
fi

mkdir "$work/trailing-period-stem" || exit 1
cp "$fx/toplevel/busbar.json" "$work/trailing-period-stem/busbar..json" || exit 1
if out=$(sh "$lint" "$work/trailing-period-stem" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "$work/trailing-period-stem/busbar..json: manifest filename stem must not end in a period"; then
  echo "FAIL: manifest filename stem with a trailing period must be refused: $out"
  fail=1
fi
mkdir "$work/oversized-manifest" "$work/broken-jq" || exit 1
dd if=/dev/zero of="$work/oversized-manifest/busbar.json" bs=1048577 count=1 2>/dev/null || exit 1
expect_fail oversized-manifest "manifest exceeds maximum size of 1048576 bytes" "$work"
mkdir "$work/nul-manifest" || exit 1
printf '{"valid":true}\000bad' > "$work/nul-manifest/busbar.json" || exit 1
expect_fail nul-manifest "manifest contains NUL byte" "$work"
for encoding in invalid-utf8 valid-replacement-character; do
  fixture "$encoding" toplevel '.description = "BYTE"'
  case $encoding in
    invalid-utf8) byte=$(printf '\377') ;;
    valid-replacement-character) byte=$(printf '\357\277\275') ;;
  esac
  LC_ALL=C sed "s/BYTE/$byte/" "$work/$encoding/busbar.json" > "$work/encoded.json" &&
    mv "$work/encoded.json" "$work/$encoding/busbar.json" || exit 1
done
expect_fail invalid-utf8 "manifest contains invalid UTF-8" "$work"
expect_pass valid-replacement-character "$work"
fixture snapshot-manifest toplevel '.'
mkdir "$work/snapshot-bin" || exit 1
cat > "$work/snapshot-bin/wc" <<'EOF_WC'
#!/bin/sh
command -p wc "$@" && printf 'invalid JSON\n' > "$MANIFEST_TO_REPLACE"
EOF_WC
chmod +x "$work/snapshot-bin/wc" || exit 1
if ! (
  PATH="$work/snapshot-bin:$PATH"
  MANIFEST_TO_REPLACE="$work/snapshot-manifest/busbar.json"
  export PATH MANIFEST_TO_REPLACE
  expect_pass snapshot-manifest "$work"
  exit "$fail"
); then
  fail=1
fi
if [ "$(cat "$work/snapshot-manifest/busbar.json")" != "invalid JSON" ]; then
  echo "FAIL: snapshot mock must replace the original manifest"
  fail=1
fi

printf '#!/bin/sh\nexit 126\n' > "$work/broken-jq/jq" || exit 1
chmod +x "$work/broken-jq/jq" || exit 1
if out=$(PATH="$work/broken-jq:$PATH" sh "$lint" "$fx/empty" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "FAIL: jq could not execute manifest lint setup"; then
  echo "FAIL: empty bucket must reject a broken jq: $out"
  fail=1
fi
printf '#!/bin/sh\nprintf "jq-1.6\\n"\n' > "$work/broken-jq/jq" || exit 1
if out=$(PATH="$work/broken-jq:$PATH" sh "$lint" "$fx/empty" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "FAIL: jq 1.7 or newer is required (found jq-1.6)"; then
  echo "FAIL: empty bucket must reject jq older than 1.7: $out"
  fail=1
fi
for valid in first last; do
  mixed="$work/mixed-$valid"
  mkdir "$mixed" || exit 1
  case $valid in
    first) cp "$fx/toplevel/busbar.json" "$mixed/a.json" &&
             cp "$fx/no-version/busbar.json" "$mixed/z.json" || exit 1
           bad=z ;;
    last)  cp "$fx/no-version/busbar.json" "$mixed/a.json" &&
             cp "$fx/toplevel/busbar.json" "$mixed/z.json" || exit 1
           bad=a ;;
  esac
  if out=$(sh "$lint" "$mixed" 2>&1) ||
    ! printf '%s\n' "$out" | grep -Fxq "$mixed/$bad.json: missing version"; then
    echo "FAIL: mixed bucket must diagnose $bad.json: $out"
    fail=1
  fi
done
if out=$(sh "$lint" "$work/nested" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "$work/nested/windows: nested manifests not allowed (unexpected subdirectory)"; then
  echo "FAIL: nested manifest must be refused: $out"
  fail=1
else
  echo "ok: nested/windows refused (nested manifest not allowed)"
fi
expect_fail dangling "dangling manifest symlink" "$work"
expect_fail manifest-link "symlinked manifest not allowed" "$work"
mkdir "$work/unexpected-entry" || exit 1
touch "$work/unexpected-entry/README.txt" || exit 1
if out=$(sh "$lint" "$work/unexpected-entry" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq "$work/unexpected-entry/README.txt: unexpected bucket entry"; then
  echo "FAIL: unexpected bucket entry must be refused: $out"
  fail=1
fi
mkdir "$work/reserved-filename" || exit 1
for name in nul.json com9.busbar.json; do
  cp "$fx/toplevel/busbar.json" "$work/reserved-filename/$name" || exit 1
  if out=$(sh "$lint" "$work/reserved-filename" 2>&1) ||
    ! printf '%s\n' "$out" | grep -Fxq "$work/reserved-filename/$name: reserved Windows device name in manifest filename"; then
    echo "FAIL: reserved manifest filename $name must be refused: $out"
    fail=1
  fi
done
mkdir "$work/uppercase" "$work/control-path" || exit 1
cp "$fx/toplevel/busbar.json" "$work/uppercase/busbar.JSON" || exit 1
if out=$(sh "$lint" "$work/uppercase" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "$work/uppercase/busbar.JSON: non-lowercase manifest extension not allowed"; then
  echo "FAIL: uppercase manifest extension must be refused: $out"
  fail=1
fi
cp "$fx/toplevel/busbar.json" "$work/case/Busbar.json" || exit 1
if out=$(sh "$lint" "$work/case" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq "$work/case/Busbar.json: manifest filename must match"; then
  echo "FAIL: uppercase manifest basename must be refused: $out"
  fail=1
fi
if [ ! -e "$work/case/busbar.json" ]; then
  cp "$fx/toplevel/busbar.json" "$work/case/busbar.json" || exit 1
  if out=$(sh "$lint" "$work/case" 2>&1) ||
    ! printf '%s\n' "$out" | grep -Fxq "$work/case: case-colliding manifest names: busbar.json"; then
    echo "FAIL: case-colliding manifests must be refused: $out"
    fail=1
  else
    echo "ok: case-colliding manifests refused"
  fi
else
  echo "skip: case-collision pair requires a case-sensitive filesystem"
fi
control_name=$(printf 'bus\nbar\r\t\177\302\200\302\205\302\237\342\200\250\342\200\251.json')
escaped_name='bus\nbar\r\t\u007f\u0080\u0085\u009f\u2028\u2029.json'
if out=$(jq -ers --arg file "$work/control-path/$control_name" \
    -f "$root/scripts/lint-manifest.jq" "$fx/no-version/busbar.json" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "$work/control-path/$escaped_name: missing version"; then
  echo "FAIL: jq diagnostic must escape control characters: $out"
  fail=1
fi
cp "$fx/toplevel/busbar.json" "$work/control-path/$control_name" || exit 1
if out=$(sh "$lint" "$work/control-path" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq "$work/control-path/$escaped_name: manifest filename must match"; then
  echo "FAIL: shell diagnostic must escape control characters: $out"
  fail=1
fi
if out=$(sh "$lint" "$work/directory-link" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq "$work/directory-link/windows: symlinked manifest directory not allowed"; then
  echo "FAIL: symlinked directory must be refused: $out"
  fail=1
fi
touch "$work/not-a-directory" || exit 1
for invalid in missing not-a-directory; do
  if out=$(sh "$lint" "$work/$invalid" 2>&1) ||
    ! printf '%s\n' "$out" | grep -Fxq "$work/$invalid: expected a readable, searchable directory"; then
    echo "FAIL: invalid manifest directory $invalid: $out"
    fail=1
  fi
done
reject scalar-root toplevel '42' "manifest root must be a JSON object"
reject array-root toplevel '[.]' "manifest root must be a JSON object"
reject control-version toplevel '.version = "1.\u0085.0"' 'version must be valid semver: "1.\u0085.0"'

reject missing-array-hash toplevel '.url = [.url, "https://getbusbar.com/README.txt"]' "url and hash counts do not match"
accept array-download toplevel '.url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)]'
reject duplicate-hash toplevel '.url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, .hash]' "duplicate hash (top level, no architecture block)"
reject duplicate-download-url toplevel '.url = [.url, .url] | .hash = [.hash, ("1" * 64)]' "duplicate url"
reject overflow-port toplevel '.url = "https://getbusbar.com:65536/busbar.zip"' "url (top level, no architecture block) must be an https:// URL"
reject zero-port toplevel '.url = "https://getbusbar.com:0/busbar.zip"' "url (top level, no architecture block) must be an https:// URL"
reject url-backslash-query toplevel '.url += "?x=a\\b"' "url (top level, no architecture block) must be an https:// URL"
reject url-backslash-fragment toplevel '.url += "#a\\b/busbar.zip"' "url (top level, no architecture block) must be an https:// URL"
accept valid-ports toplevel '.url = ["https://getbusbar.com:443/busbar.zip", "https://getbusbar.com:8443/README.txt"] | .hash = [.hash, ("2" * 64)]'
accept inherited-download toplevel '.architecture = {"64bit":{"extract_dir":"bin"}}'
accept inherited-url toplevel '.architecture = {"64bit":{"hash":.hash}}'
accept inherited-hash toplevel '.architecture = {"64bit":{"url":.url}}'
reject inherited-null-download toplevel '.architecture = {"64bit":{"url":null,"hash":null}}' "url under architecture.64bit must not be null"
accept inherited-64bit toplevel '.url = "https://getbusbar.com/download/busbar/1.6.0/busbar-1.6.0-windows.zip" | .architecture = {"32bit":{}, "arm64":{}}'
reject invalid-architecture arch '.architecture.x86_64 = .architecture["64bit"] | del(.architecture["64bit"])' "unsupported architecture:"
reject missing-64bit arch '.architecture.arm64 = .architecture["64bit"] | del(.architecture["64bit"])' "missing effective 64bit download"
reject invalid-architecture-entry arch '.architecture["64bit"] = []' "architecture.64bit must be an object"
reject invalid-architecture-map arch '.architecture = {}' "architecture must be a non-empty object"
reject root-unhashed arch '.url = .architecture["64bit"].url' "missing hash"
reject root-no-url arch '.hash = .architecture["64bit"].hash' "missing url"
reject invalid-override toplevel '.architecture = {"64bit":{"hash":false}}' "hash under architecture.64bit must be"

reject root-hook toplevel '.pre_install = ["Write-Host test"]' 'unknown field under manifest: "pre_install"'
reject architecture-hook arch '.architecture["64bit"].installer = {}' 'unknown field under architecture.64bit: "installer"'
reject checkver-hook release-full '.checkver.script = "Write-Host test"' 'unknown field under checkver: "script"'
reject autoupdate-hook release-full '.autoupdate.pre_install = []' 'unknown field under autoupdate: "pre_install"'
reject update-architecture-hook release-full '.autoupdate.architecture["64bit"].installer = {}' 'unknown field under autoupdate.architecture.64bit: "installer"'
reject update-hash-hook release-full '.autoupdate.hash.script = "Write-Host test"' 'unknown field under autoupdate.hash: "script"'
reject update-arch-hash-hook release-full '.autoupdate.architecture["64bit"].hash = {"script":"Write-Host test"}' 'unknown field under autoupdate.architecture.64bit.hash: "script"'

accept checkver-github toplevel '.checkver = "github" | .homepage = "https://github.com/GetBusbar/busbar"'
reject checkver-www-github toplevel '.checkver = "github" | .homepage = "https://www.github.com/GetBusbar/busbar"' "checkver github shorthand requires a GitHub repository homepage"
reject checkver-non-github toplevel '.checkver = "github"' "checkver github shorthand requires a GitHub repository homepage"
accept checkver-regex toplevel '.checkver = "version ([0-9.]+)"'
accept checkver-named-capture toplevel '.checkver = "(?<version>[0-9.]+)"'
accept checkver-lookbehind-hyphen toplevel '.checkver = "(?<=busbar-v)([0-9.]+)"'
reject checkver-balancing-angle toplevel '.checkver = "(?<foo-bar>1) ([0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
reject checkver-balancing-quote toplevel ".checkver = \"(?'foo-bar'1) ([0-9.]+)\"" "checkver string must be a non-empty regex or github shorthand"
reject checkver-python-named toplevel '.checkver = "(?P<version>[0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
reject busbar-missing-shim release-full '.bin = [["busbar.exe", "busbar-preview"]]' "busbar.json must expose a busbar shim"
reject busbar-exe-alias-shim release-full '.bin = [["busbar.exe", "busbar.exe"]]' "busbar.json must expose a busbar shim"
reject linux-tarball-release release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-x86_64-unknown-linux-gnu.tar.gz" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-x86_64-unknown-linux-gnu.tar.gz"' "non-Windows download asset"
reject macos-zip-release release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-aarch64-apple-darwin.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-aarch64-apple-darwin.zip"' "non-Windows download asset"
reject macos-fragment-rename release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-aarch64-apple-darwin.zip#/busbar.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-aarch64-apple-darwin.zip#/busbar.zip"' "non-Windows download asset"
reject arm64-under-64bit release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-aarch64-pc-windows-msvc.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-aarch64-pc-windows-msvc.zip"' "wrong-architecture download asset"
reject arm64-toplevel toplevel '.url = "https://getbusbar.com/download/busbar/1.6.0/busbar-1.6.0-aarch64-pc-windows-msvc.zip"' "wrong-architecture download asset"
reject i586-under-64bit release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-i586-pc-windows-msvc.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-i586-pc-windows-msvc.zip"' "wrong-architecture download asset"
reject unexpanded-placeholder-url release-full '.architecture["64bit"].url = .autoupdate.architecture["64bit"].url' "url under architecture.64bit contains an unexpanded placeholder"
reject unapproved-download-host toplevel '.url = "https://127.0.0.1/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-dotdot-host-bypass toplevel '.url = "https://github.com/GetBusbar/../attacker/busbar/releases/download/v1.6.0/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-pct-dotdot-host-bypass toplevel '.url = "https://github.com/GetBusbar/%2e%2e/attacker/busbar/releases/download/v1.6.0/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-github-archive-bypass toplevel '.url = "https://github.com/GetBusbar/busbar/archive/deadbeef.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-github-pull-bypass toplevel '.url = "https://github.com/GetBusbar/busbar/archive/refs/pull/1/head.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-github-files-bypass toplevel '.url = "https://github.com/GetBusbar/busbar/files/12345/busbar.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-host-lookalike-suffix toplevel '.url = "https://getbusbar.com.evil.example/download/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-host-lookalike-prefix toplevel '.url = "https://evilgetbusbar.com/download/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-host-lookalike-org toplevel '.url = "https://github.com/GetBusbar-evil/busbar/releases/download/v1.6.0/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject url-host-lookalike-userinfo toplevel '.url = "https://getbusbar.com@evil.example/download/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "url (top level, no architecture block) must be an https:// URL"
# Scoop saves a download under the leaf before the query. Only a fragment renames it.
accept url-query-version-param toplevel '.url = "https://getbusbar.com/download/busbar.exe?v=1.6.0" | .bin = "busbar.exe"'
accept url-query-file-param-rename toplevel '.url = "https://getbusbar.com/dl?file=busbar.exe#/busbar.exe" | .bin = "busbar.exe"'
reject url-query-file-param toplevel '.url = "https://getbusbar.com/dl?file=busbar.exe" | .bin = "busbar.exe"' "bin target does not match a download destination filename"
reject url-query-spoofed-archive toplevel '.url = "https://getbusbar.com/dl/tool.exe?x=a.zip"' "bin target does not match a download destination filename"
reject url-query-hidden-duplicate toplevel '.url = ["https://getbusbar.com/tool.exe?x=a.zip", "https://getbusbar.com/tool.exe?x=b.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject url-query-linux-asset toplevel '.url = "https://getbusbar.com/dl?file=busbar-linux.zip"' "non-Windows download asset"
reject url-query-linux-asset-rename toplevel '.url = "https://getbusbar.com/dl?file=busbar-linux.zip#/busbar.zip"' "non-Windows download asset"
reject url-query-wrong-arch-asset toplevel '.url = "https://getbusbar.com/dl?file=busbar-aarch64.zip"' "wrong-architecture download asset"
reject url-query-wrong-arch-asset-rename toplevel '.url = "https://getbusbar.com/dl?file=busbar-aarch64.zip#/busbar.zip"' "wrong-architecture download asset"
for query in 'file=busbar-linux.zip&x=1' 'file=busbar%2Dlinux.zip&x=1' 'x=1&path=dist%2Fbusbar-linux.zip&y=2' 'busbar-linux.zip;x=1'; do
  reject url-query-any-param-linux toplevel ".url = \"https://getbusbar.com/dl?$query#/busbar.zip\"" "non-Windows download asset"
done
reject url-query-any-param-wrong-arch toplevel '.url = "https://getbusbar.com/dl?file=busbar%2Daarch64.zip&x=1#/busbar.zip"' "wrong-architecture download asset"
accept url-query-any-param-windows toplevel '.url = "https://getbusbar.com/dl?file=busbar-windows.zip&v=1.6.0#/busbar.zip"'
reject notes-ansi-escape toplevel '.notes = "\u001b[2Jspoof"' "notes contains disallowed control characters"
reject notes-array-ansi-escape toplevel '.notes = ["ok", "\u001b[2Jspoof"]' "notes contains disallowed control characters"
reject empty-notes-array toplevel '.notes = []' "notes array must not be empty"
reject description-ansi-escape toplevel '.description = "Busbar \u001b[31mred"' "description contains disallowed control characters"
reject autoupdate-empty-url-clean-diag release-full '.autoupdate.architecture["64bit"].url = "" | .autoupdate.architecture["64bit"].hash = {"url":"https://getbusbar.com/$version/SHA256SUMS"}' "url under autoupdate.architecture.64bit must be an https:// URL"
reject autoupdate-unapproved-host release-full '.autoupdate.architecture["64bit"].url = "https://evil.example/v$version/busbar-x86_64-pc-windows-msvc.zip"' "url under autoupdate.architecture.64bit must use an approved Busbar download host"
reject autoupdate-shadowed-root-hash-bad release-full '
  .autoupdate.architecture["64bit"].hash = {"url": "https://getbusbar.com/download/busbar/v$version/SHA256SUMS"} |
  .autoupdate.hash = {"url": "http://evil.example/v$version/SHA256SUMS?x=1"}
' "autoupdate.hash.url must be an https:// URL ending in /SHA256SUMS"
reject url-sourceforge-query-rewrite toplevel '.url = "https://getbusbar.com/tools.zip?m=sourceforge.net/projects/attacker/files/tools.zip"' "url (top level, no architecture block) must use an approved Busbar download host"
reject checkver-too-many-unnamed-captures toplevel '.checkver = ("(a)" * 65)' "checkver regex defines too many capture groups"
# The host allowlist covers every bucket manifest, not only busbar.json.
reject_generic generic-unapproved-download-host toplevel '.url = "https://attacker.example/busbar-cli-1.6.0-windows.zip" | .bin = "busbar-cli.exe"' "url (top level, no architecture block) must use an approved Busbar download host"
accept github-release-download-host release-full '
  .architecture["64bit"].url = "https://github.com/GetBusbar/busbar/releases/download/v1.6.0/busbar-1.6.0-x86_64-pc-windows-msvc.zip" |
  .autoupdate.architecture["64bit"].url = "https://github.com/GetBusbar/busbar/releases/download/v$version/busbar-$version-x86_64-pc-windows-msvc.zip" |
  .autoupdate.hash.url = "$baseurl/SHA256SUMS"
'
reject toplevel-x64-asset toplevel '.url = "https://getbusbar.com/download/busbar/1.6.0/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' "wrong-architecture download asset"
reject autoupdate-custom-match-busbar release-full '.checkver = "v([0-9.]+)-(?<build>[0-9]+)" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/$matchBuild/busbar-x86_64-pc-windows-msvc.zip"' "url under autoupdate.architecture.64bit must not depend on custom checkver captures"
reject autoupdate-custom-match-header-busbar release-full '.checkver = "v([0-9.]+)-(?<header>[0-9]+)" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/$matchHeader/busbar-x86_64-pc-windows-msvc.zip"' "url under autoupdate.architecture.64bit must not depend on custom checkver captures"
reject autoupdate-version-only-in-fragment release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-x86_64-pc-windows-msvc.zip#/$version.zip"' "url under autoupdate.architecture.64bit must contain the \$version placeholder"
reject thumbv7a-under-64bit release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-thumbv7a-pc-windows-msvc.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-thumbv7a-pc-windows-msvc.zip"' "wrong-architecture download asset"
reject checkver-pcre-verb toplevel '.checkver = "(*FAIL)|v([0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
reject bin-array-empty-string toplevel '.bin = ["busbar.exe", ""]' "unsafe path in bin:"
reject version-only-bump release-full '.version = "1.7.0"' 'url under architecture.64bit references version "1.6.0" instead of manifest version "1.7.0"'
reject autoupdate-stale-filename release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' 'url under autoupdate.architecture.64bit contains hardcoded version "1.6.0"'
reject prerelease-points-to-stable-zip toplevel '.version = "1.6.0-rc.2" | .url = "https://getbusbar.com/download/busbar/busbar-1.6.0-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0" instead of manifest version "1.6.0-rc.2"'
reject stable-points-to-prerelease-zip toplevel '.url = "https://getbusbar.com/download/busbar/busbar-1.6.0-rc.1-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0-rc.1" instead of manifest version "1.6.0"'
reject arm64-with-x86-binary release-full '.architecture.arm64 = {"url":"https://getbusbar.com/download/busbar/v1.6.0/busbar-x86-pc-windows-msvc.zip","hash":.architecture["64bit"].hash}' 'wrong-architecture download asset under architecture.arm64'
reject x86-32bit-with-armv7-binary release-full '.architecture["32bit"] = {"url":"https://getbusbar.com/download/busbar/v1.6.0/busbar-armv7-pc-windows-msvc.zip","hash":.architecture["64bit"].hash}' 'wrong-architecture download asset under architecture.32bit'
reject arch-url-override-inherits-root-hash toplevel '.architecture = {"arm64":{"url":"https://getbusbar.com/download/busbar/v1.6.0/busbar-aarch64-pc-windows-msvc.zip"}}' 'missing hash under architecture.arm64: architecture url overrides root url and cannot inherit root hash'
reject version-build-metadata-mismatch release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.1+build.2/busbar-x86_64-pc-windows-msvc.zip"' 'url under architecture.64bit references version "1.6.1+build.2" instead of manifest version "1.6.0"'
reject stable-points-to-uppercase-rc-zip toplevel '.url = "https://getbusbar.com/download/busbar/busbar-1.6.0-RC.1-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0-RC.1" instead of manifest version "1.6.0"'
reject autoupdate-partial-version-template release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-$majorVersion.6.0-x86_64-pc-windows-msvc.zip"' 'url under autoupdate.architecture.64bit references version "1.6.0" instead of manifest version "1.7.0"'
reject build-metadata-tag-mismatch release-full '.version = "1.6.0+build.2" | .architecture["64bit"].url = "https://getbusbar.com/download/busbar/1.6.0+build.1/busbar-x86_64-pc-windows-msvc.zip"' 'url under architecture.64bit references version "1.6.0+build.1" instead of manifest version "1.6.0+build.2"'
reject stable-points-to-hotfix-zip toplevel '.url = "https://getbusbar.com/download/busbar/busbar-1.6.0-hotfix.1-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0-hotfix.1" instead of manifest version "1.6.0"'
accept build-metadata-in-x86-filename release-full '.version = "1.6.0+build.1" | .architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0+build.1/busbar-1.6.0+build.1-x86_64-pc-windows-msvc.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-$version-x86_64-pc-windows-msvc.zip"'
accept build-metadata-with-target-token release-full '.version = "1.6.0+ci-static" | .architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0+ci-static/busbar-1.6.0+ci-static-x86_64-pc-windows-msvc.zip" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-$version-x86_64-pc-windows-msvc.zip"'
reject checkver-replace-lookbehind release-full '.checkver = {"url":"https://getbusbar.com/releases","regex":"(?<=release:)v([0-9.]+)","replace":"$1"}' 'checkver.replace cannot be combined with lookaround assertions in checkver regex'
reject percent-encoded-stale-version release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.5%2E5/busbar-x86_64-pc-windows-msvc.zip"' 'url under architecture.64bit references version "1.5.5" instead of manifest version "1.6.0"'
reject percent-encoded-wrong-arch release-full '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v1.6.0/busbar-a%61rch64-pc-windows-msvc.zip"' 'wrong-architecture download asset under architecture.64bit'
reject conflicting-arch-hashes-same-url release-full '.architecture.arm64 = {"url":.architecture["64bit"].url,"hash":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}' 'conflicting sha256 hashes for download url:'
reject conflicting-toplevel-hashes-same-url toplevel '.url = [.url + "#/busbar.zip", .url + "#/extras.txt"] | .hash = [.hash, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]' 'conflicting sha256 hashes for download url:'
reject conflicting-hashes-equivalent-url release-full '.architecture.arm64 = {"url":"https://GETBUSBAR.com:0443/download/busbar/v1.6.0/busbar-x86_64-pc-windows-msvc.zip","hash":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}' 'conflicting sha256 hashes for download url:'
accept distinct-encoded-slash-urls toplevel '.url = ["https://getbusbar.com/download/a%2Fb.zip#/a.zip", "https://getbusbar.com/download/a/b.zip#/b.zip"] | .hash = [.hash, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]'
reject stable-points-to-hyphen-only-prerelease toplevel '.url = "https://getbusbar.com/download/busbar/busbar-1.6.0--.1-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0--.1" instead of manifest version "1.6.0"'
reject stable-points-to-double-hyphen-rc-zip toplevel '.url = "https://getbusbar.com/download/busbar/busbar-1.6.0--rc.1-x86_64-pc-windows-msvc.zip"' 'url (top level, no architecture block) references version "1.6.0--rc.1" instead of manifest version "1.6.0"'
mkdir -p "$work/no-busbar-pkg" || exit 1
cp "$fx/release-full/busbar.json" "$work/no-busbar-pkg/busbar-preview.json" || exit 1
if out=$(sh "$lint" "$work/no-busbar-pkg" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq "populated bucket must contain busbar.json"; then
  echo "FAIL: populated bucket without busbar.json must be refused: $out"
  fail=1
else
  echo "ok: populated bucket without busbar.json refused"
fi
accept checkver-regex-comment toplevel '.checkver = "v([0-9.]+)(?# a++)"'
reject checkver-string-case-collision toplevel '.checkver = "([0-9.]+)-(?<build>[0-9]+)-(?<Build>[0-9]+)"' "checkver capture names collide case-insensitively"
reject checkver-object-case-collision release-full 'del(.checkver.jsonpath) | .checkver.regex = "([0-9.]+)-(?<build>[0-9]+)-(?<Build>[0-9]+)"' "checkver capture names collide case-insensitively"
reject checkver-unicode-case-collision toplevel '.checkver = "([0-9.]+)-(?<b\u00fcild>[0-9]+)-(?<b\u00dcild>[0-9]+)"' "checkver capture names collide case-insensitively"
accept checkver-repeat-capture-name toplevel '.checkver = "([0-9.]+)-(?<build>[0-9]+)-(?<build>[0-9]+)"'
reject checkver-turkish-initial-i toplevel '
  .checkver = "v([0-9.]+)-(?<id>[0-9]+)" |
  .autoupdate.url = "https://getbusbar.com/$matchId/$version/busbar.exe"
' 'checkver capture name is locale-sensitive under Turkish title casing: "id"'
reject checkver-turkish-interior-i release-full '.checkver.re = "([0-9.]+)-(?<build_buIld>[0-9]+)"' 'checkver capture name is locale-sensitive under Turkish title casing: "build_buIld"'
reject checkver-other-named-capture toplevel '.checkver = "(?<release>[0-9.]+)"' "checkver regex must contain a capturing group"
reject checkver-no-capture toplevel '.checkver = "[0-9.]+"' "checkver regex must contain a capturing group"
reject checkver-false-captures toplevel '.checkver = "(?:x)[()]\\("' "checkver regex must contain a capturing group"
reject checkver-url release-full '.checkver = .checkver.url' "checkver regex must contain a capturing group"
reject checkver-empty release-full '.checkver = " "' "checkver string must be a non-empty regex or github shorthand"
reject checkver-invalid-regex release-full '.checkver = "["' "checkver string must be a non-empty regex or github shorthand"
reject checkver-oniguruma-escape toplevel '.checkver = "v\\K([0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
reject checkver-escaped-underscore toplevel '.checkver = "release\\_([0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
for escape in '\_' '\j' '\p{Greek}' '\P{Greek}' '\x{2E}' '\o{56}' '\Q.\E'; do
  for pattern in "$escape" "[$escape]"; do
    reject checkver-oniguruma-escape toplevel \
      ".checkver = $(jq -n --arg prefix "$pattern" '$prefix + "([0-9.]+)"')" \
      "checkver string must be a non-empty regex or github shorthand"
  done
done
accept checkver-unicode-category toplevel '.checkver = "(\\p{Nd}+)"'
accept checkver-mixed-case-version-capture toplevel '.checkver = "(?<Version>[0-9.]+)"'
accept checkver-unicode-category-in-class toplevel '.checkver = "([\\p{Nd}]+)"'
accept checkver-shared-escapes toplevel '.checkver = "\\A(?<version>[\\b\\cA\\u002e\\x2e\\d]+)\\k<version>\\z"'
accept checkver-numeric-backreference toplevel '.checkver = "([0-9.]+)\\1"'
reject checkver-oniguruma-absent-group toplevel '.checkver = "(?~x)([0-9.]+)"' "checkver string must be a non-empty regex or github shorthand"
accept checkver-literal-absent-group-marker toplevel '.checkver = "[(?~]([0-9.]+)"'
accept checkver-absent-group-marker-after-class-bracket toplevel '.checkver = "[](?~]([0-9.]+)"'
reject checkver-oniguruma-subexpression toplevel '.checkver = "(\\d+)\\g<1>"' "checkver string must be a non-empty regex or github shorthand"
reject checkver-possessive toplevel '.checkver = "v([0-9.]++)"' "checkver string must be a non-empty regex or github shorthand"
reject checkver-posix-class toplevel '.checkver = "v([[:alpha:]]+)"' "checkver string must be a non-empty regex or github shorthand"
accept checkver-escaped-backslash toplevel '.checkver = "v\\\\K([0-9.]+)"'
accept checkver-literal-plus toplevel '.checkver = "v([*+]+)\\++"'
reject checkver-missing-extractor release-full 'del(.checkver.jsonpath)' "checkver requires a version extractor"
reject checkver-empty-extractor release-full '.checkver.jsonpath = ""' "checkver.jsonpath must be a valid version extractor"
reject checkver-missing-url release-full 'del(.checkver.url)' "checkver.url must be an https:// URL"
reject checkver-plaintext release-full '.checkver.url |= sub("https"; "http")' "checkver.url must be an https:// URL"
reject checkver-reverse release-full '.checkver.reverse = []' "checkver.reverse must be a boolean"
reject checkver-replace release-full '.checkver.replace = {}' "checkver.replace must be a string"
reject checkver-replace-without-regex release-full '.checkver.replace = "$1"' "checkver.replace requires regex or re"
reject checkver-object-no-capture release-full 'del(.checkver.jsonpath) | .checkver.re = "(?:[0-9.]+)"' "checkver.re must be a valid version extractor"
reject checkver-object-empty-replace release-full 'del(.checkver.jsonpath) | .checkver.re = "(?:[0-9.]+)" | .checkver.replace = ""' "checkver.re must be a valid version extractor"
accept checkver-object-replace release-full 'del(.checkver.jsonpath) | .checkver.regex = "[0-9.]+" | .checkver.replace = "$0"'
reject checkver-absent-replacement-group release-full '.checkver.regex = "(?:v)([0-9.]+)(?= )" | .checkver.replace = "$2"' "checkver.replace references nonexistent capture group"
reject checkver-absent-named-replacement-group release-full '.checkver.regex = "(?<version>[0-9.]+)" | .checkver.replace = "${missing}"' "checkver.replace references nonexistent capture group"
reject checkver-effective-replacement-regex release-full '.checkver.regex = "(a)(b)" | .checkver.re = "(a)" | .checkver.replace = "${2}"' "checkver.replace references nonexistent capture group"
accept checkver-replacement-groups release-full '.checkver.regex = "(?i:v)(?<version>[0-9.]+)([a-z])" | .checkver.replace = "$1${2}${version}.-_+$0$&$`$\u0027$+$_"'
reject checkver-replacement-slash release-full '.checkver.regex = "([0-9.]+)" | .checkver.replace = "release/$1"' "checkver.replace contains literal characters outside Scoop's version alphabet"
reject checkver-replacement-dollar release-full '.checkver.regex = "([0-9.]+)" | .checkver.replace = "$$1"' "checkver.replace contains literal characters outside Scoop's version alphabet"
accept xpath-index release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/rss/channel/item[1]/title"'
accept xpath-absolute-version release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/version"'
accept xpath-root-in-predicate release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/version[/]"'
reject xpath-document-root release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/"' "checkver.xpath must be a valid version extractor"
for xpath in "." "./." "(. )" "/./." "self::node()" "/self::node()" "./self::node()" "self::node()/." \
  "self::version" "/self::version" "self::*" \
  "/release/.." "/release/parent::node()" "//release/.." "/release/version/../.." \
  "/release/version/ancestor::node()" "/release/version/ancestor-or-self::node()" \
  "(/release)/.." "/release/version | /release/.."; do
  reject xpath-document-self release-full "del(.checkver.jsonpath) | .checkver.xpath = \"$xpath\"" "checkver.xpath must be a valid version extractor"
done
accept xpath-element-self-named release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/version/self::version"'
accept xpath-element-parent release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/version/.."'
accept xpath-element-parent-axis release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/version/parent::node()"'
accept xpath-element-parent-descend release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/../release/version"'
accept xpath-element-self release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/version/."'
accept xpath-element-self-axis release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/version/self::node()"'
accept xpath-intermediate-self release-full 'del(.checkver.jsonpath) | .checkver.xpath = "/release/./version"'
accept xpath-predicate-self release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//version[. != \u00270\u0027]"'
accept xpath-attribute release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//release[@stable=\"true\"]/version"'
accept xpath-tag release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//tag[1]"'
accept xpath-union release-full 'del(.checkver.jsonpath) | .checkver.xpath = "(//a | //b)[1]"'
accept xpath-predicate-union release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//release[@a | @b]/version"'
accept xpath-regex-postprocess release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//version" | .checkver.re = "v([0-9.]+)"'
accept jsonpath-regex-postprocess release-full '.checkver.regex = "v([0-9.]+)"'
reject checkver-conflicting-selectors release-full '.checkver.xpath = "//version"' "checkver cannot combine JSONPath and XPath"
accept xpath-axis release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//child::ns:release[contains(@name, \"[]()\") and position() <= 2]/@version"'
accept xpath-nested-functions release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//release[local-name() = concat(substring(@name, 1, 2), string(), \"x\")]/version"'
accept xpath-nodeset-arguments release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//release[count(version/text()) = 1 and name(version) = \"version\"]/version"'
for xpath in '//release[count(1)]/version' '//release[sum(1)]/version' \
  '//release[name(1)]/version' '//release[namespace-uri(1)]/version' '//release[local-name(1)]/version' \
  '//release[last(1)]/version' '//release[position(1)]/version' '/version/text()' \
  '(/version/text())[1]' '/version | /version/text()' \
  '//comment()' '//processing-instruction()' '(//comment())[1]' \
  '//version | //processing-instruction("release")'; do
  reject invalid-xpath-result release-full "del(.checkver.jsonpath) | .checkver.xpath = $(jq -n --arg xpath "$xpath" '$xpath')" \
    "checkver.xpath must be a valid version extractor"
done
for xpath in '//tag[1' '//tag]' 'string(//tag' 'string(//tag[1])' '1 + 2' '//tag)' '//tag[@name="release]' \
    '//tag[]' '//tag/' '//tag//' '//tag[1 and]' '//tag !=' '//tag |' \
    '//child:::tag' '//bogus::tag' '//bad%name' '//ns:1tag' \
    '//release[contains(@name)]/version' '//release[unknown_fn()]/version' \
    '//release[1 | 2]/version' '//release["a" | "b"]/version' '//release[@a | string(@b)]/version' \
    '//release[@a | (1 + 2)]/version' '//release[(@a = @b) | @c]/version' \
    '//release[(@a and @b) | @c]/version'; do
  reject invalid-xpath release-full "del(.checkver.jsonpath) | .checkver.xpath = $(jq -n --arg xpath "$xpath" '$xpath')" \
    "checkver.xpath must be a valid version extractor"
done
reject xpath-control release-full '.checkver.xpath = "//tag[\u00011]"' "checkver.xpath must be a valid version extractor"
accept jsonpath-recursive-filter release-full '.checkver.jp = "$..assets[?(@.size >= 1 && @.name == \u0027a]b\u0027)][\u0027version\u0027]"'
accept jsonpath-regex-filter release-full '.checkver.jp = "$.assets[?(@.name =~ /\\.zip$/i)].version"'
for regex in '/(?:a)/x' '/(?<v>a)\k<v>/x' '/\\1/x' '/[\1]/x' '/^a.b$/imsx'; do
  accept jsonpath-regex-flags release-full \
    ".checkver.jp = $(jq -n --arg regex "$regex" '"$.items[?(@.name =~ \($regex))].version"')"
done
for regex in '/foo/g' '/(a)\1/x' '/(?<v>a)\k<1>/x' '/(a)\g{1}/x' '/(a)\g<1>/x' '/#(/x' '/[unclosed/imsx'; do
  reject jsonpath-invalid-regex-flags release-full \
    ".checkver.jp = $(jq -n --arg regex "$regex" '"$.items[?(@.name =~ \($regex))].version"')" \
    "checkver.jp must be a valid version extractor"
done
for value in 9223372036854775807 -9223372036854775808; do
  accept jsonpath-int64-boundary release-full ".checkver.jsonpath = \"$.items[?(@.id == $value)].version\""
done
for condition in '@.id == 9223372036854775808' '@.id == -9223372036854775809' \
  '@.id == 1&&@.ok == true' '@.id == 1||@.ok == true'; do
  reject jsonpath-invalid-number release-full ".checkver.jsonpath = \"$.items[?($condition)].version\"" \
    "checkver.jsonpath must be a valid version extractor"
done
reject jsonpath-invalid-regex release-full '.checkver.jsonpath = "$.releases[?(@.tag =~ /[unclosed/)].tag"' "checkver.jsonpath must be a valid version extractor"
reject jsonpath-second-invalid-regex release-full '.checkver.jsonpath = "$.releases[?(@.tag =~ /v/ && @.name =~ /a\\K/)].tag"' "checkver.jsonpath must be a valid version extractor"
accept jsonpath-array release-full '.checkver.jp = "$[\u0027versions\u0027][*][0]"'
accept jsonpath-brackets-in-literals release-full '.checkver.jp = "$.items[?(@.name =~ /x[2147483648]/)][\u0027x[::0]\u0027]"'
for path in '$[2147483647]' '$[0,2147483647]' '$[-2147483648:2147483647:-1]' \
    '$.versions[-1:]' '$.versions[:-1]' '$.versions[0:10:2]'; do
  accept jsonpath-selector release-full ".checkver.jp = \"$path\""
done
for path in tag_name release.tag_name 'items[0].version' '[0].version' \
    '$[2147483648]' '$[-2147483649]' '$[0,2147483648]' \
    '$.versions[-1]' '$.versions[0,-1]' '$.items[?(@.versions[-1] == 1)]' \
    '$[-2147483649:5]' '$[0:2147483648]' '$[::2147483648]' '$[::0]' '$[0:5:0]' \
    '$.items[?(@.versions[2147483648] == 1)]' 'release.'; do
  reject jsonpath-invalid-selector release-full ".checkver.jp = \"$path\"" "checkver.jp must be a valid version extractor"
done
reject jsonpath-unclosed release-full '.checkver.jsonpath = "$.version["' "checkver.jsonpath must be a valid version extractor"
reject jsonpath-trailing-dot release-full '.checkver.jp = "$.version."' "checkver.jp must be a valid version extractor"
reject jsonpath-unclosed-quote release-full '.checkver.jp = "$[\u0027version]"' "checkver.jp must be a valid version extractor"

accept root-autoupdate release-full '. += .architecture["64bit"] | .url |= sub("x86_64-pc-windows-msvc"; "windows") | .autoupdate.url = (.autoupdate.architecture["64bit"].url | sub("x86_64-pc-windows-msvc"; "windows")) | del(.architecture, .autoupdate.architecture)'
reject root-autoupdate-count toplevel '.url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] | .autoupdate.url = "https://getbusbar.com/$version/busbar.zip"' "autoupdate url count does not match manifest url count under autoupdate"
accept root-autoupdate-array toplevel '.url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] | .autoupdate.url = ["https://getbusbar.com/$version/busbar.zip", "https://getbusbar.com/$version/README.txt"] | .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}'
capture_downloads='
  .checkver = "v([0-9.]+)-(?<asset>[a-z]+)-(?<docs>[a-z]+)" |
  .url = [.url, "https://getbusbar.com/docs.zip"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/$version/$matchAsset.zip", "https://getbusbar.com/$version/$matchDocs.zip"] |
  .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}
'
accept_generic distinct-autoupdate-captures toplevel "$capture_downloads"
reject duplicate-autoupdate-capture toplevel "$capture_downloads | .autoupdate.url[1] = .autoupdate.url[0]" \
  "duplicate download destination filename under autoupdate"
reject expanded-autoupdate-duplicate-filename toplevel '
  .url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/a/$version.zip", "https://getbusbar.com/b/$version/$dotVersion.zip"]
' "duplicate download destination filename under autoupdate"
reject expanded-autoupdate-version-suffix-collision toplevel '
  .url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/a/$version/asset-$versionwin.zip", "https://getbusbar.com/b/$version/asset-1.7.0win.zip"]
' "duplicate download destination filename under autoupdate"
reject expanded-autoupdate-longest-match-key toplevel '
  .url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] |
  .checkver = "v([0-9.]+)-(?<build>[0-9]+)-(?<build_tag>[0-9]+)" |
  .autoupdate.url = ["https://getbusbar.com/a/$versionwin/asset-$matchBuild_Tagwin.zip", "https://getbusbar.com/b/$versionwin/asset-103win.zip"]
' "duplicate download destination filename under autoupdate"
reject expanded-autoupdate-patch-filename-collision toplevel '
  .url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/a/$version/busbar-$patchVersion.zip", "https://getbusbar.com/b/$version/busbar-0.zip"]
' "duplicate download destination filename under autoupdate"
reject expanded-autoupdate-stable-prerelease-filename-collision toplevel '
  .url = [.url, "https://getbusbar.com/README.txt"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/a/$version/busbar-$preReleaseVersion.zip", "https://getbusbar.com/b/$version/busbar-$version.zip"]
' "duplicate download destination filename under autoupdate"
# The stable sample fits exactly, while the longer prerelease exceeds the limit.
reject expanded-autoupdate-oversized-fresh-cache-filename toplevel '
  .autoupdate.url = "https://getbusbar.com/$version/busbar.7z." + ("a" * 225)
' "Scoop fresh temporary cache filename exceeds 255 characters under autoupdate"
reject expanded-autoupdate-reserved-filename toplevel '
  .autoupdate.url = "https://getbusbar.com/$version/COM$majorVersion.zip"
' "invalid Windows download destination filename under autoupdate: reserved Windows device name"
reject root-autoupdate-bin-mismatch toplevel '.autoupdate.url = "https://getbusbar.com/$version/busbar-cli.exe"' "bin target does not match a download destination filename under autoupdate"
reject arch-autoupdate-bin-mismatch release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/$version/busbar-cli.exe"' "bin target does not match a download destination filename under autoupdate.architecture.64bit"
reject inherited-autoupdate-bin-mismatch toplevel '.architecture = {"64bit":{"bin":"busbar.exe"}} | del(.bin) | .autoupdate.url = "https://getbusbar.com/$version/busbar-cli.exe"' "bin target does not match a download destination filename under autoupdate.architecture.64bit"
reject autoupdate-major-rollover toplevel '.bin = "busbar-1.exe" | .autoupdate.url = "https://getbusbar.com/$version/busbar-$majorVersion.exe"' "bin target does not match a download destination filename under autoupdate"
accept autoupdate-major-directory toplevel '.autoupdate.url = "https://getbusbar.com/v$majorVersion/$version/busbar.exe" | .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}'
accept autoupdate-version-suffix toplevel '.autoupdate.url = "https://getbusbar.com/$versionwin/busbar.exe" | .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}'
reject autoupdate-build-filename toplevel '.autoupdate.url = "https://getbusbar.com/$version/setup.exe#/busbar$buildVersion.exe"' "direct download destination filename under autoupdate must be invariant"
accept autoupdate-fixed-rename toplevel '.autoupdate.url = "https://getbusbar.com/$version/busbar-$majorVersion.exe#/busbar.exe" | .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}'
reject autoupdate-drops-mixed-direct-bin toplevel '
  .url = [.url, "https://getbusbar.com/1.6.0/busbar.exe"] | .hash = [.hash, ("2" * 64)] |
  .autoupdate.url = ["https://getbusbar.com/$version/busbar.zip", "https://getbusbar.com/$version/README.txt"]
' "bin target does not match a download destination filename under autoupdate"
reject autoupdate-jsonpath-match toplevel '
  .checkver = {url: "https://getbusbar.com/latest.json", jsonpath: "$.version"} |
  .bin = "busbar-1.exe" |
  .autoupdate.url = "https://getbusbar.com/$version/busbar-$matchBuild.exe"
' 'unresolved autoupdate placeholder $matchBuild'
reject autoupdate-named-match-number toplevel '
  .checkver = "v([0-9.]+)-(?<Build>[0-9]+)" |
  .autoupdate.url = "https://getbusbar.com/$matchHead/$matchTail/$match1/$match2/$matchBuild/$version/busbar.exe"
' 'unresolved autoupdate placeholder $match2'
reject autoupdate-capture-head-collision toplevel '
  .checkver = "v(?<version>[0-9.]+)-(?<head>[0-9]+)" |
  .autoupdate.url = "https://getbusbar.com/$version/busbar.exe"
' 'checkver capture collides with built-in autoupdate substitution $matchHead'
reject autoupdate-capture-tail-collision toplevel '
  .checkver = {url: "https://getbusbar.com/latest.json", re: "v([0-9.]+)-(?<TAIL>[0-9]+)"} |
  .autoupdate.url = "https://getbusbar.com/$version/busbar.exe"
' 'checkver capture collides with built-in autoupdate substitution $matchTAIL'
accept_generic autoupdate-named-match toplevel '
  .checkver = "v([0-9.]+)-(?<build>[0-9]+)-(?<bUiLd_ID>[0-9]+)" |
  .autoupdate.url = "https://getbusbar.com/$matchHeadwin/$matchTailwin/$match1win/$matchBuildwin/$matchBuild_ID/$version/busbar.exe" |
  .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}
'
reject autoupdate-named-match-case toplevel '
  .checkver = "v([0-9.]+)-(?<build>[0-9]+)" |
  .autoupdate.url = "https://getbusbar.com/$matchbuild/$version/busbar.exe"
' 'unresolved autoupdate placeholder $matchbuild'
reject autoupdate-version-case toplevel '
  .autoupdate.url = "https://getbusbar.com/$Versionwin/busbar.exe"
' 'url under autoupdate must contain the $version placeholder'
accept_generic autoupdate-quoted-named-match toplevel '
  .checkver = {url: "https://getbusbar.com/latest.json", re: "v([0-9.]+)-(?\u0027Build\u0027[0-9]+)"} |
  .autoupdate.url = "https://getbusbar.com/$matchBuild/$version/busbar.exe" |
  .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}
'
reject autoupdate-missing-numbered-match toplevel '
  .checkver = {url: "https://getbusbar.com/latest.json", re: "v([0-9.]+)", regex: "([0-9.]+)-([0-9]+)"} |
  .autoupdate.url = "https://getbusbar.com/$match2/$version/busbar.exe"
' 'unresolved autoupdate placeholder $match2'
reject arch-autoupdate-extract-with-plain-download release-full '.extract_dir = "payload" | .autoupdate.architecture["64bit"].url = "https://getbusbar.com/$version/busbar.exe"' "extract_dir has more entries than extractable downloads under autoupdate.architecture.64bit"
reject arch-autoupdate-count release-full '.autoupdate.architecture["64bit"].url |= [., "https://getbusbar.com/$version/README.txt"]' "autoupdate url count does not match manifest url count under autoupdate.architecture.64bit"
accept arch-autoupdate-singleton release-full '.autoupdate.architecture["64bit"].url |= [.]'
accept inherited-autoupdate release-full '. += .architecture["64bit"] | .url |= sub("x86_64-pc-windows-msvc"; "windows") | .autoupdate.url = (.autoupdate.architecture["64bit"].url | sub("x86_64-pc-windows-msvc"; "windows")) | del(.architecture["64bit"].url, .architecture["64bit"].hash, .autoupdate.architecture) | .architecture["64bit"].extract_dir = "bin"'
reject mixed-autoupdate release-full '. += .architecture["64bit"] | .autoupdate.url = .autoupdate.architecture["64bit"].url' "autoupdate cannot mix root and architecture download URLs"
reject autoupdate-arch-hash-override release-full '. += .architecture["64bit"] | .autoupdate.url = .autoupdate.architecture["64bit"].url | del(.architecture["64bit"].url, .autoupdate.architecture)' "autoupdate cannot mix a root download URL and architecture hashes"
reject autoupdate-ignored-arch-url release-full '. += .architecture["64bit"] | .autoupdate.url = .autoupdate.architecture["64bit"].url | del(.architecture["64bit"].url, .architecture["64bit"].hash)' "url under autoupdate.architecture.64bit is ignored when the manifest has a root url"
reject root-with-arch-template release-full '. += .architecture["64bit"] | del(.architecture)' "missing root url under autoupdate"
reject arch-with-root-template release-full '.autoupdate.url = .autoupdate.architecture["64bit"].url | del(.autoupdate.architecture)' "missing url under autoupdate.architecture.64bit"
reject empty-autoupdate release-full '.autoupdate = {}' "missing url under autoupdate.architecture.64bit"
reject scalar-autoupdate release-full '.autoupdate = "invalid"' "autoupdate must be an object"
reject invalid-autoupdate-arch release-full '.autoupdate.architecture = []' "autoupdate.architecture must be a non-empty object"
reject empty-autoupdate-arch release-full '.autoupdate.architecture = {}' "autoupdate.architecture must be a non-empty object"
reject invalid-autoupdate-key release-full '.autoupdate.architecture.x86_64 = .autoupdate.architecture["64bit"]' "unsupported autoupdate architecture:"
reject unknown-manifest-architecture release-full '.autoupdate.architecture.arm64 = .autoupdate.architecture["64bit"]' "autoupdate.architecture.arm64 requires a corresponding manifest architecture"
reject autoupdate-arch-without-manifest-url release-full 'del(.architecture["64bit"].url)' "url under autoupdate.architecture.64bit requires a corresponding manifest architecture url"
reject invalid-autoupdate-entry release-full '.autoupdate.architecture["64bit"] |= .url' "autoupdate.architecture.64bit must be an object"
reject missing-autoupdate-arch-url release-full '.autoupdate.architecture["64bit"] = {}' "missing url under autoupdate.architecture.64bit"
reject unversioned-update release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/zip"' 'url under autoupdate.architecture.64bit must contain the $version placeholder'
reject unresolved-update-url-placeholder release-full '.autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/$verison/busbar-x86_64-pc-windows-msvc.zip"' 'url under autoupdate.architecture.64bit contains an unresolved placeholder after expansion'
reject unresolved-update-url-array-placeholder release-full '
  .architecture["64bit"].url = [.architecture["64bit"].url, "https://getbusbar.com/download/busbar/v1.6.0/extra.zip"] |
  .architecture["64bit"].hash = [.architecture["64bit"].hash, "2222222222222222222222222222222222222222222222222222222222222222"] |
  .autoupdate.architecture["64bit"].url = [.autoupdate.architecture["64bit"].url, "https://getbusbar.com/download/busbar/v$version/$verison/extra.zip"]
' 'url under autoupdate.architecture.64bit contains an unresolved placeholder after expansion'
reject invalid-update-hash release-full '.autoupdate.hash = []' "autoupdate.hash must be an object"
hash_mode_error='autoupdate.hash.mode must be "extract" (or omitted): mode "download" uses trust-on-first-use instead of SHA256SUMS'
hash_url_error='autoupdate.hash.url must be an https:// URL ending in /SHA256SUMS after expansion'
reject invalid-update-hash-field release-full '.autoupdate.hash.mode = []' "$hash_mode_error"
reject update-hash-empty-object release-full '.autoupdate.hash = {}' "$hash_url_error"
accept update-hash-url-only release-full '.autoupdate.hash = {url: "$baseurl/SHA256SUMS"}'
accept update-hash-extract-mode release-full '.autoupdate.hash = {mode: "extract", url: "$baseurl/SHA256SUMS"}'
for mode in download json xpath rdf metalink fosshub sourceforge github extrat Extract Download; do
  reject "update-hash-mode-$mode" release-full \
    ".autoupdate.hash = {mode: \"$mode\", url: \"https://getbusbar.com/v\$version/SHA256SUMS\"}" "$hash_mode_error"
done
reject update-hash-json-selector release-full \
  '.autoupdate.hash = {mode: "json", url: "$baseurl/checksums.json", jsonpath: "$.sha256"}' "$hash_mode_error"
reject update-hash-xpath-selector release-full \
  '.autoupdate.hash = {mode: "xpath", url: "$baseurl/checksums.xml", xpath: "//sha256"}' "$hash_mode_error"
reject update-hash-extract-selector release-full \
  '.autoupdate.hash = {mode: "extract", url: "$baseurl/SHA256SUMS", regex: "^$sha256$"}' \
  'unknown field under autoupdate.hash: "regex"'
reject update-hash-architecture-mode release-full '.autoupdate.architecture["64bit"].hash = {mode: "download", url: "$baseurl/SHA256SUMS"}' \
  'autoupdate.architecture.64bit.hash.mode must be "extract"'
for selector in jsonpath jp xpath regex find; do
  reject "update-hash-extract-$selector" release-full ".autoupdate.hash.$selector = \"selector\"" \
    "unknown field under autoupdate.hash: \"$selector\""
done
reject update-hash-download-without-url release-full '.autoupdate.hash = {mode: "download"}' "$hash_mode_error"
reject update-hash-extract-without-url release-full '.autoupdate.hash = {mode: "extract"}' "$hash_url_error"
reject update-hash-non-sha256sums-url release-full '.autoupdate.hash = {url: "$url.sha256"}' "$hash_url_error"
sourceforge_update='.autoupdate.architecture["64bit"].url = "https://downloads.sourceforge.net/project/busbar/$version/busbar.zip"'
reject update-hash-sourceforge-auto release-full "$sourceforge_update | del(.autoupdate.hash)" \
  "autoupdate.hash automatically selects SourceForge SHA-1 hashing"
reject update-hash-sourceforge-download-mode release-full "$sourceforge_update"' | .autoupdate.hash = {mode: "download"}' \
  "$hash_mode_error"
unapproved_update_host="url under autoupdate.architecture.64bit must use an approved Busbar download host"
# A checksum URL suppresses automatic hashing; only the host allowlist still applies.
reject_generic update-hash-sourceforge-checksum-override release-full \
  "$sourceforge_update"' | .autoupdate.hash = {url: "$baseurl/SHA256SUMS"}' \
  "$unapproved_update_host" "automatically selects"
reject_generic update-hash-sourceforge-nonproject-url release-full '
  .autoupdate.architecture["64bit"].url = "https://sourceforge.net/busbar/$version/busbar.zip" |
  del(.autoupdate.hash)
' "$unapproved_update_host" "automatically selects"
for host in GitHub FossHub; do
  case "$host" in
    GitHub) url='https://github.com/GetBusbar/busbar/releases/download/$version/busbar.zip' ;;
    FossHub) url='https://www.fosshub.com/Busbar.html?dwl=busbar-$version.zip#/busbar.zip' ;;
  esac
  host_update=".autoupdate.architecture[\"64bit\"].url = \"$url\""
  reject "update-hash-$host-auto" release-full "$host_update | del(.autoupdate.hash)" \
    "autoupdate.hash automatically selects $host hashing"
  override='.autoupdate.hash.url = "$baseurl/SHA256SUMS"'
  case "$host" in
    GitHub) accept_generic "update-hash-$host-extract-override" release-full "$host_update | $override" ;;
    FossHub) reject_generic "update-hash-$host-extract-override" release-full "$host_update | $override" \
      "$unapproved_update_host" "automatically selects" ;;
  esac
done
accept update-urls-literal-dollar release-full '
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/$/busbar-x86_64-pc-windows-msvc.zip" |
  .autoupdate.hash.url = "https://getbusbar.com/download/busbar/v$version/$/SHA256SUMS"
'
accept update-hash-extract-url release-full '
  .autoupdate.architecture["64bit"] |= (.hash = {mode: "extract", url: "$baseurl/SHA256SUMS"}) |
  del(.autoupdate.hash)
'
accept update-hash-root-url release-full '
  . + .architecture["64bit"] |
  .url |= sub("x86_64-pc-windows-msvc"; "windows") |
  .autoupdate.url = (.autoupdate.architecture["64bit"].url | sub("x86_64-pc-windows-msvc"; "windows")) |
  del(.architecture, .autoupdate.architecture) |
  .autoupdate.hash.url = "$baseurl/SHA256SUMS"
'
reject update-hash-http-template release-full '.autoupdate.hash.url = "http://getbusbar.com/$version/SHA256SUMS"' \
  "$hash_url_error"
reject update-hash-unresolved-template release-full '.autoupdate.hash.url = "$baseurl/$unknown/SHA256SUMS"' \
  "$hash_url_error with no unresolved placeholders"
reject update-hash-decoded-space release-full '
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/$version/busbar%20windows.zip" |
  .autoupdate.hash.url = "$baseurl/$basenameNoExt/SHA256SUMS"
' "$hash_url_error"
reject update-hash-second-download release-full '
  .architecture["64bit"] |= (.url = [.url, "https://getbusbar.com/extra.zip"] | .hash = [.hash, ("2" * 64)]) |
  .autoupdate.architecture["64bit"].url |= [., "https://getbusbar.com/$version/extra%20asset.zip"] |
  .autoupdate.hash.url = "$baseurl/$basenameNoExt/SHA256SUMS"
' "$hash_url_error"
reject update-hash-current-version release-full '
  .version = "6.0.0" |
  .autoupdate.hash.url = "https://getbusbar.com:6553$majorVersion/SHA256SUMS"
' "$hash_url_error"
github_update='.homepage = "https://github.com/busbar/busbar" | .checkver = "github" |
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/$version/$match1/busbar.zip"'
accept_generic github-update-match-one release-full "$github_update"
accept_generic github-object-update-match-one release-full "$github_update"' | .checkver = {github: .homepage}'
accept_generic github-object-replace-match-one release-full "$github_update"' | .checkver = {github: .homepage, replace: "$1"}'
reject github-object-replace-match-two release-full "$github_update"' | .checkver = {github: .homepage, replace: "$2"}' \
  'checkver.replace references nonexistent capture group "2"'
reject github-update-match-two release-full "$github_update"' |
  .autoupdate.architecture["64bit"].url |= sub("\\$match1"; "$match2")
' 'unresolved autoupdate placeholder $match2'
reject github-with-xpath release-full '
  .checkver = {github: "https://api.github.com/repos/GetBusbar/busbar/releases/latest", xpath: "/release/version"}
' "checkver.github cannot be combined with checkver.xpath"
reject github-with-url release-full '
  .checkver = {github: "https://github.com/GetBusbar/busbar", url: "https://getbusbar.com/download/busbar/latest.json"}
' "checkver.github cannot be combined with checkver.url"
reject xpath-variable release-full 'del(.checkver.jsonpath) | .checkver.xpath = "//release[@name = $release]/version"' "checkver.xpath must be a valid version extractor"
reject update-architecture-hash-with-root-hash release-full '
  . + .architecture["64bit"] | .architecture["64bit"] = {} |
  .autoupdate.url = .autoupdate.architecture["64bit"].url |
  .autoupdate.architecture["64bit"] = {hash: {mode: "download"}}
' "hash under autoupdate.architecture.64bit is ignored when the manifest has a root hash"
accept root-update-extract release-full '.extract_dir = "busbar-1.6.0" | .autoupdate.extract_dir = "busbar-$matchHead"'
reject root-update-extract-custom-capture release-full '
  .checkver = "v([0-9.]+)-(?<build>[A-Z])" |
  .extract_dir = "payload" | .autoupdate.extract_dir = "CO$matchBuild"
' "custom checkver captures are not allowed in extract_dir under autoupdate:"
reject arch-update-extract-custom-capture release-full '
  .checkver = "v([0-9.]+)-(?<build>[A-Z])" |
  .architecture["64bit"].extract_dir = "payload" |
  .autoupdate.architecture["64bit"].extract_dir = "CO$matchBuild"
' "custom checkver captures are not allowed in extract_dir under autoupdate.architecture.64bit:"
reject update-extract-build-metadata release-full '.extract_dir = "payload" | .autoupdate.extract_dir = "payload-$version"' \
  'unsafe path in extract_dir under autoupdate after expansion: "payload-1.7.0+build.1"'
reject reserved-expanded-update-extract release-full '.extract_dir = "busbar-1.6.0" | .autoupdate.extract_dir = "COM$majorVersion"' "unsafe path in extract_dir under autoupdate after expansion"
reject empty-build-update-extract release-full '.extract_dir = "payload" | .autoupdate.extract_dir = "payload.$buildVersion"' "unsafe path in extract_dir under autoupdate after expansion"
reject root-update-extract-with-override release-full '.extract_dir = "busbar-1.6.0" | .architecture["64bit"].extract_dir = "busbar-win-1.6.0" | .autoupdate.extract_dir = "busbar-$version"' "extract_dir under autoupdate conflicts with a manifest architecture extract_dir override"
accept arch-update-extract release-full '.architecture["64bit"].extract_dir = "busbar-1.6.0" | .autoupdate.architecture["64bit"].extract_dir = "busbar-$matchHead"'
arch_update_extract_with_root='.extract_dir = "busbar-1.6.0" | .architecture["64bit"].extract_dir = "busbar-win-1.6.0" | .autoupdate.architecture["64bit"].extract_dir = "busbar-win-$matchHead"'
accept arch-update-extract-with-root release-full "$arch_update_extract_with_root"
reject arch-update-extract-with-root-update release-full "$arch_update_extract_with_root"' | .autoupdate.extract_dir = "busbar-$version"' "extract_dir under autoupdate.architecture.64bit is ignored when autoupdate has a root extract_dir"
reject root-update-extract-count release-full '.extract_dir = ["bin", "doc"] | .autoupdate.extract_dir = "bin-$version"' "autoupdate extract_dir count does not match manifest extract_dir count under autoupdate"
reject arch-update-extract-count release-full '.architecture["64bit"].extract_dir = ["bin", "doc"] | .autoupdate.architecture["64bit"].extract_dir = ["bin-$version"]' "autoupdate extract_dir count does not match manifest extract_dir count under autoupdate.architecture.64bit"
reject root-update-extract-wrong-scope release-full '.architecture["64bit"].extract_dir = "busbar-1.6.0" | .autoupdate.extract_dir = "busbar-$version"' "extract_dir under autoupdate requires extract_dir at the corresponding manifest scope"
reject arch-update-extract-wrong-scope release-full '.extract_dir = "busbar-1.6.0" | .autoupdate.architecture["64bit"].extract_dir = "busbar-$version"' "extract_dir under autoupdate.architecture.64bit requires extract_dir at the corresponding manifest scope"
reject invalid-update-url release-full '.autoupdate.architecture["64bit"].url |= sub("https"; "http")' "url under autoupdate.architecture.64bit must be an https:// URL"

reject reserved-alias toplevel '.bin = [["busbar.exe", "cOn"], ["busbar.exe", "Lpt9.txt"]]' "reserved Windows device name in bin alias:"
expect_fail reserved-alias 'reserved Windows device name in bin alias: "Lpt9.txt"' "$work"
expect_fail reserved-alias 'reserved Windows device name in bin alias: "cOn"' "$work"
reject missing-update-hash-getbusbar release-full 'del(.autoupdate.hash)' "autoupdate.hash requires a SHA256SUMS hash URL"
reject off-host-update-hash-url release-full '.autoupdate.hash.url = "https://attacker.example/v$version/SHA256SUMS"' "autoupdate.hash.url must use an approved Busbar download host"
reject pinned-update-hash-url release-full '.autoupdate.hash.url = "https://getbusbar.com/download/busbar/v1.6.0/SHA256SUMS"' \
  'autoupdate.hash.url contains hardcoded version "1.6.0"'
reject latest-update-hash-url release-full '.autoupdate.hash.url = "https://getbusbar.com/download/busbar/latest/SHA256SUMS"' \
  'autoupdate.hash.url must reference the release version after expansion: "https://getbusbar.com/download/busbar/latest/SHA256SUMS"'
reject arch-latest-update-hash-url release-full '
  .autoupdate.architecture["64bit"].hash = {url: "https://getbusbar.com/download/busbar/latest/SHA256SUMS"} | del(.autoupdate.hash)
' 'autoupdate.architecture.64bit.hash.url must reference the release version after expansion'
for disguise in '#' '?'; do
  case "$disguise" in '#') name=fragment ;; *) name=query ;; esac
  reject "update-hash-$name-disguise" release-full '
    .autoupdate.hash.url = "https://getbusbar.com/download/busbar/v$version/busbar-x86_64-pc-windows-msvc.zip'"$disguise"'/SHA256SUMS"
  ' 'autoupdate.hash.url must not contain a query or fragment: "https://getbusbar.com/download/busbar/v'
done
reject license-terminal-controls release-full '.license = "MIT\u001b]8;;https://evil.example/\u0007click\u001b]8;;\u0007"' \
  "license contains disallowed control characters"
reject license-identifier-terminal-controls release-full '.license = {identifier: "MIT\u001b[2J"}' \
  "license.identifier contains disallowed control characters"
accept license-identifier-plain release-full '.license = {identifier: "Apache-2.0", url: "https://www.apache.org/licenses/LICENSE-2.0"}'
reject reserved-shim toplevel '.bin = "bin/COM1.busbar.exe"' "reserved Windows device name in bin:"
reject reserved-bin-directory toplevel '.bin = "CON/busbar.exe"' "reserved Windows device name in bin:"
reject reserved-extract-directory toplevel '.extract_dir = "NUL"' "unsafe path in extract_dir"
reject overlong-download-leaf toplevel '.url = ("https://getbusbar.com/" + ("a" * 256))' "invalid Windows download destination filename"
reject overlong-relative-segment toplevel '.extract_dir = ("sub/" + ("a" * 256) + "/bin")' "unsafe path in extract_dir"
reject overlong-implicit-shim toplevel '.bin = (("a" * 251) + ".exe")' "bin shim filename exceeds 255 characters"
reject empty-implicit-shim toplevel '.bin = ".exe"' "empty derived bin shim name"
accept dot-exe-explicit-shim toplevel '.bin = [[".exe", "busbar"]]'
reject overlong-explicit-shim toplevel '.bin = [["busbar.exe", (("a" * 247) + ".exe")]]' "bin shim filename exceeds 255 characters"
accept max-length-components toplevel '.extract_dir = ("a" * 255) | .bin = ["busbar.exe", (("a" * 250) + ".exe")]'
reject reserved-nested-extract-directory toplevel '.extract_dir = "sub/prn.txt"' "unsafe path in extract_dir"
reject reserved-update-extract-directory release-full '.autoupdate.extract_dir = "NUL/$version"' "unsafe path in extract_dir under autoupdate"
reject reserved-update-extract-stem release-full '.autoupdate.extract_dir = "sub/NUL.$version"' "unsafe path in extract_dir under autoupdate"
accept non-reserved-shim toplevel '.bin = ["busbar.exe", ["bin/COM10.exe", "AUXiliary"]]'
reject duplicate-shim-target toplevel '.bin = ["bin/busbar.exe", "tools/busbar.exe"]' "duplicate bin shim name"
reject duplicate-shim-alias toplevel '.bin = ["bin/busbar.exe", ["tools/other.exe", "Busbar"]]' "duplicate bin shim name"
accept override-shim-architecture release-full '.architecture["64bit"].bin = ["busbar.exe", ["tools/other.exe", "Busbar.EXE"]]'
accept distinct-shim-architecture release-full '.architecture["64bit"].bin = ["bin/busbar.exe", ["tools/other.exe", "Busbar.EXE"]]'
reject duplicate-explicit-shim-extension toplevel '.bin = ["busbar.exe.exe", ["other.exe", "busbar.exe"]]' "duplicate bin shim name"
reject trailing-dot-bin toplevel '.bin = "payload./busbar.exe"' "unsafe path in bin"
reject trailing-dot-alias toplevel '.bin = [["busbar.exe", "busbar."]]' "unsafe bin alias"
reject trailing-space-alias toplevel '.bin = [["busbar.exe", "busbar "]]' "unsafe bin alias"
reject trailing-dot-extract toplevel '.extract_dir = "sub/dir."' "unsafe path in extract_dir"
reject trailing-space-extract toplevel '.extract_dir = "sub /dir"' "unsafe path in extract_dir"
reject trailing-dot-update-extract release-full '.extract_dir = "payload" | .autoupdate.extract_dir = "payload-$version."' "unsafe path in extract_dir under autoupdate"
reject trailing-dot-arch-update-extract release-full '.architecture["64bit"].extract_dir = "payload" | .autoupdate.architecture["64bit"].extract_dir = "payload./$version"' "unsafe path in extract_dir under autoupdate.architecture.64bit"
reject empty-dns-label toplevel '.url = "https://getbusbar..com/busbar.zip"' "url (top level, no architecture block) must be an https:// URL"
reject invalid-download-device toplevel '.url = "https://getbusbar.com/aux.zip"' "invalid Windows download destination filename"
reject invalid-download-superscript-device toplevel '.url = "https://getbusbar.com/COM\u00b9.zip"' 'invalid Windows download destination filename (top level, no architecture block): reserved Windows device name "com¹.zip"'
reject invalid-download-non-ascii toplevel '.url = ["https://getbusbar.com/\u00c9.zip", "https://getbusbar.com/\u00e9.zip"] | .hash = [.hash, ("2" * 64)]' 'non-ASCII download destination filename (top level, no architecture block): "É.zip"'
expect_fail invalid-download-non-ascii 'non-ASCII download destination filename (top level, no architecture block): "é.zip"' "$work"
reject invalid-download-rename-device toplevel '.url = ["https://getbusbar.com/a.zip#/nul.zip"] | .hash = [.hash]' "invalid Windows download destination filename"
reject invalid-download-empty-leaf toplevel '.url = "https://getbusbar.com/a.zip#/"' "invalid Windows download destination filename"
reject invalid-download-trailing-dot toplevel '.url = "https://getbusbar.com/a.zip."' "invalid Windows download destination filename"
reject invalid-download-illegal-char toplevel '.url = "https://getbusbar.com/a.zip#/a*b.zip"' "invalid Windows download destination filename"
reject invalid-download-wildcard toplevel '.url = "https://getbusbar.com/a.zip#/busbar[win].zip"' "invalid Windows download destination filename"
reject duplicate-legacy-cache-key toplevel '.url = ["https://getbusbar.com/a/b.zip", "https://getbusbar.com/a_b.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate Scoop legacy cache key"
reject duplicate-fresh-cache-key toplevel '
  .url = ["https://getbusbar.com/download/17091/readme-17091.txt", "https://getbusbar.com/download/31760/readme-31760.txt"] |
  .hash = [.hash, ("2" * 64)]
' "duplicate Scoop fresh cache key (top level, no architecture block): 9df4efe.txt"
reject duplicate-download-filename toplevel '.url = ["https://getbusbar.com/a/bundle.zip?x=1", "https://getbusbar.com/b/BUNDLE.ZIP"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject duplicate-download-rename toplevel '.url = ["https://getbusbar.com/a.zip#/same.zip", "https://getbusbar.com/b.zip#/SAME.ZIP"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject duplicate-download-rename-query toplevel '.url = ["https://getbusbar.com/a.zip#/bundle.zip?source=cdn", "https://getbusbar.com/bundle.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject duplicate-download-query-rename toplevel '.url = ["https://getbusbar.com/a.zip?q=1#/bundle.zip", "https://getbusbar.com/bundle.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject duplicate-download-query-fragment toplevel '.url = ["https://getbusbar.com/a.zip?q=1#frag", "https://getbusbar.com/a.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
reject duplicate-download-query-leaf toplevel '.url = ["https://getbusbar.com/a.zip?path=/bundle.zip", "https://getbusbar.com/bundle.zip"] | .hash = [.hash, ("2" * 64)]' "duplicate download destination filename"
accept distinct-download-renames toplevel '.url = ["https://getbusbar.com/a/bundle.zip#/a.zip", "https://getbusbar.com/b/bundle.zip#/b.zip"] | .hash = [.hash, ("2" * 64)]'
reject duplicate-fresh-cache-key-with-rename toplevel '
  .url = ["https://getbusbar.com/bundle#1.zip", "https://getbusbar.com/bundle#2.ZIP"] | .hash = [.hash, ("2" * 64)]
' "duplicate Scoop fresh cache key"
accept distinct-fresh-cache-extensions toplevel '.url = ["https://getbusbar.com/download/17091/readme-17091.txt#1.zip", "https://getbusbar.com/download/31760/readme-31760.txt#2.txt"] | .hash = [.hash, ("2" * 64)]'

fixture many-errors toplevel '.extract_dir = [range(0; 60) | ("bad\n" + tostring + ("x" * 1000))]'
expect_fail many-errors "... (11 additional errors omitted)" "$work"
if printf '%s\n' "$out" | PREFIX="$work/many-errors/busbar.json: " awk '
  index($0, ENVIRON["PREFIX"]) == 1 {
    count++
    if (length(substr($0, length(ENVIRON["PREFIX"]) + 1)) > 200) overlong = 1
  }
  END { exit !(count == 51 && !overlong) }
'; then
  echo "ok: manifest diagnostics are bounded"
else
  echo "FAIL: manifest diagnostics must be bounded"
  fail=1
fi

# Audit regression checks: custom captures in hash.url, $matchHead_win, C1 URL controls,
# URL array/length bounds, and empty/fragment-only URL diagnostics.
reject update-hash-custom-capture-root release-full '
  .checkver.regex = "(?<channel>stable)/v([0-9.]+)" |
  .autoupdate.hash.url = "https://getbusbar.com/releases/$matchChannel/$version/SHA256SUMS"
' "autoupdate.hash.url must not depend on custom checkver captures"
reject update-hash-custom-capture-arch release-full '
  .checkver.regex = "(?<channel>stable)/v([0-9.]+)" |
  del(.autoupdate.hash) |
  .autoupdate.architecture["64bit"].hash = {url: "https://getbusbar.com/releases/$matchChannel/$version/SHA256SUMS"}
' "autoupdate.architecture.64bit.hash.url must not depend on custom checkver captures"
accept busbar-matchhead-suffix-url release-full '
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/$matchHead_win/busbar-x86_64-pc-windows-msvc.zip"
'
accept busbar-matchhead-suffix-extract release-full '
  .extract_dir = "busbar-1.6.0" |
  .autoupdate.extract_dir = "busbar-$matchHead_win"
'
reject homepage-c1-control toplevel '.homepage = "https://getbusbar.com/\u009b2J"' "homepage must be an https:// URL"
reject license-url-c1-control toplevel '.license = {identifier: "MIT", url: "https://getbusbar.com/\u009b2J"}' "license.url must be an https:// URL"
reject homepage-unicode-separator toplevel '.homepage = "https://getbusbar.com/\u2028path"' "homepage must be an https:// URL"
reject license-url-unicode-separator toplevel '.license = {identifier: "MIT", url: "https://getbusbar.com/\u2029path"}' "license.url must be an https:// URL"
reject url-array-too-many toplevel '
  .hash as $h |
  .url = [range(0; 17) | "https://getbusbar.com/file-\(.).zip"] |
  .hash = [range(0; 17) | $h]
' "url (top level, no architecture block) must not contain more than 16 entries"
reject autoupdate-url-array-too-many release-full '
  .autoupdate.architecture["64bit"].url = [range(0; 17) | "https://getbusbar.com/$version/file-\(.).zip"]
' "url under autoupdate.architecture.64bit must not contain more than 16 entries"
reject overlong-dense-url toplevel '
  .url = "https://getbusbar.com/" + ("a/" * 1500) + "busbar.zip"
' "url (top level, no architecture block) exceeds maximum length of 2048 characters"
reject overlong-dense-update-url release-full '
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/$version/" + ("a/" * 1500) + "busbar.zip"
' "url under autoupdate.architecture.64bit exceeds maximum length of 2048 characters"
reject overlong-update-hash-url release-full '
  .autoupdate.hash.url = "https://getbusbar.com/$version/" + ("a/" * 1500) + "SHA256SUMS"
' "autoupdate.hash.url exceeds maximum length of 2048 characters"
reject release-empty-arch-url-string release-full '.architecture["64bit"].url = ""' "missing url under architecture.64bit"
reject release-empty-arch-url-array release-full '.architecture["64bit"].url = [""]' "url under architecture.64bit must be an https:// URL"
reject update-hash-fragment-only release-full '.autoupdate.hash.url = "#/SHA256SUMS"' "autoupdate.hash.url must be an https:// URL ending in /SHA256SUMS after expansion"

policy="$root/scripts/check-ci-policy.sh"
ci="$root/tests/fixtures/ci"
expect_policy_usage_error() {
  status=0
  sh "$policy" "$@" > "$work/policy-usage.log" 2>&1 || status=$?
  if [ "$status" -ne 2 ]; then
    echo "FAIL: expected CI policy usage error for $* (got $status)"
    fail=1
  fi
}
expect_policy_usage_error --require-tag= "$ci/allowed-tags.yml"
expect_policy_usage_error --require-tag "" "$ci/allowed-tags.yml"
expect_policy_usage_error "$ci/allowed-tags.yml" "$ci/held-mirror.yml"
expect_policy_usage_error ""

{ printf '\357\273\277' && cat "$ci/allowed-tags.yml"; } > "$work/allowed-tags-bom.yml" || exit 1
sed 's/^workflow:/workflow :/' "$ci/allowed-tags.yml" > "$work/allowed-tags-spaced-workflow.yml" || exit 1
for config in "$root/.gitlab-ci.yml" "$ci/held-mirror.yml" "$ci/allowed-tags.yml" "$work/allowed-tags-bom.yml" "$work/allowed-tags-spaced-workflow.yml"; do
  if out=$(sh "$policy" "$config" 2>&1); then
    echo "ok: CI policy accepts ${config##*/}"
  else
    echo "FAIL: CI policy refused $config: $out"
    fail=1
  fi
done

expect_policy_fail() {
  if out=$(sh "$policy" "$1" 2>&1) ||
    ! printf '%s\n' "$out" | FILE="$1" MESSAGE="$2" awk '
      index($0, ENVIRON["FILE"] ":") == 1 && index($0, ": " ENVIRON["MESSAGE"]) { found=1 }
      END { exit !found }
    '; then
    echo "FAIL: CI policy must refuse $1 ($2): $out"
    fail=1
  fi
}
policy_job() {
  cat "$ci/allowed-tags.yml" > "$work/$1.yml" || exit 1
  { printf '\naudit-example:\n'; cat; } >> "$work/$1.yml" || exit 1
  expect_policy_fail "$work/$1.yml" "$2"
}
policy_default() {
  cat "$ci/allowed-tags.yml" > "$work/$1.yml" || exit 1
  { printf '\ndefault:\n'; cat; } >> "$work/$1.yml" || exit 1
  expect_policy_fail "$work/$1.yml" "$2"
}

cat "$ci/allowed-tags.yml" > "$work/quoted-flow-value.yml" || exit 1
cat "$ci/allowed-tags.yml" > "$work/policy-key-job-names.yml" || exit 1
for job in timeout retry tags; do
  cat >> "$work/policy-key-job-names.yml" <<EOF_YAML || exit 1

$job:
  script: [true]
  timeout: 3h
  tags: [busbar]
  retry: 0
EOF_YAML
done
if ! out=$(sh "$policy" "$work/policy-key-job-names.yml" 2>&1); then
  echo "FAIL: CI policy must accept jobs named timeout, retry, and tags: $out"
  fail=1
fi
cat >> "$work/quoted-flow-value.yml" <<'EOF_YAML' || exit 1

audit-example:
  timeout: 3h
  tags: [busbar]
  artifacts: { paths: ["logs/build retry: notes.txt"] }

multiline-example:
  timeout: 3h
  tags: [busbar]
  artifacts: { paths: ["logs/build
    retry: notes.txt"] }

plain-apostrophe-flow:
  artifacts: { paths: [logs/team's-build.log] }
  timeout: 3h
  tags: [busbar]

plain-apostrophe-multiline-comment:
  artifacts: {
    paths: [logs/team's-build.log] # [
  }
  timeout: 3h
  tags: [busbar]
EOF_YAML
if ! out=$(sh "$policy" "$work/quoted-flow-value.yml" 2>&1); then
  echo "FAIL: CI policy must accept quoted flow values containing policy keywords: $out"
  fail=1
fi
cat "$ci/allowed-tags.yml" > "$work/multiline-quoted-script.yml" || exit 1
cat >> "$work/multiline-quoted-script.yml" <<'EOF_YAML' || exit 1

audit-example:
  script:
    - 'echo
    timeout: 1h
      it''s still inside the scalar
      tags: [native]
      rules: { retry: 2 }' # end of command
    - "echo \"hello\" \\
      # still inside the scalar
      escaped newline \
      timeout: 1h
      tags: [native]
      rules: { retry: 2 }"  # end of command
    - |
      echo 'literal block scalar
      timeout: 1h
  timeout: 3h
  tags: [busbar]
EOF_YAML
if ! out=$(sh "$policy" "$work/multiline-quoted-script.yml" 2>&1); then
  echo "FAIL: CI policy must accept multiline quoted script items: $out"
  fail=1
fi
policy_job quote-then-real-timeout "timeout must be written in hours and be at least 3h" <<'EOF_YAML'
  script:
    - 'echo
      timeout: 3h' # end of command
  timeout: 1h
  tags: [busbar]
EOF_YAML
policy_job quoted-lookalike-tags "job must declare an explicit non-empty tags list" <<'EOF_YAML'
  timeout: 3h
  script:
    - "echo
      tags: [busbar]"
EOF_YAML
policy_job unterminated-quote-before-field "unterminated multiline quoted YAML scalar" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  script:
    - 'echo
      timeout: 1h
  retry: 0
EOF_YAML
policy_job unterminated-quote-at-eof "unterminated multiline quoted YAML scalar" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  script:
    - "echo
      rules: { retry: 2 }
EOF_YAML
policy_job malformed-quote-ending "unexpected content after multiline quoted YAML scalar" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  script:
    - 'echo
      timeout: 1h
  'retry': 2
EOF_YAML
policy_job flow-policy-key "CI policy fields must use block mappings" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  rules: { nested: {
    retry: 2
  } }
EOF_YAML

# Node properties and line breaks before a flow mapping must not hide its policy keys.
for mapping in \
  '.shared: !!map {retry: 2, timeout: 10m}' \
  '.shared: ! {retry: 2, timeout: 10m}' \
  '.shared: &x !!map {retry: 2, timeout: 10m}' \
  'default: !!map {retry: 2, timeout: 10m}' \
  'default:\n  {retry: 2, timeout: 10m}' \
  'default:\n{retry: 2, timeout: 10m}' \
  'default: !!map\n  {retry: 2, timeout: 10m}' \
  'default:\n  {\n    retry: 2\n  }' \
  '.shared:\n  nested: !!map {\n    retry: 2\n  }' \
  '.shared:\n  <<:\n    - {retry: 2, timeout: 10m}' \
  '.shared:\n  <<: [{retry: 2, timeout: 10m}]' \
  '.shared:\n  <<: [retry: 2]' \
  '.shared:\n  "<<": !!seq [{retry: 2}]' \
  '.shared:\n  <<: [\n    {retry: 2}\n  ]' \
  '.shared:\n  <<:\n    [{retry: 2}]' \
  '.shared:\n  <<: &merged\n    [{retry: 2}]' \
  '.shared:\n  <<: &merged\n    - {retry: 2}' \
  '.shared:\n  <<:\n    [\n      {\n        retry: 2}\n    ]' \
  '.shared:\n  <<:\n  -\n    {retry: 2}' \
  '.shared:\n  <<: [*base_runners, {retry: 2}]' \
  '.shared:\n  spaced key: &merged {retry: 2}' \
  '.shared:\n  nested: &merged {<<: *base_runners}'; do
  { cat "$ci/allowed-tags.yml" && printf "\n$mapping\n"; } > "$work/hidden-flow-policy.yml" || exit 1
  expect_policy_fail "$work/hidden-flow-policy.yml" "CI policy fields must use block mappings"
done
# Variables and matrices may hold any key, so an alias must not merge them into policy mappings.
for source in \
  '  variables: &unchecked {retry: 2}' \
  '  variables: &unchecked\n    retry: 2' \
  '  variables:\n    NESTED: &unchecked {retry: 2}' \
  '  parallel: &unchecked {matrix: [{A: [b]}], retry: 2}' \
  '  parallel: &unchecked\n    {matrix: [{A: [b]}], retry: 2}' \
  '  parallel:\n    matrix: &entries\n      - &unchecked {retry: 2}' \
  '  rules: &entries\n    - &unchecked {retry: 2}'; do
  {
    cat "$ci/allowed-tags.yml" &&
      printf "\nsource:\n  timeout: 3h\n  tags: [busbar]\n$source\n" &&
      printf 'target:\n  timeout: 3h\n  tags: [busbar]\n  <<: *unchecked\n'
  } > "$work/unchecked-alias.yml" || exit 1
  expect_policy_fail "$work/unchecked-alias.yml" "aliases must not reuse unchecked mappings as CI policy fields"
done
for target in \
  '.shared:\n  <<: [*unchecked]' \
  '.shared:\n  <<: [\n    *unchecked\n  ]' \
  '.shared:\n  <<:\n    - *unchecked' \
  '.shared:\n  <<:\n    *unchecked' \
  '.shared: *unchecked' \
  '.shared:\n  *unchecked' \
  'default: *unchecked'; do
  {
    cat "$ci/allowed-tags.yml" &&
      printf '\nsource:\n  timeout: 3h\n  tags: [busbar]\n  variables: &unchecked {retry: 2}\n' &&
      printf "$target\n"
  } > "$work/unchecked-alias.yml" || exit 1
  expect_policy_fail "$work/unchecked-alias.yml" "aliases must not reuse unchecked mappings as CI policy fields"
done
cat "$ci/allowed-tags.yml" > "$work/allowed-merges.yml" || exit 1
cat >> "$work/allowed-merges.yml" <<'EOF_YAML' || exit 1

.interruptible: &interruptible
  interruptible: true
.stage: &stage
  stage: check

variables-source:
  timeout: 3h
  tags: [busbar]
  variables: &shared {retry: "2"}
  parallel: &matrix
    matrix:
      - RUST: [stable]

variables-alias:
  timeout: 3h
  tags: [busbar]
  variables: *shared
  parallel: *matrix

variables-alias-line:
  timeout: 3h
  tags: [busbar]
  variables:
    *shared

variables-merge:
  timeout: 3h
  tags: [busbar]
  variables:
    <<: *shared
    GIT_DEPTH: "1"

variables-merge-list:
  timeout: 3h
  tags: [busbar]
  variables:
    <<:
      - *shared

job-merge:
  <<: *interruptible
  timeout: 3h
  tags: [busbar]

job-merge-flow:
  <<: [
    *interruptible, # first
    *stage
  ]
  timeout: 3h
  tags: [busbar]
  artifacts: {paths: [logs]}

job-merge-block:
  <<:
    - *interruptible
    - *stage
  timeout: 3h
  tags: [busbar]

job-merge-mapping:
  <<:
    environment: {name: qa}
    rules:
      - {when: always}
  timeout: 3h
  tags: [busbar]
EOF_YAML
if ! out=$(sh "$policy" "$work/allowed-merges.yml" 2>&1); then
  echo "FAIL: CI policy must accept merges of checked mappings and variables: $out"
  fail=1
fi
cat "$ci/allowed-tags.yml" > "$work/flow-variable-keywords.yml" || exit 1
cat >> "$work/flow-variable-keywords.yml" <<'EOF_YAML' || exit 1

tagged-variables:
  timeout: 3h
  tags: [busbar]
  variables: !!map {timeout: "30s"}
  script: echo ok

anchored-variables:
  timeout: 3h
  tags: [busbar]
  variables: &shared_variables !!map {timeout: "30s"}
  script: echo ok

standalone-variables:
  timeout: 3h
  tags: [busbar]
  variables:
    {timeout: "30s", tags: "nix"}
  script: echo ok

standalone-matrix:
  timeout: 3h
  tags: [busbar]
  parallel:
    matrix:
      - {timeout: ["30s"], tags: ["a"]}
      - {
          retry: ["1"]
        }
  script: echo ok

standalone-parallel:
  timeout: 3h
  tags: [busbar]
  parallel:
    {matrix: [{timeout: ["30s"], retry: ["1"]}]}
  script: echo ok

tagged-parallel:
  timeout: 3h
  tags: [busbar]
  parallel: !!map {matrix: [{timeout: ["30s"], retry: ["1"]}]}
  script: echo ok
EOF_YAML
if ! out=$(sh "$policy" "$work/flow-variable-keywords.yml" 2>&1); then
  echo "FAIL: CI policy must accept policy keywords in flow-form variables and matrices: $out"
  fail=1
fi

for retry in '2' '{ max: 2 }' '{ when: [] }' '{}'; do
  policy_job retry-without-reasons "enabled retry requires a nonempty allowlisted retry.when list" <<EOF_YAML
  timeout: 3h
  tags: [busbar]
  retry: $retry
EOF_YAML
done
policy_job retry-max-too-high "retry.max must be 0, 1, or 2" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry: { max: 3, when: [runner_system_failure] }
EOF_YAML
policy_job merge-after-tags "YAML merge key << must appear before other job keys" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  <<: *base
EOF_YAML
cat "$ci/allowed-tags.yml" > "$work/workflow-merge.yml" || exit 1
cat >> "$work/workflow-merge.yml" <<'EOF_YAML' || exit 1
.wf: &wf
  rules:
    - when: always
EOF_YAML
awk '{ print } /^workflow:/ { print "  <<: *wf" }' "$work/workflow-merge.yml" > "$work/workflow-merge-bad.yml"
expect_policy_fail "$work/workflow-merge-bad.yml" "YAML merge key << is not allowed in workflow"
cat "$ci/allowed-tags.yml" > "$work/dup-workflow-anchor.yml" || exit 1
cat >> "$work/dup-workflow-anchor.yml" <<'EOF_YAML' || exit 1
workflow: &wf
  rules:
    - when: always
EOF_YAML
expect_policy_fail "$work/dup-workflow-anchor.yml" "duplicate workflow mapping"
cat "$ci/allowed-tags.yml" > "$work/job-named-spec.yml" || exit 1
cat >> "$work/job-named-spec.yml" <<'EOF_YAML' || exit 1
spec:
  script: echo ok
EOF_YAML
expect_policy_fail "$work/job-named-spec.yml" "job must declare an explicit timeout of at least 3h"
cat "$ci/allowed-tags.yml" > "$work/multi-doc.yml" || exit 1
cat >> "$work/multi-doc.yml" <<'EOF_YAML' || exit 1
---
extra:
  timeout: 3h
  tags: [busbar]
  script: echo ok
EOF_YAML
expect_policy_fail "$work/multi-doc.yml" "multiple YAML documents are not allowed in CI config"
cat "$ci/allowed-tags.yml" > "$work/flow-skip-triggers.yml" || exit 1
cat >> "$work/flow-skip-triggers.yml" <<'EOF_YAML' || exit 1
trigger-job:
  timeout: 3h
  tags: [busbar]
  script:
    - echo:[
    - >
      [ "$c" = "[" ]
    - &s [a]#c
bad-after:
  timeout: 5m
  tags: [native-protected]
  script: echo bad
EOF_YAML
expect_policy_fail "$work/flow-skip-triggers.yml" "retired protected runner tag native-protected"
cat "$ci/allowed-tags.yml" > "$work/anchored-matrix-suffix.yml" || exit 1
cat >> "$work/anchored-matrix-suffix.yml" <<'EOF_YAML' || exit 1
anchored-matrix:
  timeout: 3h
  tags: [busbar]
  parallel:
    matrix: &m
      - BUSBAR_POOL_SUFFIX: ["x"]
  script: echo ok
EOF_YAML
expect_policy_fail "$work/anchored-matrix-suffix.yml" "BUSBAR_POOL_SUFFIX is retired and forbidden"
cat "$ci/allowed-tags.yml" > "$work/anchored-script-multiline.yml" || exit 1
cat >> "$work/anchored-script-multiline.yml" <<'EOF_YAML' || exit 1
anchored-script:
  timeout: 3h
  tags: [busbar]
  script: &s
    - echo first
      second
EOF_YAML
if ! out=$(sh "$policy" "$work/anchored-script-multiline.yml" 2>&1); then
  echo "FAIL: CI policy must accept harmless anchored multiline script list: $out"
  fail=1
fi
policy_job retry-flow-exit-codes "retry.exit_codes is forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry: { max: 2, when: [runner_system_failure], exit_codes: [1] }
EOF_YAML
policy_job retry-disabled-block-exit-codes "retry.exit_codes is forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry:
    max: 0
    "exit_codes": [1]
EOF_YAML
policy_job retry-flow-mapping "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry: { max: 2, when: [runner_system_failure, stuck_or_timeout_failure] }
EOF_YAML
policy_job retry-flow-list "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry:
    max: 2
    when: [runner_system_failure, always]
EOF_YAML
policy_job retry-block-list "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry:
    max: 2
    when:
      - scheduler_failure
      - "script_failure"
EOF_YAML
policy_job retry-null-block-item "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry:
    max: 2
    when:
      - scheduler_failure
      -
EOF_YAML
policy_default default-retired-tag "retired protected runner tag" <<'EOF_YAML'
  tags: [nix-protected]
EOF_YAML
policy_default default-retry-when "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  retry: { max: 2, when: [script_failure] }
EOF_YAML
policy_default default-short-timeout "timeout must be written in hours and be at least 3h" <<'EOF_YAML'
  timeout: 1h
EOF_YAML
policy_job retry-multiline-flow "retry.when allows only runner_system_failure and scheduler_failure" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  retry: {
    max: 2,
    when: [
      scheduler_failure,
      stuck_or_timeout_failure
    ]
  }
EOF_YAML

cat "$ci/allowed-tags.yml" > "$work/allowed-retry.yml" || exit 1
cat >> "$work/allowed-retry.yml" <<'EOF_YAML'

allowed-retry:
  timeout: 3h
  tags: [busbar]
  retry:
    max: 2
    when:
      - runner_system_failure
      - "scheduler_failure"
disabled-scalar-retry:
  timeout: 3h
  tags: [busbar]
  retry: 0
disabled-flow-retry:
  timeout: 3h
  tags: [busbar]
  retry: { max: 0 }
disabled-block-retry:
  timeout: 3h
  tags: [busbar]
  retry:
    max: 0
retry-without-max:
  timeout: 3h
  tags: [busbar]
  retry: { when: [runner_system_failure] }
EOF_YAML
if ! out=$(sh "$policy" "$work/allowed-retry.yml" 2>&1); then
  echo "FAIL: CI policy refused approved retry reasons: $out"
  fail=1
fi

for duration in 'one hour' "'30 minutes'" '"2h"' '3h30m' '3h extra'; do
  policy_job short-timeout "timeout must be written in hours and be at least 3h" <<EOF_TIMEOUT
  "timeout": $duration
EOF_TIMEOUT
done
policy_job quoted-timeout "timeout must be written in hours and be at least 3h" <<'EOF_YAML'
  'timeout': 2h
EOF_YAML
policy_job missing-timeout "job must declare an explicit timeout" <<'EOF_YAML'
  script: echo ok
EOF_YAML
policy_job nested-timeout "job must declare an explicit timeout" <<'EOF_YAML'
  variables:
    timeout: 3h
  script: echo ok
EOF_YAML
policy_job missing-tags "job must declare an explicit non-empty tags list" <<'EOF_YAML'
  timeout: 3h
  variables:
    tags: "nix"
  script: echo ok
EOF_YAML
policy_job empty-tags "runner tag list must be non-empty" <<'EOF_YAML'
  timeout: 3h
  tags: []
  script: echo ok
EOF_YAML
policy_job scalar-tags "tags must be a runner tag list" <<'EOF_YAML'
  timeout: 3h
  tags: block
  script: echo ok
EOF_YAML
for scalar in true false null '~' 123 1.5; do
  policy_job non-string-tag "runner tags must be strings" <<EOF_YAML
  timeout: 3h
  tags: [$scalar]
  script: echo ok
EOF_YAML
done
cat "$ci/allowed-tags.yml" > "$work/variable-keywords.yml" || exit 1
cat >> "$work/variable-keywords.yml" <<'EOF_YAML'

audit-example:
  timeout: 3h
  tags: [nix, "true", "123"]
  variables:
    timeout: "30s"
    tags: "nix"
  rules:
    - if: '$CI_COMMIT_BRANCH'
      variables:
        timeout: "30s"
        tags: "nix"
    - if: '$CI_COMMIT_TAG'
      variables: {timeout: "30s", tags: "nix", example: "back\\slash"}
  script:
    - 'echo "BUSBAR_POOL_SUFFIX: configured"'
    - 'echo "{&label: value}"'
    - ["echo BUSBAR_POOL_SUFFIX: configured"]
EOF_YAML
if ! out=$(sh "$policy" "$work/variable-keywords.yml" 2>&1); then
  echo "FAIL: job and rule variable keywords and quoted script text must be accepted: $out"
  fail=1
fi
cat "$ci/allowed-tags.yml" > "$work/matrix-keywords.yml" || exit 1
cat >> "$work/matrix-keywords.yml" <<'EOF_YAML'

matrix-example:
  timeout: 3h
  parallel:
    matrix:
      - timeout: ["30s", "60s"]
        tags: ["a", "b"]
        retry: ["1", "2"]
  tags: [busbar]
  retry: 0
  script: echo ok

matrix-flow-example:
  timeout: 3h
  parallel: { matrix: [{ timeout: ["30s", "60s"], tags: ["a", "b"], retry: ["1", "2"] }] }
  tags: [busbar]
  retry: 0
  script: echo ok
EOF_YAML
if ! out=$(sh "$policy" "$work/matrix-keywords.yml" 2>&1); then
  echo "FAIL: CI policy must accept matrix variables named timeout, tags, and retry: $out"
  fail=1
fi
policy_job matrix-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [busbar]
  parallel:
    matrix:
      - BUSBAR_POOL_SUFFIX: [""]
EOF_YAML
policy_job flow-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  variables: {BUSBAR_POOL_SUFFIX: ""}
EOF_YAML
policy_job multiline-flow-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  variables: {example: "BUSBAR_POOL_SUFFIX: configured",
              "BUSBAR_POOL_SUFFIX": ""}
EOF_YAML
policy_job escaped-job-flow-suffix "escaped YAML keys are unsupported" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  variables: {"BUSBAR_POOL_SUFF\x49X": ""}
  script: echo ok
EOF_YAML
policy_job escaped-rule-flow-suffix "escaped YAML keys are unsupported" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  rules:
    - if: '$CI_COMMIT_BRANCH'
      variables: {
        OTHER: "a,b:c", "BUSBAR_POOL_SUFF\x49X": ""
      }
  script: echo ok
EOF_YAML
policy_job block-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  variables:
    BUSBAR_POOL_SUFFIX: ""
EOF_YAML
policy_job rule-block-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  rules:
    - if: '$CI_COMMIT_BRANCH'
      variables:
        BUSBAR_POOL_SUFFIX: ""
  script: echo ok
EOF_YAML
policy_job rule-flow-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  rules:
    - if: '$CI_COMMIT_BRANCH'
      variables: {BUSBAR_POOL_SUFFIX: ""}
  script: echo ok
EOF_YAML
policy_job flow-explicit-key "YAML mapping keys must not use tags, anchors, or explicit key syntax" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  variables: { ? BUSBAR_POOL_SUFFIX : -foo }
  script: echo ok
EOF_YAML
policy_job tagged-key "YAML mapping keys must not use tags, anchors" <<'EOF_YAML'
  !!str timeout: 3h
EOF_YAML
policy_job anchored-key "YAML mapping keys must not use tags, anchors" <<'EOF_YAML'
  timeout: 3h
  &k tags: [nix]
EOF_YAML
# An alias key resolves to the name its anchor holds, such as retry.
for aliased in '*r : 2' '*r: 2' 'environment: { *r : 2 }' 'environment: { name: qa, *r : 2 }'; do
  policy_job aliased-key "YAML mapping keys must not use tags, anchors" <<EOF_YAML
  timeout: 3h
  tags: [busbar]
  variables:
    K: &r retry
  $aliased
EOF_YAML
done
for indicator in '? timeout' '?: 3h'; do
  policy_job explicit-key "YAML mapping keys must not use tags, anchors, or explicit key syntax" <<EOF_YAML
  timeout: 3h
  tags: [nix]
  $indicator
EOF_YAML
done
policy_job flow-tags "retired protected runner tag nix-protected" <<'EOF_YAML'
  tags: ["nix-protected"]
EOF_YAML
policy_job quoted-tags "retired protected runner tag native-protected" <<'EOF_YAML'
  "tags": [nix, "native-protected"]
EOF_YAML
policy_job continued-tags "retired protected runner tag x86-protected" <<'EOF_YAML'
  'tags':
    [
      nix,
      'x86-protected'
    ]
EOF_YAML
policy_job block-tags "retired protected runner tag nix-protected" <<'EOF_YAML'
  tags:
    - "nix-protected"
EOF_YAML
policy_job suffix-tag "unsupported runner tag syntax" <<'EOF_YAML'
  timeout: 3h
  tags: ["nix${BUSBAR_POOL_SUFFIX}"]
EOF_YAML
policy_job null-block-tag "runner tags must be strings" <<'EOF_YAML'
  timeout: 3h
  tags:
    - busbar
    -
EOF_YAML
policy_job multiline-block-tag "multiline block-form runner tags are unsupported" <<'EOF_YAML'
  timeout: 3h
  tags:
    - build-farm
      east
EOF_YAML
policy_job anchored-tags "retired protected runner tag linux-protected" <<'EOF_YAML'
  tags: &runners ['linux-protected']
EOF_YAML
cat "$ci/allowed-tags.yml" > "$work/alias-tags.yml" || exit 1
cat >> "$work/alias-tags.yml" <<'EOF_YAML'
.shared-runners: &shared_runners [nix-protected]
audit-example:
  tags: *shared_runners
EOF_YAML
expect_policy_fail "$work/alias-tags.yml" "retired protected runner tag nix-protected"
cat "$ci/allowed-tags.yml" > "$work/duplicate-scalar-anchor.yml" || exit 1
cat >> "$work/duplicate-scalar-anchor.yml" <<'EOF_YAML'
.original-runner: &runner nix
.audit-runners: &audit_runners [*runner]
.replacement-runner: &runner linux
audit-example:
  timeout: 3h
  tags: *audit_runners
EOF_YAML
expect_policy_fail "$work/duplicate-scalar-anchor.yml" "duplicate YAML anchor &runner"
cp "$ci/allowed-tags.yml" "$work/config=review.yml" || exit 1
if ! out=$(cd "$work" && sh "$policy" config=review.yml 2>&1); then
  echo "FAIL: CI policy must read a relative filename containing an equals sign: $out"
  fail=1
fi
{
  cat "$ci/allowed-tags.yml"
  cat <<'EOF_YAML'

audit-example:
  timeout: 3h
  tags: [busbar]
  script: echo left &echo right
EOF_YAML
} > "$work/plain-scalar-ampersand.yml" || exit 1
if ! out=$(sh "$policy" "$work/plain-scalar-ampersand.yml" 2>&1); then
  echo "FAIL: CI policy must accept an ampersand inside a plain scalar: $out"
  fail=1
fi
policy_job flow-anchor-redefinition "YAML anchors are unsupported in this position" <<'EOF_YAML'
  timeout: 3h
  script: echo comma,'
  variables: { RUNNERS: &protected_runners [nix] }
  tags: *protected_runners
EOF_YAML
policy_job flow-sequence-anchor-redefinition "YAML anchors are unsupported in this position" <<'EOF_YAML'
  timeout: 3h
  script: [
    &protected_runners [nix]
  ]
  tags: *protected_runners
EOF_YAML
policy_job tagged-anchor-redefinition "YAML anchors are unsupported in this position" <<'EOF_YAML'
  timeout: 3h
  script: !!seq &protected_runners [nix]
  tags: *protected_runners
EOF_YAML

{
  cat "$ci/allowed-tags.yml"
  printf '\n"include":\n  - local: jobs.yml\n'
} > "$work/include.yml" || exit 1
expect_policy_fail "$work/include.yml" "include is not allowed in this repository's CI config"

# YAML ends a comment at a bare carriage return, so the text after it is live.
{
  cat "$ci/allowed-tags.yml"
  printf '\n# comment\rinclude:\n  - local: jobs.yml\n'
} > "$work/bare-cr-include.yml" || exit 1
expect_policy_fail "$work/bare-cr-include.yml" "bare carriage returns are not allowed in CI YAML"
# YAML 1.1 parsers also end a comment at NEL, LS, and PS.
for line_break in '\302\205' '\342\200\250' '\342\200\251'; do
  {
    cat "$ci/allowed-tags.yml"
    printf "\n# comment${line_break}include:\n  - local: jobs.yml\n"
  } > "$work/unicode-break-include.yml" || exit 1
  expect_policy_fail "$work/unicode-break-include.yml" "non-LF line breaks are not allowed in CI YAML"
done
awk '{ printf "%s\r\n", $0 }' "$ci/allowed-tags.yml" > "$work/crlf.yml" || exit 1
if ! out=$(sh "$policy" "$work/crlf.yml" 2>&1); then
  echo "FAIL: CI policy must accept CRLF line endings: $out"
  fail=1
fi

# A quote that starts a plain-scalar continuation line is content, not a quoted scalar.
awk '{ print } /^  GIT_DEPTH:/ { print "  NOTE: first line\n    \047second line" }' \
  "$ci/allowed-tags.yml" > "$work/plain-continuation-quote.yml" || exit 1
if ! out=$(sh "$policy" "$work/plain-continuation-quote.yml" 2>&1); then
  echo "FAIL: CI policy must accept a quote on a plain-scalar continuation line: $out"
  fail=1
fi
awk '{ print } /^    \047second line$/ { print "include:\n  - local: jobs.yml\n# \047" }' \
  "$work/plain-continuation-quote.yml" > "$work/plain-continuation-include.yml" || exit 1
expect_policy_fail "$work/plain-continuation-include.yml" "include is not allowed in this repository's CI config"

awk '{ print } /^variables:$/ { print "  timeout: \"30s\"\n  tags: \"nix\"" }' \
  "$ci/allowed-tags.yml" > "$work/root-variable-keywords.yml" || exit 1
if ! out=$(sh "$policy" "$work/root-variable-keywords.yml" 2>&1); then
  echo "FAIL: top-level variables named timeout and tags must be accepted: $out"
  fail=1
fi

for quote in '"' "'"; do
  awk -v q="$quote" '{ sub(/^  rules:$/, "  " q "rules" q ":"); print }' \
    "$ci/allowed-tags.yml" > "$work/workflow-quoted-rules.yml" || exit 1
  if ! out=$(sh "$policy" "$work/workflow-quoted-rules.yml" 2>&1); then
    echo "FAIL: CI policy must accept quoted workflow.rules: $out"
    fail=1
  fi
done
awk '{ print } /^  rules:$/ { print "  \"rules\":" }' \
  "$ci/allowed-tags.yml" > "$work/workflow-duplicate-rules.yml" || exit 1
expect_policy_fail "$work/workflow-duplicate-rules.yml" "duplicate workflow.rules list"
awk '{ sub(/ \|\| \$CI_PIPELINE_SOURCE/, " \\&\\& $CI_PIPELINE_SOURCE"); print }' "$ci/allowed-tags.yml" > "$work/workflow-and.yml" || exit 1
if ! grep -Fq '$CI_DEFAULT_BRANCH && $CI_PIPELINE_SOURCE == "web"' "$work/workflow-and.yml"; then
  echo "FAIL: the workflow-and fixture must replace || with &&"
  fail=1
fi
expect_policy_fail "$work/workflow-and.yml" "incorrect workflow.rules routing or rule order"
# A lone dash starts a rule whose body is on the following lines.
awk '{ print } /^  rules:$/ { print "    -\n      when: always" }' \
  "$ci/allowed-tags.yml" > "$work/workflow-bare-dash-first.yml" || exit 1
expect_policy_fail "$work/workflow-bare-dash-first.yml" "incorrect workflow.rules routing or rule order"
awk '
  /^    - if:/ { sub(/^  /, ""); rules++ }
  { print }
  rules == 4 { print "  -\n    when: always"; rules++ }
' "$ci/allowed-tags.yml" > "$work/workflow-bare-dash-last.yml" || exit 1
expect_policy_fail "$work/workflow-bare-dash-last.yml" "incorrect workflow.rules routing or rule order"
sed 's/qa|main/qa |main/' "$ci/held-mirror.yml" > "$work/workflow-regex-space.yml" || exit 1
expect_policy_fail "$work/workflow-regex-space.yml" "incorrect workflow.rules routing or rule order"
awk '{ print } /- if:.*CI_COMMIT_REF_PROTECTED/ { print "      variables: {BUSBAR_POOL_SUFFIX: \"-protected\"}" }' "$ci/allowed-tags.yml" > "$work/workflow-with-suffix.yml"
expect_policy_fail "$work/workflow-with-suffix.yml" "BUSBAR_POOL_SUFFIX is retired and forbidden"
awk '{ print } /- if:.*CI_COMMIT_REF_PROTECTED/ { print "      variables: {CI_DEBUG_TRACE: \"true\"}" }' "$ci/allowed-tags.yml" > "$work/workflow-with-variables.yml"
expect_policy_fail "$work/workflow-with-variables.yml" "unexpected setting in workflow routing rule"
awk '/- if:.*CI_COMMIT_REF_PROTECTED/ { print "    - if: '\''$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'\''" } { print }' "$ci/allowed-tags.yml" > "$work/workflow-fallback-first.yml"
expect_policy_fail "$work/workflow-fallback-first.yml" "incorrect workflow.rules routing or rule order"
for config in "$root/.gitlab-ci.yml" "$ci/held-mirror.yml"; do
  without_web="$work/no-web-${config##*/}"
  awk '!/^[[:space:]]*- if: .\$CI_PIPELINE_SOURCE == "web".$/' "$config" > "$without_web" || exit 1
  expect_policy_fail "$without_web" "workflow.rules must contain the complete ordered routing rules"
done
policy_job rule-block-scalar-suffix "BUSBAR_POOL_SUFFIX is retired and forbidden" <<'EOF_YAML'
  timeout: 3h
  tags: [nix]
  rules:
    - if: >-
        $CI_PIPELINE_SOURCE == "push"
      variables:
        BUSBAR_POOL_SUFFIX: "-protected"
  script: echo ok
EOF_YAML

# Exercise the streaming ceiling and curl status without contacting the release host.
mkdir "$work/download" "$work/mock-bin" || exit 1
cat > "$work/mock-bin/uname" <<'EOF_UNAME'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = -sm ] || exit 1
printf '%s\n' "$MOCK_PLATFORM"
EOF_UNAME
cat > "$work/mock-bin/curl" <<'EOF_CURL'
#!/bin/sh
if [ -n "${CURL_MARKER:-}" ]; then
  : > "$CURL_MARKER" || exit 2
fi
[ "$#" -gt 0 ] && [ "$1" = -q ] || exit 2
shift
limit=
proto=
max_time=
location=
url=
while [ "$#" -gt 0 ]; do
  if [ "$1" = --max-filesize ]; then
    limit=$2
    shift
  elif [ "$1" = --proto ]; then
    [ "$#" -ge 2 ] && [ "$2" = '=https' ] || exit 2
    proto=$2
    shift
  elif [ "$1" = --max-time ]; then
    [ "$#" -ge 2 ] && [ "$2" = 120 ] || exit 2
    max_time=$2
    shift
  elif [ "$1" = --location ]; then
    location=1
  elif [ "$#" -eq 1 ]; then
    url=$1
  else
    case $1 in
      --*) ;;
      -*L*) location=1 ;;
    esac
  fi
  shift
done
[ "$limit" = 20971520 ] || exit 2
[ "$proto" = '=https' ] || exit 2
[ "$max_time" = 120 ] || exit 2
[ "$location" = 1 ] || exit 2
[ "$url" = "https://github.com/jqlang/jq/releases/download/jq-1.8.2/$EXPECTED_ASSET" ] || exit 2
case "$DOWNLOAD_CASE" in
  oversized) head -c "$((limit + 4096))" /dev/zero ;;
  interrupted) printf '%s' partial; exit 18 ;;
  complete|bad-checksum|wc-failure) printf '%s' complete ;;
esac
EOF_CURL
cat > "$work/mock-bin/wc" <<'EOF_WC'
#!/bin/sh
bytes=$("$REAL_WC" "$@") || exit 1
if [ "$DOWNLOAD_CASE" = oversized ]; then
  printf '%s\n' "$bytes" > ../capped-download-size
fi
printf '%s\n' "$bytes"
[ "$DOWNLOAD_CASE" != wc-failure ]
EOF_WC
cat > "$work/mock-bin/sha256sum" <<'EOF_CHECKSUM'
#!/bin/sh
if [ "${0##*/}" = shasum ]; then
  [ "$#" -eq 4 ] && [ "$1" = -a ] && [ "$2" = 256 ] || exit 1
  shift 2
fi
case "$(uname -sm)" in
  'Darwin arm64')  sum=2d75340ba57a4b4b4c8708a21c2dc8e958a48aaa8bba13b27f77f6e4c0eca07e ;;
  'Darwin x86_64') sum=e94b266e3c26690550006abe63152b782280f4e14374accdf04cbde844f00bc0 ;;
  'Linux aarch64') sum=8b85c817833814ddca00a144c33705546355afccf0cf39b188f3cdb48b852309 ;;
  'Linux x86_64')  sum=b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f ;;
  *) exit 1 ;;
esac
[ "$#" -eq 2 ] && [ "$1" = -c ] && [ "$2" = - ] && [ -f jq.download ] || exit 1
awk -v expected="$sum  jq.download" '
  NR != 1 || $0 != expected { invalid = 1 }
  END { exit (invalid || NR != 1) }
' || exit 1
: > ../checksum-called
[ "$DOWNLOAD_CASE" != bad-checksum ]
EOF_CHECKSUM
chmod +x "$work/mock-bin/"* || exit 1
REAL_WC=$(command -v wc) || exit 1
MOCK_PLATFORM='Linux x86_64'
EXPECTED_ASSET=jq-linux-amd64
export REAL_WC MOCK_PLATFORM EXPECTED_ASSET
no_jq_staging() {
  for staging in "$1"/.fetch-jq.*; do
    [ ! -d "$staging" ] || return 1
  done
}
for download_case in oversized interrupted wc-failure; do
  if out=$(PATH="$work/mock-bin:$PATH" DOWNLOAD_CASE="$download_case" \
      sh "$root/scripts/fetch-jq.sh" "$work/download" 2>&1) ||
    [ -e "$work/download/checksum-called" ] || [ -e "$work/download/jq.download" ] ||
    [ -e "$work/download/jq" ] || ! no_jq_staging "$work/download" ||
    ! printf '%s\n' "$out" | grep -Fxq "jq download failed or exceeded 20971520 bytes"; then
    echo "FAIL: jq bootstrap must discard $download_case transfers: $out"
    fail=1
  fi
done
if ! [ -f "$work/download/capped-download-size" ] ||
  ! [ "$(cat "$work/download/capped-download-size")" -eq 20971521 ]; then
  echo "FAIL: jq bootstrap must cap the downloaded file at 20971521 bytes"
  fail=1
fi
if out=$(PATH="$work/mock-bin:$PATH" DOWNLOAD_CASE=bad-checksum \
    sh "$root/scripts/fetch-jq.sh" "$work/download" 2>&1) ||
  [ ! -f "$work/download/checksum-called" ] || [ -e "$work/download/jq.download" ] ||
  [ -e "$work/download/jq.download-ok" ] || [ -e "$work/download/jq" ]; then
  echo "FAIL: jq bootstrap must discard a download with a failing checksum: $out"
  fail=1
fi
rm -f "$work/download/checksum-called" || exit 1
for platform in 'Darwin arm64' 'Darwin x86_64' 'Linux aarch64' 'Linux x86_64'; do
  case "$platform" in
    'Darwin arm64')  expected_asset=jq-macos-arm64 ;;
    'Darwin x86_64') expected_asset=jq-macos-amd64 ;;
    'Linux aarch64') expected_asset=jq-linux-arm64 ;;
    'Linux x86_64')  expected_asset=jq-linux-amd64 ;;
  esac
  rm -f "$work/download/checksum-called" "$work/download/jq" || exit 1
  if out=$(PATH="$work/mock-bin:$PATH" DOWNLOAD_CASE=complete \
      MOCK_PLATFORM="$platform" EXPECTED_ASSET="$expected_asset" \
      sh "$root/scripts/fetch-jq.sh" "$work/download" 2>&1) &&
    [ -f "$work/download/checksum-called" ] && [ -x "$work/download/jq" ] &&
    [ "$(cat "$work/download/jq")" = complete ] && no_jq_staging "$work/download"; then
    echo "ok: jq bootstrap selects and checks $expected_asset for $platform"
  else
    echo "FAIL: jq bootstrap must select and check $expected_asset for $platform: $out"
    fail=1
  fi
done

mkdir "$work/reused-download" || exit 1
printf '%s\n' 'keep this file intact' > "$work/download-sentinel" || exit 1
ln -s "$work/download-sentinel" "$work/reused-download/jq.download" || exit 1
if out=$(PATH="$work/mock-bin:$PATH" DOWNLOAD_CASE=complete \
    sh "$root/scripts/fetch-jq.sh" "$work/reused-download" 2>&1) &&
  [ -x "$work/reused-download/jq" ] &&
  [ -L "$work/reused-download/jq.download" ] &&
  [ "$(cat "$work/download-sentinel")" = 'keep this file intact' ]; then
  echo "ok: jq bootstrap preserves a pre-existing download symlink and its target"
else
  echo "FAIL: jq bootstrap must preserve a pre-existing download symlink and its target: $out"
  fail=1
fi

mkdir "$work/unsupported-platform" || exit 1
if out=$(PATH="$work/mock-bin:$PATH" MOCK_PLATFORM='FreeBSD amd64' DOWNLOAD_CASE=complete \
    CURL_MARKER="$work/unsupported-platform/curl-called" \
    sh "$root/scripts/fetch-jq.sh" "$work/unsupported-platform" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fxq 'No jq release pin for FreeBSD amd64' ||
  [ -e "$work/unsupported-platform/curl-called" ] ||
  [ -e "$work/unsupported-platform/jq" ] || [ -L "$work/unsupported-platform/jq" ]; then
  echo "FAIL: jq bootstrap must refuse FreeBSD amd64 before curl or installation: $out"
  fail=1
else
  echo "ok: jq bootstrap refuses FreeBSD amd64 before curl or installation"
fi

mkdir "$work/shasum-bin" "$work/shasum-download" || exit 1
for utility in awk chmod head mktemp mv rm; do
  utility_path=$(command -v "$utility") || exit 1
  ln -s "$utility_path" "$work/shasum-bin/$utility" || exit 1
done
for mock in curl uname wc; do
  ln -s "$work/mock-bin/$mock" "$work/shasum-bin/$mock" || exit 1
done
ln -s "$work/mock-bin/sha256sum" "$work/shasum-bin/shasum" || exit 1
if out=$(PATH="$work/shasum-bin" DOWNLOAD_CASE=bad-checksum \
    /bin/sh "$root/scripts/fetch-jq.sh" "$work/shasum-download" 2>&1) ||
  [ ! -f "$work/shasum-download/checksum-called" ] || [ -e "$work/shasum-download/jq.download" ] ||
  [ -e "$work/shasum-download/jq.download-ok" ] || [ -e "$work/shasum-download/jq" ] ||
  ! no_jq_staging "$work/shasum-download"; then
  echo "FAIL: jq bootstrap must discard a download when shasum fails: $out"
  fail=1
fi
rm -f "$work/shasum-download/checksum-called" || exit 1
if out=$(PATH="$work/shasum-bin" DOWNLOAD_CASE=complete \
    /bin/sh "$root/scripts/fetch-jq.sh" "$work/shasum-download" 2>&1) &&
  [ -f "$work/shasum-download/checksum-called" ] && [ -x "$work/shasum-download/jq" ] &&
  [ "$(cat "$work/shasum-download/jq")" = complete ]; then
  echo "ok: jq bootstrap verifies a completed download with shasum"
else
  echo "FAIL: jq bootstrap must install a download when shasum passes: $out"
  fail=1
fi

mkdir -p "$work/dir-dest/jq" || exit 1
if out=$(PATH="$work/mock-bin:$PATH" DOWNLOAD_CASE=complete \
    sh "$root/scripts/fetch-jq.sh" "$work/dir-dest" 2>&1) ||
  [ ! -d "$work/dir-dest/jq" ] || [ -e "$work/dir-dest/jq/jq.download" ] ||
  [ -e "$work/dir-dest/jq.download" ] || [ -e "$work/dir-dest/jq.download-ok" ] ||
  ! no_jq_staging "$work/dir-dest" ||
  ! printf '%s\n' "$out" | grep -Fxq "jq install destination is a directory"; then
  echo "FAIL: jq bootstrap must refuse a directory at its destination: $out"
  fail=1
fi

# Exercise the mirror's head check, download retry, size cap and checksum without network or registry.
mkdir "$work/mirror-bin" "$work/mirror-tmp" || exit 1
ln -s "$work/mock-bin/uname" "$work/mirror-bin/uname" || exit 1
cat > "$work/mirror-bin/git" <<'EOF_GIT'
#!/bin/sh
: > "$MIRROR_STATE/git-called"
[ "$*" = "ls-remote --exit-code --heads origin refs/heads/${MIRROR_BRANCH:-dev}" ] || exit 2
cat "$MIRROR_STATE/ls-remote"
EOF_GIT
cat > "$work/mirror-bin/curl" <<'EOF_MIRROR_CURL'
#!/bin/sh
[ "$#" -gt 0 ] && [ "$1" = -q ] || exit 2
shift
limit=
proto=
header=
url=
while [ "$#" -gt 0 ]; do
  case $1 in
    --max-filesize) limit=$2; shift ;;
    --proto) proto=$2; shift ;;
    -H) header=$2; shift ;;
    -m) shift ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
[ "$limit" = 104857600 ] && [ "$proto" = '=https' ] || exit 2
[ "$(cat "${header#@}")" = 'JOB-TOKEN: test-token' ] || exit 2
[ "$url" = 'https://gitlab.example/api/v4/projects/29/packages/generic/busbar-release-tools/6668cb005492f9c8c6e6feb3a223c5ff0c7c2ec8/busbar-release-x86_64-unknown-linux-gnu' ] || exit 2
echo call >> "$MIRROR_STATE/curl-calls"
calls=$(($(wc -l < "$MIRROR_STATE/curl-calls")))
case "$MIRROR_CASE" in
  oversized) head -c 104861696 /dev/zero ;;
  oversized-header) exit 63 ;;
  interrupted) printf '%s' partial; exit 56 ;;
  retry) if [ "$calls" -eq 1 ]; then printf '%s' partial; exit 56; fi; cat "$MIRROR_BINARY" ;;
  stall) : > "$MIRROR_STATE/ready"; sleep 10; exit 56 ;;
  *) cat "$MIRROR_BINARY" ;;
esac
EOF_MIRROR_CURL
cat > "$work/mirror-bin/sha256sum" <<'EOF_MIRROR_CHECKSUM'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = -c ] && [ "$2" = - ] || exit 1
IFS= read -r line || exit 1
expected=88a85eec54e8a8f5b094c73457fb63c3d4183ee4bc5d093198a6422b8381bf93
path=${line#"$expected  "}
: > "$MIRROR_STATE/checksum-called"
[ "$path" != "$line" ] && cmp -s "$path" "$MIRROR_BINARY" && [ "$MIRROR_CASE" != bad-checksum ]
EOF_MIRROR_CHECKSUM
cat > "$work/mirror-binary" <<'EOF_MIRROR_BINARY'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = mirror ] || exit 1
[ ! -e "$(dirname "$0")/job-token.h" ] || exit 1
: > "$MIRROR_STATE/mirrored"
EOF_MIRROR_BINARY
chmod +x "$work/mirror-bin/git" "$work/mirror-bin/curl" "$work/mirror-bin/sha256sum" || exit 1
mirror_head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
mirror_decoy=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# run_mirror CASE COMMIT_SHA [heads|decoy-only] [BRANCH]: a decoy ref ending in refs/heads/<branch> always sorts first.
run_mirror() {
  branch=${4-dev}
  rm -rf "$work/mirror-state" && mkdir "$work/mirror-state" || exit 1
  if [ -n "$branch" ]; then
    printf '%s\t%s\n' "$mirror_decoy" "refs/heads/x/refs/heads/$branch" > "$work/mirror-state/ls-remote" || exit 1
    if [ "${3:-heads}" = heads ]; then
      printf '%s\t%s\n' "$mirror_head" "refs/heads/$branch" >> "$work/mirror-state/ls-remote" || exit 1
    fi
    out=$(PATH="$work/mirror-bin:$PATH" TMPDIR="$work/mirror-tmp" MIRROR_STATE="$work/mirror-state" \
      MIRROR_CASE="$1" MIRROR_BINARY="$work/mirror-binary" MIRROR_BRANCH="$branch" \
      CI_COMMIT_BRANCH="$branch" CI_COMMIT_SHA="$2" \
      CI_JOB_TOKEN=test-token CI_API_V4_URL=https://gitlab.example/api/v4 sh "$root/scripts/mirror.sh" 2>&1)
  else
    out=$(PATH="$work/mirror-bin:$PATH" TMPDIR="$work/mirror-tmp" MIRROR_STATE="$work/mirror-state" \
      MIRROR_CASE="$1" MIRROR_BINARY="$work/mirror-binary" \
      CI_COMMIT_SHA="$2" CI_COMMIT_TAG=v1.6.0 \
      CI_JOB_TOKEN=test-token CI_API_V4_URL=https://gitlab.example/api/v4 env -u CI_COMMIT_BRANCH sh "$root/scripts/mirror.sh" 2>&1)
  fi
  mirror_status=$?
  for leftover in "$work/mirror-tmp"/busbar-mirror-*; do
    if [ -e "$leftover" ]; then
      echo "FAIL: mirror ($1) left its work directory behind: $leftover"
      fail=1
      rm -rf "$leftover"
    fi
  done
}
mirror_curl_calls() {
  if [ -f "$work/mirror-state/curl-calls" ]; then
    echo $(($(wc -l < "$work/mirror-state/curl-calls")))
  else
    echo 0
  fi
}
for mirror_case in complete retry; do
  run_mirror "$mirror_case" "$mirror_head"
  if [ "$mirror_status" -eq 0 ] && [ -f "$work/mirror-state/mirrored" ]; then
    echo "ok: mirror verifies and runs busbar-release ($mirror_case)"
  else
    echo "FAIL: mirror must verify and run busbar-release ($mirror_case): $out"
    fail=1
  fi
done
if [ "$(mirror_curl_calls)" -ne 2 ]; then
  echo "FAIL: mirror must retry a partial transfer once, got $(mirror_curl_calls) attempts"
  fail=1
fi
for branch in qa main; do
  run_mirror complete "$mirror_head" heads "$branch"
  if [ "$mirror_status" -eq 0 ] && [ -f "$work/mirror-state/git-called" ] && [ -f "$work/mirror-state/mirrored" ]; then
    echo "ok: mirror queries refs/heads/$branch and mirrors"
  else
    echo "FAIL: mirror must query refs/heads/$branch and mirror: $out"
    fail=1
  fi
done
run_mirror complete "$mirror_head" heads ""
if [ "$mirror_status" -eq 0 ] && [ ! -e "$work/mirror-state/git-called" ] && [ -f "$work/mirror-state/mirrored" ]; then
  echo "ok: mirror runs for release tags with CI_COMMIT_BRANCH unset without calling git"
else
  echo "FAIL: mirror must run for release tags without CI_COMMIT_BRANCH or git: $out"
  fail=1
fi
for mirror_case in interrupted oversized oversized-header bad-checksum; do
  run_mirror "$mirror_case" "$mirror_head"
  case "$mirror_case" in
    interrupted) want_calls=4; want_message='mirror: download failed or exceeded 104857600 bytes' ;;
    oversized|oversized-header) want_calls=1; want_message='mirror: download failed or exceeded 104857600 bytes' ;;
    bad-checksum) want_calls=1; want_message= ;;
  esac
  if [ "$mirror_status" -eq 0 ] || [ -e "$work/mirror-state/mirrored" ] ||
    [ "$(mirror_curl_calls)" -ne "$want_calls" ] ||
    { [ "$mirror_case" = bad-checksum ] && [ ! -e "$work/mirror-state/checksum-called" ]; } ||
    { [ "$mirror_case" != bad-checksum ] && [ -e "$work/mirror-state/checksum-called" ]; } ||
    { [ -n "$want_message" ] && ! printf '%s\n' "$out" | grep -Fxq "$want_message"; }; then
    echo "FAIL: mirror must refuse a $mirror_case download after $want_calls attempt(s): $out"
    fail=1
  else
    echo "ok: mirror refuses a $mirror_case download"
  fi
done
run_mirror complete "$mirror_decoy"
if [ "$mirror_status" -ne 0 ] || [ "$(mirror_curl_calls)" -ne 0 ] || [ -e "$work/mirror-state/mirrored" ] ||
  ! printf '%s\n' "$out" | grep -Fxq "mirror: skipping stale commit $mirror_decoy (head of dev is $mirror_head)"; then
  echo "FAIL: mirror must skip a stale commit using the exact branch ref: $out"
  fail=1
else
  echo "ok: mirror skips a stale commit using the exact branch ref"
fi
run_mirror complete "$mirror_decoy" decoy-only
if [ "$mirror_status" -eq 0 ] || [ "$(mirror_curl_calls)" -ne 0 ] ||
  ! printf '%s\n' "$out" | grep -Fxq 'mirror: exact ref refs/heads/dev not found in remote heads'; then
  echo "FAIL: mirror must refuse when only a suffix-matching decoy ref exists: $out"
  fail=1
else
  echo "ok: mirror refuses a suffix-matching decoy ref"
fi
rm -rf "$work/mirror-state" && mkdir "$work/mirror-state" || exit 1
if ! env -u CI_COMMIT_BRANCH -u CI_COMMIT_TAG PATH="$work/mirror-bin:$PATH" TMPDIR="$work/mirror-tmp" MIRROR_STATE="$work/mirror-state" \
    MIRROR_CASE=stall MIRROR_BINARY="$work/mirror-binary" \
    CI_COMMIT_SHA="$mirror_head" CI_JOB_TOKEN=test-token CI_API_V4_URL=https://gitlab.example/api/v4 \
    perl -MPOSIX=WNOHANG -e '
      my $pid = fork();
      defined $pid or die "fork: $!";
      if (!$pid) { setpgrp(0, 0); exec @ARGV or die "exec: $!"; }
      my $reaped = 0;
      $SIG{ALRM} = sub {
        if (!$reaped) {
          kill "KILL", $pid, -$pid;
          waitpid($pid, 0);
        }
        die "mirror did not exit promptly on TERM\n";
      };
      alarm 5;
      select undef, undef, undef, 0.02 until -f "$ENV{MIRROR_STATE}/ready";
      kill "TERM", $pid, -$pid or die "could not signal mirror: $!";
      my $wp = waitpid($pid, 0);
      $reaped = 1 if $wp == $pid;
      alarm 0;
      $wp == $pid && ($? & 127) == 0 && ($? >> 8) != 0 or die "expected non-zero trap exit, got $?\n";
    ' -- /bin/sh "$root/scripts/mirror.sh" > "$work/mirror-term.out" 2>&1; then
  echo "FAIL: TERM must stop mirror without retrying or leaking work directory"
  cat "$work/mirror-term.out"
  fail=1
elif [ "$(mirror_curl_calls)" -ne 1 ] || [ -e "$work/mirror-state/mirrored" ] ||
  [ -n "$(find "$work/mirror-tmp" -maxdepth 1 -name 'busbar-mirror-*' -print)" ]; then
  echo "FAIL: TERM must stop mirror after 1 curl attempt with no mirrored marker or leftover work directory"
  fail=1
else
  echo "ok: mirror stops cleanly on TERM without retrying or leaking work directory"
fi

mkdir "$work/empty-bucket" || exit 1
if out=$(REQUIRE_MANIFESTS=0 sh "$root/scripts/lint-manifests.sh" "$work/empty-bucket" 2>&1) &&
  printf '%s\n' "$out" | grep -Fq 'no manifests in'; then
  echo "ok: empty bucket passes default lint before initial release"
else
  echo "FAIL: empty bucket must pass default lint: $out"
  fail=1
fi
if out=$(REQUIRE_MANIFESTS=0 sh "$root/scripts/lint-manifests.sh" --require-manifests "$work/empty-bucket" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq 'no manifests found in'; then
  echo "FAIL: --require-manifests must fail on an empty bucket: $out"
  fail=1
else
  echo "ok: --require-manifests refuses an empty bucket"
fi
if out=$(REQUIRE_MANIFESTS=1 sh "$root/scripts/lint-manifests.sh" "$work/empty-bucket" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq 'no manifests found in'; then
  echo "FAIL: REQUIRE_MANIFESTS=1 must fail on an empty bucket: $out"
  fail=1
else
  echo "ok: REQUIRE_MANIFESTS=1 refuses an empty bucket"
fi

expect_lint_output() {
  status=$1
  message=$2
  shift 2
  result=0
  out=$("$@" 2>&1) || result=$?
  if [ "$result" -ne "$status" ] || ! printf '%s\n' "$out" | grep -Fxq -- "$message"; then
    echo "FAIL: expected exit $status and diagnostic $message: $out"
    fail=1
  fi
}

valid="$fx/release-full"
valid_path=$(display_path "$valid/busbar.json") || exit 1
expect_lint_output 0 "ok: $valid_path" sh "$lint" --require-manifests "$valid"
expect_lint_output 0 "ok: $valid_path" env REQUIRE_MANIFESTS=1 sh "$lint" "$valid"

mkdir -p "$work/release:qa/tools" "$work/signal-bin" "$work/snapshots" || exit 1
cat > "$work/release:qa/tools/jq" <<'EOF_RELATIVE_JQ'
#!/bin/sh
if [ "$1" = -ers ]; then
  : > "$JQ_USED" || exit 1
fi
exec "$REAL_JQ" "$@"
EOF_RELATIVE_JQ
chmod +x "$work/release:qa/tools/jq" || exit 1
real_jq=$(command -v jq) || exit 1
if ! out=$(cd "$work/release:qa" &&
    PATH="tools:$PATH" JQ_USED="$work/relative-jq-used" REAL_JQ="$real_jq" \
      /bin/sh "$lint" "$valid" 2>&1) ||
  [ ! -f "$work/relative-jq-used" ] ||
  ! printf '%s\n' "$out" | grep -Fxq "ok: $valid_path"; then
  echo "FAIL: lint must use the relative jq from a caller directory containing a colon: $out"
  fail=1
fi

# Stall a validation tool until TERM reaches it through the linter.
cat > "$work/signal-bin/wc" <<'EOF_SIGNAL_WC'
#!/usr/bin/env perl
use strict;
use warnings;
$SIG{TERM} = sub {
  open(my $done, ">", "$ENV{SIGNAL_TEST}/terminated") or die $!;
  close $done or die $!;
  exit 1;
};
alarm 10;
open(my $ready, ">", "$ENV{SIGNAL_TEST}/ready") or die $!;
close $ready or die $!;
sleep 10;
exit 1;
EOF_SIGNAL_WC
chmod +x "$work/signal-bin/wc" || exit 1
if ! PATH="$work/signal-bin:$PATH" TMPDIR="$work/snapshots" SIGNAL_TEST="$work" \
    perl -MPOSIX=WNOHANG -e '
      my $pid = fork();
      defined $pid or die "fork: $!";
      if (!$pid) { setpgrp(0, 0); exec @ARGV or die "exec: $!"; }
      my $reaped = 0;
      $SIG{ALRM} = sub {
        if (!$reaped) {
          kill "TERM", $pid, -$pid;
          for (1..50) {
            my $w = waitpid($pid, WNOHANG);
            if ($w == $pid || $w == -1) { $reaped = 1; last; }
            select undef, undef, undef, 0.02;
          }
          if (!$reaped) {
            kill "KILL", $pid, -$pid;
            waitpid($pid, 0);
            $reaped = 1;
          }
        }
        die "linter did not cancel validation promptly\n";
      };
      alarm 5;
      select undef, undef, undef, 0.02 until -f "$ENV{SIGNAL_TEST}/ready";
      kill "TERM", $pid or die "could not signal the linter: $!";
      my $wp = waitpid($pid, 0);
      $reaped = 1 if $wp == $pid;
      $wp == $pid && $? == 256 or die "expected lint exit status 1\n";
      select undef, undef, undef, 0.02 until -f "$ENV{SIGNAL_TEST}/terminated";
      opendir(my $snapshots, $ENV{TMPDIR}) or die "opendir: $!";
      grep { $_ ne "." && $_ ne ".." } readdir($snapshots) and die "snapshot leaked\n";
    ' -- /bin/sh "$lint" "$valid" > "$work/signal-lint.out" 2>&1; then
  echo "FAIL: TERM must stop validation and remove snapshots"
  cat "$work/signal-lint.out"
  fail=1
fi

# Rename the bucket during enumeration. Validation must keep using the
# original directory and report the path supplied to the invocation.
mkdir "$work/pinned-bucket" "$work/rename-bin" || exit 1
cp "$valid/busbar.json" "$work/pinned-bucket/busbar.json" || exit 1
cat > "$work/rename-bin/jq" <<'EOF_RENAME_JQ'
#!/bin/sh
if [ "$#" -eq 5 ] && [ "$1" = -nr ] && [ "$3" = path ] && [ "$4" = busbar.json ]; then
  mv "$RENAME_BUCKET" "$RENAME_BUCKET.moved" || exit 1
fi
exec "$REAL_JQ" "$@"
EOF_RENAME_JQ
chmod +x "$work/rename-bin/jq" || exit 1
expect_lint_output 0 "ok: $work/pinned-bucket/busbar.json" \
  env PATH="$work/rename-bin:$PATH" REAL_JQ="$(command -v jq)" RENAME_BUCKET="$work/pinned-bucket" \
  sh "$lint" --require-manifests "$work/pinned-bucket"
if [ ! -f "$work/pinned-bucket.moved/busbar.json" ]; then
  echo "FAIL: bucket rename regression did not move the directory"
  fail=1
fi

# Removing an enumerated manifest after collision checks must fail validation.
mkdir "$work/vanishing-bucket" "$work/vanish-bin" || exit 1
cp "$valid/busbar.json" "$work/vanishing-bucket/busbar.json" || exit 1
printf '{invalid' > "$work/vanishing-bucket/extra.json" || exit 1
cat > "$work/vanish-bin/jq" <<'EOF_VANISH_JQ'
#!/bin/sh
if [ "$#" -eq 5 ] && [ "$1" = -nr ] && [ "$3" = path ] && [ "$4" = extra.json ]; then
  rm -f "$VANISH_BUCKET/extra.json" || exit 1
fi
exec "$REAL_JQ" "$@"
EOF_VANISH_JQ
chmod +x "$work/vanish-bin/jq" || exit 1
expect_lint_output 1 "$work/vanishing-bucket/extra.json: manifest must be a readable regular file" \
  env PATH="$work/vanish-bin:$PATH" REAL_JQ="$(command -v jq)" VANISH_BUCKET="$work/vanishing-bucket" \
  sh "$lint" --require-manifests "$work/vanishing-bucket"

reject top-level-fallback-missing-bin release-full '
  .url = .architecture."64bit".url |
  .hash = .architecture."64bit".hash |
  del(.bin) |
  .architecture."64bit" = {bin: "busbar.exe"}
' "missing bin (top-level defaults)"

reject github-repo-jsonpath release-full '
  .checkver = {github: "https://github.com/GetBusbar/busbar", jsonpath: "$.tag_name"}
' "checkver.github with jsonpath or jp requires an https://api.github.com/repos/... URL"
accept github-api-jsonpath release-full '
  .checkver = {github: "https://api.github.com/repos/GetBusbar/busbar/releases/latest", jsonpath: "$.tag_name"}
'
reject github-api-bare-repo release-full '
  .checkver = {github: "https://api.github.com/repos/GetBusbar/busbar", jsonpath: "$.tag_name"}
' "checkver.github must be a GitHub repository or repository API URL"
sed 's/^  tags: \["native"\]$/  tags: ["native"] # native runner/' "$root/.gitlab-ci.yml" > "$work/commented-tags.yml" || exit 1
if ! out=$(sh "$policy" --require-tag manifest-lint=native --require-tag ci-pool-tags=native "$work/commented-tags.yml" 2>&1); then
  echo "FAIL: CI policy must accept commented runner tags: $out"
  fail=1
fi
sed 's/^  tags: \["native"\]$/  tags: ["nix"]/' "$root/.gitlab-ci.yml" > "$work/wrong-runner-tag.yml" || exit 1
if out=$(sh "$policy" --require-tag manifest-lint=native "$work/wrong-runner-tag.yml" 2>&1) ||
  ! printf '%s\n' "$out" | grep -Fq "manifest-lint requires runner tag native"; then
  echo "FAIL: CI policy must refuse wrong runner tag ($out)"
  fail=1
fi

# Only the job's own, unique tags list can satisfy --require-tag.
awk '{print} /^manifest-lint:$/ {print "  \"tags\": [native]"}' \
  "$work/wrong-runner-tag.yml" > "$work/duplicate-tags.yml" || exit 1
cp "$root/.gitlab-ci.yml" "$work/duplicate-job.yml" || exit 1
cat >> "$work/duplicate-job.yml" <<'EOF_YAML'
"manifest-lint":
  timeout: 3h
  tags: [nix]
  script: echo replaced
EOF_YAML
awk '{print} /^manifest-lint:$/ {print "  nested:\n    tags: [native]"}' \
  "$work/wrong-runner-tag.yml" > "$work/nested-tags.yml" || exit 1
for fixture in duplicate-tags duplicate-job nested-tags; do
  if out=$(sh "$policy" --require-tag manifest-lint=native "$work/$fixture.yml" 2>&1); then
    echo "FAIL: $fixture satisfied the required runner tag ($out)"
    fail=1
  fi
done

expect_lint_output 1 "FAIL: bucket directory argument must not be empty" sh "$lint" --require-manifests ""
expect_lint_output 1 "FAIL: REQUIRE_MANIFESTS must be 0 or 1" env REQUIRE_MANIFESTS=2 sh "$lint" "$valid"
expect_lint_output 1 "FAIL: unknown option: --bogus" sh "$lint" --bogus
expect_lint_output 1 "FAIL: expected at most one bucket directory argument" sh "$lint" "$valid" "$fx/toplevel"
mkdir -p "$work/-bucket" "$work/non-regular/x.json" "$work/jq-error" || exit 1
cp "$valid/busbar.json" "$work/-bucket/busbar.json" || exit 1
(cd "$work" && sh "$lint" -- -bucket) > "$work/separator.out" 2>&1 &&
  grep -Fxq 'ok: -bucket/busbar.json' "$work/separator.out" || {
    echo "FAIL: -- must allow a bucket directory beginning with a dash"
    cat "$work/separator.out"
    fail=1
  }
expect_lint_output 1 "$work/non-regular/x.json: manifest must be a readable regular file" \
  sh "$lint" "$work/non-regular"
mkdir "$work/fifo" && mkfifo "$work/fifo/busbar.json" || exit 1
# Bound a lint and let the linter cancel validation if it hangs.
bounded() {
  perl -e '
    my $pid = fork();
    defined $pid or die "fork: $!";
    if ($pid == 0) {
      exec @ARGV or die "exec: $!";
    }
    $SIG{ALRM} = sub {
      kill "TERM", $pid;
      die "manifest lint timed out\n";
    };
    alarm 30;
    waitpid($pid, 0) == $pid or die "waitpid: $!";
    exit($? & 127 ? 2 : $? >> 8);
  ' -- "$@"
}
expect_lint_output 1 "$work/fifo/busbar.json: manifest must be a readable regular file" \
  bounded sh "$lint" "$work/fifo"
for escape in '\cA' '\x41' '\u0041'; do
  fixture unterminated-class toplevel \
    ".checkver = \"[\" + ($(jq -n --arg escape "$escape" '$escape') * 40)"
  unterminated_path=$(display_path "$work/unterminated-class/busbar.json") || exit 1
  expect_lint_output 1 \
    "$unterminated_path: checkver string must be a non-empty regex or github shorthand" \
    bounded sh "$lint" "$work/unterminated-class"
done
cp "$lint" "$work/jq-error/lint-manifests.sh" || exit 1
cp "$root/scripts/check-strict-json.jq" "$work/jq-error/" || exit 1
{
  cat "$root/scripts/lint-manifest.jq" &&
  printf '\n| halt_error(6)\n'
} > "$work/jq-error/lint-manifest.jq" || exit 1
expect_lint_output 1 "$valid_path: jq could not validate manifest" \
  sh "$work/jq-error/lint-manifests.sh" "$valid"

exit "$fail"
