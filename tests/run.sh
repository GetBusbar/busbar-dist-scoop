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
expect_pass toplevel    # url and hash at the top level: Scoop needs no architecture block
expect_pass arch        # url and hash per architecture
expect_fail no-hash "hash"
expect_fail arch-no-url "url"
expect_fail no-version "version"
expect_fail bad-json "not valid JSON"
# An empty bucket passes, but says so instead of passing silently.
out=$(sh "$lint" "$fx/empty" 2>&1) && case $out in *"no manifests"*) echo "ok: empty bucket announced" ;; *) echo "FAIL: empty bucket passed silently"; fail=1 ;; esac || { echo "FAIL: empty bucket refused: $out"; fail=1; }
exit $fail
