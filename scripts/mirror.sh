#!/bin/sh
# Scrubbed one-way GitHub mirror via prebuilt busbar-release (pinned SHA256).
set -eu

REV="6668cb005492f9c8c6e6feb3a223c5ff0c7c2ec8"
case "$(uname -sm)" in
  "Darwin arm64")                 target="aarch64-apple-darwin";     sum="4bacf67ac8b5866e278ba3892bfa1441fc65c780d3a818601f4ee42c6a6d391b" ;;
  "Darwin x86_64")                target="x86_64-apple-darwin";      sum="42de2dccb988e34d8a3c801545744c94422d6200a20cedc24cbe13f3c6aa0d91" ;;
  "Linux aarch64"|"Linux arm64")  target="aarch64-unknown-linux-gnu"; sum="c6d65e55e8b8585bdd59fb64acde7c77b08b6f4b540e113b90aaae2342df0353" ;;
  "Linux x86_64")                 target="x86_64-unknown-linux-gnu"; sum="88a85eec54e8a8f5b094c73457fb63c3d4183ee4bc5d093198a6422b8381bf93" ;;
  *) echo "mirror: unsupported host $(uname -sm)" >&2; exit 1 ;;
esac

work=
cleanup() {
  rc=$?
  if [ -n "$work" ]; then rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "${TMPDIR:-/tmp}/busbar-mirror-XXXXXX")
chmod 700 "$work"
hdr="$work/job-token.h"

if [ -n "${CI_COMMIT_BRANCH:-}" ] && [ -n "${CI_COMMIT_SHA:-}" ]; then
  expected_ref="refs/heads/$CI_COMMIT_BRANCH"
  ls_out=$(git ls-remote --exit-code --heads origin "$expected_ref") \
    || { echo "mirror: cannot determine remote head for $expected_ref" >&2; exit 1; }
  remote_sha=$(printf '%s\n' "$ls_out" | awk -v ref="$expected_ref" '$2 == ref { print $1; exit }')
  if [ -z "$remote_sha" ]; then
    echo "mirror: exact ref $expected_ref not found in remote heads" >&2
    exit 1
  fi
  if [ "$remote_sha" != "$CI_COMMIT_SHA" ]; then
    echo "mirror: skipping stale commit $CI_COMMIT_SHA (head of $CI_COMMIT_BRANCH is $remote_sha)"
    exit 0
  fi
fi

if [ -z "${CI_JOB_TOKEN:-}" ]; then
  echo "mirror: CI_JOB_TOKEN is required" >&2
  exit 1
fi
if [ -z "${CI_API_V4_URL:-}" ]; then
  echo "mirror: CI_API_V4_URL is required" >&2
  exit 1
fi
(umask 077; printf 'JOB-TOKEN: %s\n' "$CI_JOB_TOKEN" > "$hdr")
bin="busbar-release-$target"
url="$CI_API_V4_URL/projects/29/packages/generic/busbar-release-tools/$REV/$bin"

MAX_BYTES=104857600
echo "mirror: fetching $bin @ $REV"
# curl's own --retry appends to piped output, so each attempt truncates the file instead.
# -q must come first so ~/.curlrc cannot weaken TLS for the request carrying the job token.
attempt=1
while
  rm -f "$work/download.ok" "$work/curl.rc"
  {
    curl -q -fsS -m 300 --proto =https --max-filesize "$MAX_BYTES" \
      -H @"$hdr" "$url" && : > "$work/download.ok"
    echo $? > "$work/curl.rc"
  } | head -c "$((MAX_BYTES + 1))" > "$work/$bin"
  curl_rc=1
  if [ -f "$work/curl.rc" ]; then
    curl_rc=$(cat "$work/curl.rc")
  fi
  [ ! -f "$work/download.ok" ] && [ "$attempt" -lt 4 ] && [ "$curl_rc" -ne 63 ] &&
    bytes=$(wc -c < "$work/$bin") && [ "$bytes" -le "$MAX_BYTES" ]
do
  attempt=$((attempt + 1))
  sleep 2
done
if ! bytes=$(wc -c < "$work/$bin") || ! [ "$bytes" -le "$MAX_BYTES" ] || [ ! -f "$work/download.ok" ]; then
  echo "mirror: download failed or exceeded $MAX_BYTES bytes" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  printf '%s  %s\n' "$sum" "$work/$bin" | sha256sum -c -
else
  printf '%s  %s\n' "$sum" "$work/$bin" | shasum -a 256 -c -
fi

chmod 755 "$work/$bin"
rm -f "$hdr"
"$work/$bin" mirror
