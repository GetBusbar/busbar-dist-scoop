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
cd "$dir"
curl -fsSL --proto '=https' --max-time 120 --retry 2 -o jq.download \
  "https://github.com/jqlang/jq/releases/download/jq-1.8.2/$asset"
if command -v sha256sum >/dev/null 2>&1; then
  printf '%s  jq.download\n' "$sum" | sha256sum -c -
else
  printf '%s  jq.download\n' "$sum" | shasum -a 256 -c -
fi
chmod 700 jq.download
mv jq.download jq
