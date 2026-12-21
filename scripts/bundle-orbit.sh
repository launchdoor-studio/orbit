#!/usr/bin/env bash
# Builds the Swift port and wraps it in Orbit.app, with the orbit logo as its
# icon. The Rust app (botttle) keeps its own scripts/bundle-macos.sh.
#
#   scripts/bundle-orbit.sh                    # release build, ad-hoc signed
#   scripts/bundle-orbit.sh --debug            # debug build
#   scripts/bundle-orbit.sh --sign "identity"  # sign with a specific identity
#   scripts/bundle-orbit.sh --sign auto        # the keychain's Developer ID
#   scripts/bundle-orbit.sh --notarize         # Developer ID, notarized and
#                                              # stapled, plus a zip to ship
#   scripts/bundle-orbit.sh --open             # also launch it
#   scripts/bundle-orbit.sh --out DIR          # write DIR/Orbit.app instead
#
# Everyday builds are ad-hoc signed: quick, and fine on this Mac. Other Macs
# need the notarized Developer ID build, which runs without a warning.
# Notarization goes through the App Store Connect key `asc` already holds.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
package="$root/swift"
configuration="release"
identity="-"
open_app=false
notarize=false
out=""

while [ $# -gt 0 ]; do
  case "$1" in
    --debug) configuration="debug" ;;
    --sign) identity="$2"; shift ;;
    --open) open_app=true ;;
    --notarize) notarize=true ;;
    --out) out="$2"; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

swift build --package-path "$package" -c "$configuration" --product Orbit
bin="$(swift build --package-path "$package" -c "$configuration" --show-bin-path)"
version="$(sed -n 's/.*static let version = "\(.*\)"/\1/p' "$package/Sources/OrbitCore/Identity.swift")"

app="${out:-$package/.build}/Orbit.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Orbit" "$app/Contents/MacOS/Orbit"
# libghostty's terminfo and shell integration, found through
# Contents/Resources/ghostty (TerminalEngine.swift).
resources="$package/Vendor/ghostty-resources"
if [ ! -d "$resources/ghostty" ]; then
  echo "missing $resources: run scripts/build-libghostty.sh first" >&2
  exit 1
fi
cp -R "$resources/ghostty" "$app/Contents/Resources/ghostty"
cp -R "$resources/terminfo" "$app/Contents/Resources/terminfo"
# SwiftPM's resource bundles (the logo, for the About panel).
for bundle in "$bin"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done

# The icon: every size macOS asks for, from the one source image, clipped to
# Apple's icon grid the same way the running app clips it (AppIcon.swift).
logo="$root/assets/orbit-logo.png"
work="$(mktemp -d)"
iconset="$work/orbit.iconset"
mkdir -p "$iconset"
swift - "$logo" "$work/icon-source.png" <<'SWIFT'
import AppKit

let arguments = CommandLine.arguments
guard let logo = NSImage(contentsOfFile: arguments[1]) else {
  FileHandle.standardError.write("cannot read \(arguments[1])\n".data(using: .utf8)!)
  exit(1)
}
// Apple's macOS icon grid: an 824-point rounded square centred on 1024.
let canvas = 1024, inset = 100.0, side = 824.0, corner = 185.4
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let shape = NSRect(x: inset, y: inset, width: side, height: side)
NSBezierPath(roundedRect: shape, xRadius: corner, yRadius: corner).addClip()
logo.draw(in: shape)
NSGraphicsContext.restoreGraphicsState()
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
SWIFT
for size in 16 32 128 256 512; do
  sips -Z "$size" "$work/icon-source.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" "$work/icon-source.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
# A name that changes with the logo stops macOS reusing a stale icon cache entry.
icon_name="orbit-$(shasum -a 256 "$logo" | cut -c1-12)"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/$icon_name.icns"
rm -rf "$work"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>orbit</string>
	<key>CFBundleDisplayName</key>
	<string>orbit</string>
	<key>CFBundleExecutable</key>
	<string>Orbit</string>
	<key>CFBundleIdentifier</key>
	<string>dev.orbit</string>
	<key>CFBundleIconFile</key>
	<string>$icon_name</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$version</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
PLIST

if $notarize && [ "$identity" = "-" ]; then identity="auto"; fi
if [ "$identity" = "auto" ]; then
  identity="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:.*\)".*/\1/p' | head -1)"
  if [ -z "$identity" ]; then
    echo "no Developer ID Application certificate in the keychain" >&2
    exit 1
  fi
fi
if [ "$identity" = "-" ]; then
  codesign --force --sign - "$app" >/dev/null
else
  # The hardened runtime is what notarization requires; orbit needs none of
  # the exceptions it turns off. The secure timestamp keeps the signature
  # valid after the certificate expires.
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
  codesign --verify --strict --verbose=2 "$app"
  echo "signed with: $identity"
fi

if $notarize; then
  dist="$package/.build/dist"
  mkdir -p "$dist"
  zip="$dist/Orbit-$version.zip"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  asc notarization submit --file "$zip" --wait --output table
  # Stapling fails unless Apple accepted the submission, so this is also the
  # check that it did. The shipped zip is made again, with the ticket in it.
  xcrun stapler staple "$app"
  spctl --assess --type execute --verbose=2 "$app"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  echo "$zip"
fi
echo "$app"
if $open_app; then open "$app"; fi
