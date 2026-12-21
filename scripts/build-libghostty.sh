#!/usr/bin/env bash
# Fetches Ghostty at a pinned release and builds libghostty as
# swift/Vendor/GhosttyKit.xcframework, which the Swift port links against.
#
# Pinned to v1.3.1: it is the newest release that builds with Zig 0.15.2.
# v1.4.0 needs Zig 0.17. Bump both together.
#
# Two workarounds for building it with Xcode 27's toolchain:
# - scripts/libtool-shim merges the static archives with `zig ar`, because
#   Xcode 27's libtool silently drops Zig's unaligned archive members.
# - The build's `ghostty-vt` library fails to compile Zig's bundled libc++
#   against the macOS 27 SDK. orbit doesn't link it, and the xcframework is a
#   separate step, so that failure is tolerated and the xcframework is checked
#   for the symbols orbit needs instead.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tag="v1.3.1"
commit="332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28"
src="$root/swift/Vendor/ghostty"

if [ ! -d "$src/.git" ]; then
  git clone --depth 1 --branch "$tag" https://github.com/ghostty-org/ghostty.git "$src"
fi
git -C "$src" fetch --depth 1 origin tag "$tag" -q
git -C "$src" checkout -q "$commit"

# The local cache is cleared because zig would otherwise reuse merged archives
# made by the real libtool: changing PATH does not invalidate them.
rm -rf "$src/macos/GhosttyKit.xcframework" "$src/zig-out" "$src/.zig-cache"
(
  cd "$src"
  PATH="$root/scripts/libtool-shim:$PATH" zig build \
    -Doptimize=ReleaseFast \
    -Demit-xcframework=true \
    -Dxcframework-target=native \
    -Demit-macos-app=false
) || echo "zig build reported a failure; checking the xcframework itself" >&2

lib="$src/macos/GhosttyKit.xcframework/macos-arm64/libghostty-fat.a"
# Listed once: `nm | grep -q` would fail under pipefail when grep exits early.
symbols="$(nm -g "$lib" 2>/dev/null || true)"
for symbol in _ghostty_init _ghostty_app_new _ghostty_surface_new _FT_Init_FreeType; do
  if ! grep -q " T $symbol\$" <<<"$symbols"; then
    echo "libghostty is incomplete: $symbol is missing from $lib" >&2
    exit 1
  fi
done

vendor="$root/swift/Vendor"
rm -rf "$vendor/GhosttyKit.xcframework" "$vendor/ghostty-resources"
cp -R "$src/macos/GhosttyKit.xcframework" "$vendor/GhosttyKit.xcframework"
# terminfo, shell integration and themes, which libghostty reads at run time.
cp -R "$src/zig-out/share" "$vendor/ghostty-resources"
echo "$vendor/GhosttyKit.xcframework"
