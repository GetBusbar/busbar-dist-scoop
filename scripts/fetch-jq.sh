#!/bin/sh
# Checksums from jq-1.8.2/sha256sum.txt in the jqlang/jq release.
set -eu
dir=${1:?usage: fetch-jq.sh PRIVATE_JOB_DIRECTORY}
case "$(uname -sm)" in
  'Darwin arm64')   asset=jq-macos-arm64; sum=2d75340ba57a4b4b4c8708a21c2dc8e958a48aaa8bba13b27f77f6e4c0eca07e ;;
  'Darwin x86_64')  asset=jq-macos-amd64; sum=e94b266e3c26690550006abe63152b782280f4e14374accdf04cbde844f00bc0 ;;
  'Linux aarch64')  asset=jq-linux-arm64; sum=8b85c817833814ddca00a144c33705546355afccf0cf39b188f3cdb48b852309 ;;
  'Linux x86_64')   asset=jq-linux-amd64; sum=b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f ;;
  *) echo "No jq release pin for $(uname -sm)" >&2; exit 1 ;;
esac
case "$dir" in
  /*) ;;
  *) dir="./$dir" ;;
esac
cd "$dir"
MAX_BYTES=20971520
stage=
cancelled=0
trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi' 0
trap 'cancelled=1' HUP INT TERM
stage=$(mktemp -d ./.fetch-jq.XXXXXX)
if [ "$cancelled" -ne 0 ]; then
  exit 1
fi
trap 'exit 1' HUP INT TERM
# A signal between the check above and the trap switch only set the flag.
if [ "$cancelled" -ne 0 ]; then
  exit 1
fi
chmod 700 "$stage"
(
  cd "$stage"
  # A success marker carries curl status across the POSIX shell pipeline.
  (curl -q -fsSL --proto '=https' --max-time 120 --max-filesize "$MAX_BYTES" \
    "https://github.com/jqlang/jq/releases/download/jq-1.8.2/$asset" &&
    : > jq.download-ok) | head -c "$((MAX_BYTES + 1))" > jq.download
  if ! bytes=$(wc -c < jq.download) || ! [ "$bytes" -le "$MAX_BYTES" ] || [ ! -f jq.download-ok ]; then
    echo "jq download failed or exceeded $MAX_BYTES bytes" >&2
    exit 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s  jq.download\n' "$sum" | sha256sum -c -
  else
    printf '%s  jq.download\n' "$sum" | shasum -a 256 -c -
  fi
  chmod 755 jq.download
)
if [ -d jq ]; then
  echo "jq install destination is a directory" >&2
  exit 1
fi
mv -f "$stage/jq.download" jq
if ! [ -f jq ] || ! [ -x jq ] || [ -L jq ]; then
  echo "jq install destination must be an executable regular file" >&2
  exit 1
fi
