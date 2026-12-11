#!/bin/sh
# Self-test of scripts/lint-manifests.sh against tests/fixtures: each case must pass or fail as named, and a
# failure must name the manifest and the reason. Runs in CI even while bucket/ holds no manifest yet.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
lint="$root/scripts/lint-manifests.sh"
fx="$root/tests/fixtures"
fail=0
expect_pass() {
  if out=$(sh "$lint" "$fx/$1" 2>&1); then echo "ok: $1 passes"; else echo "FAIL: $1 must pass: $out"; fail=1; fi
}
expect_fail() { # case, text the output must contain
  if out=$(sh "$lint" "$fx/$1" 2>&1); then
    echo "FAIL: $1 must be refused"; fail=1
  else
    case $out in
      *"$fx/$1/busbar.json"*"$2"*) echo "ok: $1 refused ($2)" ;;
      *) echo "FAIL: $1 refused without naming the file and \"$2\": $out"; fail=1 ;;
    esac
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
expect_fail bad-semver "semver"
expect_fail no-description "missing description"
expect_fail no-license "missing license"

# Negative cases: URL scheme and hash format
expect_fail arch-no-url "missing url"
expect_fail no-hash "missing hash"
expect_fail http-homepage "homepage must be an https:// URL"
expect_fail http-url "must be an https:// URL"
expect_fail http-autoupdate "autoupdate.hash.url must be an https:// URL"
expect_fail bad-hash-short "64-char lowercase hex sha256"
expect_fail bad-hash-upper "64-char lowercase hex sha256"

# Negative cases: bin presence, path traversal, unexpected executables, extract_dir traversal
expect_fail no-bin "missing bin"
expect_fail empty-bin "bin must be non-empty"
expect_fail bin-traversal "unsafe path in bin"
expect_fail bin-drive-path "unsafe path in bin"
expect_fail bin-script-ext "unexpected executable in bin"
expect_fail bin-system-exe "disallowed system executable in bin"
expect_fail bin-tuple-args "without extra arguments"
expect_fail extract-dir-traversal "unsafe path in extract_dir"
expect_fail extract-dir-abs "unsafe path in extract_dir"

# An empty bucket passes, but says so instead of passing silently.
out=$(sh "$lint" "$fx/empty" 2>&1) && case $out in *"no manifests"*) echo "ok: empty bucket announced" ;; *) echo "FAIL: empty bucket passed silently"; fail=1 ;; esac || { echo "FAIL: empty bucket refused: $out"; fail=1; }
exit $fail
