#!/bin/sh
set -eu
tmp=$(mktemp -d "${TMPDIR:-/tmp}/render-release.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# Test-only release, with distinct digests computed from the asset names.
perl -MDigest::SHA=sha256_hex -e '
  for my $file ("busbar-v9.8.7.cdx.json", map { "$_-x86_64-pc-windows-msvc.zip" }
                qw(busbar-migrate busbar-lite busbar)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/good"
cp "$tmp/good" "$tmp/sums"
render() {
  perl scripts/render-release.pl "$1" "$tmp/sums" "${2:-$(shasum -a 256 "$tmp/sums" | awk '{print $1}')}" "$tmp/bucket"
}
reject_render() {
  if render "$@" > "$tmp/log" 2>&1 || [ -e "$tmp/bucket" ]; then
    echo "FAIL: unsafe release accepted" >&2
    exit 1
  fi
}
reject_render v9.8.7 bad-digest
reject_render v9.8.6
reject_render v9.8.7-rc.1
tail -1 "$tmp/good" >> "$tmp/sums"
reject_render v9.8.7
sed '/busbar-lite-/d' "$tmp/good" > "$tmp/sums"
reject_render v9.8.7
cp "$tmp/good" "$tmp/sums"
render v9.8.7
lint() { sh scripts/lint-manifests.sh --release --require-manifests "$tmp/bucket"; }
lint
for name in busbar busbar-lite busbar-migrate; do
  expected=$(awk -v file="$name-x86_64-pc-windows-msvc.zip" '$2 == file {print $1}' "$tmp/sums")
  jq -e --arg sha "$expected" '.architecture["64bit"].hash == $sha' "$tmp/bucket/$name.json" >/dev/null
done
bad_package() {
  jq "$2" "$tmp/original/$1.json" > "$tmp/bucket/$1.json"
  if lint > "$tmp/log" 2>&1 || ! grep -Fq "$3" "$tmp/log"; then
    cat "$tmp/log" >&2
    exit 1
  fi
  cp "$tmp/original/$1.json" "$tmp/bucket/$1.json"
}
cp -R "$tmp/bucket" "$tmp/original"
bad_package busbar '.architecture = "64bit"' "architecture must be a non-empty object"
bad_package busbar-lite '.architecture["64bit"] = []' "architecture.64bit must be an object"
bad_package busbar-migrate '.version = 9' "expected a stable release version"
bad_package busbar-lite '.bin = "busbar.exe"' "expected busbar-lite.exe"
bad_package busbar-migrate '.architecture["64bit"].url |= sub("-migrate"; "")' "expected busbar-migrate.exe"
bad_package busbar '.autoupdate.architecture["64bit"].url |= sub("busbar-x"; "busbar-lite-x")' "expected busbar update URL"
bad_package busbar-lite '.version = "9.8.8" | .architecture["64bit"].url |= sub("9.8.7"; "9.8.8")' "versions must match"
hash=$(jq -r '.architecture["64bit"].hash' "$tmp/bucket/busbar.json")
bad_package busbar-migrate ".architecture[\"64bit\"].hash = \"$hash\"" "duplicate Busbar package checksum"
echo "release rendering OK"

# Canonical 1.6.0 contract: raw Windows desktop Lite executable from the engine
# release, and standalone busbar-migrate ZIP from /download/busbar-migrate/v<version>/.
perl -MDigest::SHA=sha256_hex -e '
  for my $file (qw(busbar-v9.8.7.cdx.json busbar-x86_64-pc-windows-msvc.zip busbar-x86_64-pc-windows-msvc-lite.exe)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/engine.sums"
perl -MDigest::SHA=sha256_hex -e '
  for my $file (qw(busbar-migrate-9.8.7.cdx.json busbar-migrate-9.8.7-x86_64-pc-windows-msvc.zip)) {
    print sha256_hex($file), "  $file\n";
  }
' > "$tmp/migrate.sums"
engine_digest=$(shasum -a 256 "$tmp/engine.sums" | awk '{print $1}')
migrate_digest=$(shasum -a 256 "$tmp/migrate.sums" | awk '{print $1}')

# Fail-closed checks for standalone migrate inputs.
if perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest bad-digest \
    v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig" > "$tmp/log" 2>&1 || [ -e "$tmp/bad-mig" ]; then
  echo "FAIL: unapproved migrate SHA256SUMS accepted" >&2
  exit 1
fi
if perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" \
    v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig2" > "$tmp/log" 2>&1 || [ -e "$tmp/bad-mig2" ]; then
  echo "FAIL: --migrate-sums without --migrate-digest accepted" >&2
  exit 1
fi
sed '/busbar-migrate-9\.8\.7\.cdx\.json/d' "$tmp/migrate.sums" > "$tmp/migrate-nosbom.sums"
nosbom_digest=$(shasum -a 256 "$tmp/migrate-nosbom.sums" | awk '{print $1}')
if perl scripts/render-release.pl --migrate-sums "$tmp/migrate-nosbom.sums" --migrate-digest "$nosbom_digest" \
    v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/bad-mig3" > "$tmp/log" 2>&1 || [ -e "$tmp/bad-mig3" ]; then
  echo "FAIL: migrate SHA256SUMS without SBOM accepted" >&2
  exit 1
fi

perl scripts/render-release.pl --migrate-sums "$tmp/migrate.sums" --migrate-digest "$migrate_digest" \
  v9.8.7 "$tmp/engine.sums" "$engine_digest" "$tmp/canonical"
sh scripts/lint-manifests.sh --release --require-manifests "$tmp/canonical"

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

rm -rf "$tmp/bucket" "$tmp/original"
cp -R "$tmp/canonical" "$tmp/bucket"
cp -R "$tmp/canonical" "$tmp/original"
bad_package busbar-lite '.bin = [["busbar-x86_64-pc-windows-msvc-lite.exe", "busbar"]]' "expected busbar-lite.exe shim"
bad_package busbar-lite '.autoupdate.architecture["64bit"].url |= sub("busbar-x86_64-pc-windows-msvc-lite\\.exe"; "busbar-lite-x86_64-pc-windows-msvc.zip")' "expected busbar-lite update URL"
bad_package busbar-migrate '.checkver.url |= sub("/busbar-migrate/"; "/busbar/")' "expected busbar-migrate update URL"
bad_package busbar-migrate '.autoupdate.hash.url |= sub("/busbar-migrate/"; "/busbar/")' "expected busbar-migrate update URL"
bad_package busbar-migrate '.autoupdate.architecture["64bit"].url |= sub("busbar-migrate-\\$version-"; "busbar-migrate-")' "expected busbar-migrate update URL"
echo "canonical Windows Lite and standalone busbar-migrate rendering OK"
