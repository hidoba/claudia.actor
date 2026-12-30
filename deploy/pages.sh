#!/usr/bin/env bash
# Cloudflare Pages runs this from the repository root on pushes to claudia.
set -euo pipefail

if ! command -v zig >/dev/null || [[ "$(zig version)" != "0.17.1" ]]; then
  toolchain=$(mktemp -d)
  trap 'rm -rf -- "$toolchain"' EXIT
  release=zig-x86_64-linux-0.17.1
  curl -fsSL --retry 3 -o "$toolchain/zig.tar.xz" "https://ziglang.org/download/0.17.1/$release.tar.xz"
  echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  $toolchain/zig.tar.xz" | sha256sum -c -
  tar -xf "$toolchain/zig.tar.xz" -C "$toolchain"
  export PATH="$toolchain/$release:$PATH"
fi

zig build -j2 -Dhair -Dperformance install test --summary all
node deploy/prepare.mjs
