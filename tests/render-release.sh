#!/bin/sh
set -eu
tmp=$(mktemp -d "${TMPDIR:-/tmp}/render-release.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

digest_of() {
  shasum -a 256 "$1" | awk '{print $1}'
}

# Canonical 1.6.0+ contract: engine release publishes default ZIP and raw Windows desktop Lite
# executable; standalone busbar-migrate publishes its own tool release ZIP + SBOM.
perl -MDigest::SHA=sha256_hex -e '
  for my $file (qw(busbar-v9.8.7.cdx.json busbar-x86_64-pc-windows-msvc.zip busbar-x86_64-pc-windows-msvc-lite.exe)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/engine.good"

perl -MDigest::SHA=sha256_hex -e '
  for my $file (qw(busbar-migrate-9.8.7.cdx.json busbar-migrate-9.8.7-x86_64-pc-windows-msvc.zip)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/migrate.good"

cp "$tmp/engine.good" "$tmp/engine.sums"
cp "$tmp/migrate.good" "$tmp/migrate.sums"
engine_digest=$(digest_of "$tmp/engine.sums")
migrate_digest=$(digest_of "$tmp/migrate.sums")

# reject_cmd OUT_DIR EXPECTED_ERROR COMMAND...: the command must fail for the named reason and write nothing.
reject_cmd() {
  out_dir=$1
  expected=$2
  shift 2
  if "$@" > "$tmp/log" 2>&1 || [ -e "$out_dir" ] || ! grep -Fq -- "$expected" "$tmp/log"; then
    echo "FAIL: expected release rejection '$expected': $*" >&2
    cat "$tmp/log" >&2 || true
    exit 1
  fi
}

# Basic fail-closed checks on engine manifest, tag, and duplicates.
reject_cmd "$tmp/bad-digest" "unapproved SHA256SUMS" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v9.8.7 "$tmp/engine.sums" bad-digest "$tmp/bad-digest"
reject_cmd "$tmp/bad-sbom" "missing SBOM for v9.8.6" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v9.8.6 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-sbom"
reject_cmd "$tmp/bad-rc" "expected stable vMAJOR.MINOR.PATCH" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v9.8.7-rc.1 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-rc"
reject_cmd "$tmp/bad-old" "requires Busbar 1.6.0 or later" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v1.5.5 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-old"

cp "$tmp/engine.good" "$tmp/engine-dup.sums"
tail -1 "$tmp/engine.good" >> "$tmp/engine-dup.sums"
reject_cmd "$tmp/bad-dup" "duplicate entry for busbar-x86_64-pc-windows-msvc-lite.exe" perl scripts/render-release.pl v9.8.7 "$tmp/engine-dup.sums" "$(digest_of "$tmp/engine-dup.sums")" "$tmp/bad-dup" busbar

printf 'not-a-valid-checksum-line\n' > "$tmp/engine-badline.sums"
reject_cmd "$tmp/bad-line" "invalid SHA256SUMS entry" perl scripts/render-release.pl v9.8.7 "$tmp/engine-badline.sums" "$(digest_of "$tmp/engine-badline.sums")" "$tmp/bad-line" busbar

reject_cmd "$tmp/bad-dup-pkg" "duplicate package busbar" perl scripts/render-release.pl v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-dup-pkg" busbar busbar

# Explicit package subset renders only requested packages, and v1.6.0 (minimum floor) is accepted.
perl -MDigest::SHA=sha256_hex -e '
  for my $file (qw(busbar-v1.6.0.cdx.json busbar-x86_64-pc-windows-msvc.zip busbar-x86_64-pc-windows-msvc-lite.exe)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/engine-160.sums"
perl scripts/render-release.pl v1.6.0 "$tmp/engine-160.sums" "$(digest_of "$tmp/engine-160.sums")" "$tmp/only-busbar" busbar
[ -f "$tmp/only-busbar/busbar.json" ] && [ ! -e "$tmp/only-busbar/busbar-lite.json" ] && [ ! -e "$tmp/only-busbar/busbar-migrate.json" ]
sh scripts/lint-manifests.sh --release --require-manifests "$tmp/only-busbar" >/dev/null

# Fail closed: busbar-migrate must never render without --migrate-sums and --migrate-digest,
# even when engine SHA256SUMS contains canonical versioned OR obsolete unversioned migrate ZIPs.
reject_cmd "$tmp/bad-mig-missing" "busbar-migrate requires --migrate-sums and --migrate-digest" perl scripts/render-release.pl v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig-missing"

cp "$tmp/engine.good" "$tmp/engine-with-canonical-mig.sums"
grep 'busbar-migrate-9\.8\.7-' "$tmp/migrate.good" >> "$tmp/engine-with-canonical-mig.sums"
reject_cmd "$tmp/bad-mig-engine-canonical" "busbar-migrate requires --migrate-sums and --migrate-digest" perl scripts/render-release.pl v9.8.7 "$tmp/engine-with-canonical-mig.sums" \
  "$(digest_of "$tmp/engine-with-canonical-mig.sums")" "$tmp/bad-mig-engine-canonical" busbar-migrate

cp "$tmp/engine.good" "$tmp/engine-with-legacy-mig.sums"
perl -MDigest::SHA=sha256_hex -e 'my $f = "busbar-migrate-x86_64-pc-windows-msvc.zip"; print sha256_hex($f), "  $f\n";' >> "$tmp/engine-with-legacy-mig.sums"
reject_cmd "$tmp/bad-mig-engine-legacy" "busbar-migrate requires --migrate-sums and --migrate-digest" perl scripts/render-release.pl v9.8.7 "$tmp/engine-with-legacy-mig.sums" \
  "$(digest_of "$tmp/engine-with-legacy-mig.sums")" "$tmp/bad-mig-engine-legacy" busbar-migrate

reject_cmd "$tmp/bad-mig-digest" "unapproved migrate SHA256SUMS" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest bad-digest \
  v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig-digest"
reject_cmd "$tmp/bad-mig-pair" "--migrate-sums and --migrate-digest must be supplied together" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" \
  v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig-pair"
# Fail closed on repeated manifest / approval-digest options or unknown flags.
reject_cmd "$tmp/bad-dup-mig-sums-1" "duplicate --migrate-sums option" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-sums "$tmp/migrate.sums" \
  --migrate-digest "$migrate_digest" v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-dup-mig-sums-1"
reject_cmd "$tmp/bad-dup-mig-sums-2" "duplicate --migrate-sums option" perl scripts/render-release.pl --migrate-sums="$tmp/migrate.sums" --migrate-sums "$tmp/migrate.sums" \
  --migrate-digest "$migrate_digest" v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-dup-mig-sums-2"
reject_cmd "$tmp/bad-dup-mig-digest-1" "duplicate --migrate-digest option" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" \
  --migrate-digest "$migrate_digest" --migrate-digest "$migrate_digest" v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-dup-mig-digest-1"
reject_cmd "$tmp/bad-dup-mig-digest-2" "duplicate --migrate-digest option" perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" \
  --migrate-digest="$migrate_digest" --migrate-digest="$migrate_digest" v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-dup-mig-digest-2"
reject_cmd "$tmp/bad-unknown-sums" "unknown option --sums" perl scripts/render-release.pl --sums "$tmp/engine.sums" --digest "$engine_digest" \
  v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-unknown-sums" busbar

sed '/busbar-migrate-9\.8\.7\.cdx\.json/d' "$tmp/migrate.good" > "$tmp/migrate-nosbom.sums"
reject_cmd "$tmp/bad-mig-nosbom" "missing busbar-migrate SBOM for 9.8.7" perl scripts/render-release.pl --migrate-sums "$tmp/migrate-nosbom.sums" \
  --migrate-digest "$(digest_of "$tmp/migrate-nosbom.sums")" v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig-nosbom"

# Fail closed: busbar-lite must refuse missing canonical executable and obsolete Lite ZIP fallback.
sed '/busbar-x86_64-pc-windows-msvc-lite\.exe$/d' "$tmp/engine.good" > "$tmp/engine-legacy-lite.sums"
perl -MDigest::SHA=sha256_hex -e 'my $f = "busbar-lite-x86_64-pc-windows-msvc.zip"; print sha256_hex($f), "  $f\n";' >> "$tmp/engine-legacy-lite.sums"
reject_cmd "$tmp/bad-legacy-lite" "missing busbar-x86_64-pc-windows-msvc-lite.exe" perl scripts/render-release.pl v9.8.7 "$tmp/engine-legacy-lite.sums" \
  "$(digest_of "$tmp/engine-legacy-lite.sums")" "$tmp/bad-legacy-lite" busbar-lite

# Canonical 3-package render and strict release lint.
perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/canonical"

lint() { sh scripts/lint-manifests.sh --release --require-manifests "$tmp/bucket"; }

cp -R "$tmp/canonical" "$tmp/bucket"
cp -R "$tmp/canonical" "$tmp/original"
lint

expected_busbar=$(awk '$2 == "busbar-x86_64-pc-windows-msvc.zip" {print $1}' "$tmp/engine.sums")
jq -e --arg sha "$expected_busbar" '
  .architecture["64bit"].url == "https://getbusbar.com/download/busbar/v9.8.7/busbar-x86_64-pc-windows-msvc.zip" and
  .architecture["64bit"].hash == $sha and
  .bin == "busbar.exe"
' "$tmp/canonical/busbar.json" >/dev/null

expected_lite=$(awk '$2 == "busbar-x86_64-pc-windows-msvc-lite.exe" {print $1}' "$tmp/engine.sums")
jq -e --arg sha "$expected_lite" '
  .architecture["64bit"].url == "https://getbusbar.com/download/busbar/v9.8.7/busbar-x86_64-pc-windows-msvc-lite.exe" and
  .architecture["64bit"].hash == $sha and
  .bin == [["busbar-x86_64-pc-windows-msvc-lite.exe", "busbar-lite"]] and
  .autoupdate.architecture["64bit"].url == "https://getbusbar.com/download/busbar/v$version/busbar-x86_64-pc-windows-msvc-lite.exe"
' "$tmp/canonical/busbar-lite.json" >/dev/null

expected_mig=$(awk '$2 == "busbar-migrate-9.8.7-x86_64-pc-windows-msvc.zip" {print $1}' "$tmp/migrate.sums")
jq -e --arg sha "$expected_mig" '
  .architecture["64bit"].url == "https://getbusbar.com/download/busbar-migrate/v9.8.7/busbar-migrate-9.8.7-x86_64-pc-windows-msvc.zip" and
  .architecture["64bit"].hash == $sha and
  .bin == "busbar-migrate.exe" and
  .checkver.url == "https://getbusbar.com/download/busbar-migrate/latest.json" and
  .autoupdate.architecture["64bit"].url == "https://getbusbar.com/download/busbar-migrate/v$version/busbar-migrate-$version-x86_64-pc-windows-msvc.zip" and
  .autoupdate.hash.url == "https://getbusbar.com/download/busbar-migrate/v$version/SHA256SUMS"
' "$tmp/canonical/busbar-migrate.json" >/dev/null

bad_package() {
  jq "$2" "$tmp/original/$1.json" > "$tmp/bucket/$1.json"
  if lint > "$tmp/log" 2>&1 || ! grep -Fq "$3" "$tmp/log"; then
    echo "FAIL: expected lint rejection '$3' for $1" >&2
    cat "$tmp/log" >&2
    exit 1
  fi
  cp "$tmp/original/$1.json" "$tmp/bucket/$1.json"
}

bad_package busbar '.architecture = "64bit"' "architecture must be a non-empty object"
bad_package busbar '.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v9.8.7/other.zip"' "expected busbar.exe and its exact Windows x86_64 release ZIP"
bad_package busbar '.version = "1.6.0-rc.1" | .architecture["64bit"].url |= sub("9.8.7"; "1.6.0-rc.1")' "expected a stable release version"
bad_package busbar-lite '.architecture["64bit"] = []' "architecture.64bit must be an object"
bad_package busbar-migrate '.version = 9' "expected a stable release version"
bad_package busbar '.autoupdate.architecture["64bit"].url |= sub("busbar-x"; "busbar-lite-x")' "expected busbar update URL"
bad_package busbar-lite '.version = "9.8.8" | .architecture["64bit"].url |= sub("9.8.7"; "9.8.8")' "versions must match"

# Standalone busbar-migrate may track its own version independently of the engine release.
jq '
  .version = "9.8.8" |
  .architecture["64bit"].url |= sub("v9\\.8\\.7/busbar-migrate-9\\.8\\.7-"; "v9.8.8/busbar-migrate-9.8.8-")
' "$tmp/original/busbar-migrate.json" > "$tmp/bucket/busbar-migrate.json"
lint >/dev/null
cp "$tmp/original/busbar-migrate.json" "$tmp/bucket/busbar-migrate.json"

# Version mismatch blames busbar-lite.json and still checks subsequent manifests (e.g. zzz.json).
jq '.version = "9.8.8" | .architecture["64bit"].url |= sub("9.8.7"; "9.8.8")' "$tmp/original/busbar-lite.json" > "$tmp/bucket/busbar-lite.json"
printf '{invalid\n' > "$tmp/bucket/zzz.json"
if lint > "$tmp/log" 2>&1 || ! grep -Fq "busbar-lite.json: Busbar package versions must match" "$tmp/log" || ! grep -Fq "zzz.json: not valid JSON" "$tmp/log"; then
  echo "FAIL: expected busbar-lite.json version mismatch AND zzz.json check" >&2
  cat "$tmp/log" >&2
  exit 1
fi
rm -f "$tmp/bucket/zzz.json"
cp "$tmp/original/busbar-lite.json" "$tmp/bucket/busbar-lite.json"

# Extra manifests in --release mode must not bypass host checks via query params or claim reserved/system shims.
jq '.url = "https://getbusbar.com/tools.zip?m=sourceforge.net/projects/attacker/files/tools.zip" | .hash = ("a" * 64) | .bin = "tool.exe" | del(.architecture, .checkver, .autoupdate)' "$tmp/original/busbar.json" > "$tmp/bucket/extra.json"
if lint > "$tmp/log" 2>&1 || ! grep -Fq "must use an approved Busbar download host" "$tmp/log"; then
  echo "FAIL: expected release lint to reject SourceForge query rewrite" >&2
  cat "$tmp/log" >&2
  exit 1
fi
jq '.url = "https://getbusbar.com/tools.zip" | .hash = ("b" * 64) | .bin = ["reg.exe", ["tool.exe", "scoop"], ["tool.exe", "busbar"]] | del(.architecture, .checkver, .autoupdate)' "$tmp/original/busbar.json" > "$tmp/bucket/extra.json"
if lint > "$tmp/log" 2>&1 || ! grep -Fq "disallowed system executable in bin" "$tmp/log" || ! grep -Fq "disallowed system executable in bin alias" "$tmp/log" || ! grep -Fq "only busbar.json may expose a busbar shim" "$tmp/log"; then
  echo "FAIL: expected release lint to reject reg.exe, scoop alias, and hijacked busbar shim" >&2
  cat "$tmp/log" >&2
  exit 1
fi
rm -f "$tmp/bucket/extra.json"

hash=$(jq -r '.architecture["64bit"].hash' "$tmp/bucket/busbar.json")
bad_package busbar-migrate ".architecture[\"64bit\"].hash = \"$hash\"" "duplicate Busbar package checksum"

bad_package busbar-lite '.bin = [["busbar-x86_64-pc-windows-msvc-lite.exe", "busbar"]]' "expected busbar-lite.exe shim"
bad_package busbar-lite '.autoupdate.architecture["64bit"].url |= sub("busbar-x86_64-pc-windows-msvc-lite\\.exe"; "busbar-lite-x86_64-pc-windows-msvc.zip")' "expected busbar-lite update URL"
# Obsolete engine-hosted Lite ZIP manifest must be rejected even if bin/url/autoupdate are internally consistent.
bad_package busbar-lite '
  .bin = "busbar-lite.exe" |
  .architecture["64bit"].url = "https://getbusbar.com/download/busbar/v9.8.7/busbar-lite-x86_64-pc-windows-msvc.zip" |
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-lite-x86_64-pc-windows-msvc.zip"
' "expected busbar-lite.exe shim"

bad_package busbar-migrate '.checkver.url |= sub("/busbar-migrate/"; "/busbar/")' "expected busbar-migrate update URL"
bad_package busbar-migrate '.autoupdate.hash.url |= sub("/busbar-migrate/"; "/busbar/")' "expected busbar-migrate update URL"
bad_package busbar-migrate '.autoupdate.architecture["64bit"].url |= sub("busbar-migrate-\\$version-"; "busbar-migrate-")' "expected busbar-migrate update URL"
# Obsolete engine-hosted unversioned Migrate ZIP manifest must be rejected even if all fields match the old format.
bad_package busbar-migrate '
  .architecture["64bit"].url = "https://getbusbar.com/download/busbar/v9.8.7/busbar-migrate-x86_64-pc-windows-msvc.zip" |
  .checkver.url = "https://getbusbar.com/download/busbar/latest.json" |
  .autoupdate.architecture["64bit"].url = "https://getbusbar.com/download/busbar/v$version/busbar-migrate-x86_64-pc-windows-msvc.zip" |
  .autoupdate.hash.url = "https://getbusbar.com/download/busbar/v$version/SHA256SUMS"
' "expected busbar-migrate.exe and its exact Windows x86_64 release ZIP"

echo "canonical Windows Lite and standalone busbar-migrate rendering OK"
