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
