#!/usr/bin/env bash
# build_and_sign.sh — compile, bundle, and Developer-ID-sign GoCodeNotifier.app,
# then drop the SIGNED bundle into the npm package's `assets/` dir so it ships in
# the published tarball (the whole point: a pre-signed notifier through `npx`,
# no compiler / Developer ID needed on the end-user's machine).
#
# This is a BUILD-TIME (maintainer) script — it is NOT run on the user's machine.
# It runs on the maintainer's Mac, which has the Developer ID cert in its keychain.
#
# Output: tools/gocode-notify/assets/GoCodeNotifier.app  (signed, hardened runtime)
#
# Re-run whenever main.swift / Info.plist / the icon change, then `npm publish`.
#
# Env overrides:
#   SIGN_IDENTITY  — codesign identity (default: the Developer ID Application cert)
#   SKIP_SIGN=1    — build an UNSIGNED bundle (CI without the cert; for a smoke
#                    build only — the unsigned bundle can't pop the Allow dialog).
#   NOTARIZE=1     — additionally submit for notarization + staple (needs creds;
#                    see NOTARIZE_PROFILE). Off by default (signing is enough for
#                    the Allow dialog; notarization removes the Gatekeeper warning
#                    on first launch and is recommended before a public release).
#   NOTARIZE_PROFILE — `xcrun notarytool` keychain profile name (default gocode-notary)
set -euo pipefail

# ── locate ourselves + the package ───────────────────────────────────────────
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$HERE/GoCodeNotifier"
PKG_DIR="$(cd "$HERE/../.." && pwd)"            # tools/gocode-notify
ASSETS_DIR="$PKG_DIR/assets"
APP_NAME="GoCodeNotifier"
APP_BUNDLE="$ASSETS_DIR/$APP_NAME.app"
# DISTINCT from the legacy applet's com.gocode.notify.desktop on purpose — the
# signed helper owns its own notification identity (see Info.plist + mac_helper.ts).
BUNDLE_ID="com.gocode.notify.helper"

# The Developer ID Application cert installed on the maintainer's Mac. Override
# with SIGN_IDENTITY if the team/cert changes.
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: BIGSMS Pty Ltd (88DC7KFY7M)}"

echo "==> GoCodeNotifier build"
echo "    source:  $SRC_DIR"
echo "    output:  $APP_BUNDLE"

# ── 1. compile the Swift CLI for both arches (universal) ─────────────────────
# A universal binary (arm64 + x86_64) so the SAME published tarball runs on both
# Apple Silicon and Intel Macs. swiftc ships with the Xcode command-line tools.
BUILD_TMP="$(mktemp -d)"
trap 'rm -rf "$BUILD_TMP"' EXIT
BIN_ARM="$BUILD_TMP/$APP_NAME.arm64"
BIN_X86="$BUILD_TMP/$APP_NAME.x86_64"
BIN_UNIVERSAL="$BUILD_TMP/$APP_NAME"

echo "==> Compiling (arm64)…"
swiftc -O -target arm64-apple-macos11.0 \
  -framework AppKit -framework UserNotifications -framework Foundation \
  -o "$BIN_ARM" "$SRC_DIR/main.swift"

# x86_64 slice is best-effort: if the SDK can't cross-compile (rare), ship arm64
# only rather than failing the whole build on a maintainer's Apple Silicon Mac.
if swiftc -O -target x86_64-apple-macos11.0 \
  -framework AppKit -framework UserNotifications -framework Foundation \
  -o "$BIN_X86" "$SRC_DIR/main.swift" 2>/dev/null; then
  echo "==> Linking universal binary (arm64 + x86_64)…"
  lipo -create -output "$BIN_UNIVERSAL" "$BIN_ARM" "$BIN_X86"
else
  echo "    (x86_64 slice unavailable — shipping arm64-only)"
  cp "$BIN_ARM" "$BIN_UNIVERSAL"
fi

# ── 2. assemble the .app bundle ──────────────────────────────────────────────
echo "==> Assembling $APP_NAME.app…"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_UNIVERSAL" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$SRC_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Icon: convert the bundled brand PNG → AppIcon.icns (best-effort; the app still
# works name-branded if the icon is missing). `sips` ships with macOS.
if [ -f "$ASSETS_DIR/gocode-icon.png" ]; then
  sips -s format icns "$ASSETS_DIR/gocode-icon.png" \
    --out "$APP_BUNDLE/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 \
    || echo "    (icon conversion skipped — app is name-branded only)"
fi

# Brand notification sound: UNNotificationSound(named:) resolves a file from the
# app bundle's Contents/Resources. Ship the SAME chime the phone push uses so the
# computer banner sounds identical. The file is `gocodechime.caf` (PCM Int16) and
# the helper references it by base name WITHOUT the extension (an Apple
# requirement). Best-effort: if missing, the helper falls back to the default.
if [ -f "$ASSETS_DIR/gocodechime.caf" ]; then
  cp "$ASSETS_DIR/gocodechime.caf" "$APP_BUNDLE/Contents/Resources/gocodechime.caf" \
    || echo "    (brand sound copy skipped — banner uses the default sound)"
fi

# ── 3. Developer-ID-sign with the Hardened Runtime ───────────────────────────
if [ "${SKIP_SIGN:-0}" = "1" ]; then
  echo "==> SKIP_SIGN=1 — leaving the bundle UNSIGNED (smoke build only)."
else
  echo "==> Signing with: $SIGN_IDENTITY"
  codesign --force --options runtime --timestamp \
    --entitlements "$SRC_DIR/GoCodeNotifier.entitlements" \
    --identifier "$BUNDLE_ID" \
    --sign "$SIGN_IDENTITY" \
    "$APP_BUNDLE"

  echo "==> Verifying signature…"
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
  # Gatekeeper assessment is informational here: a freshly-signed-but-not-yet-
  # notarized bundle is rejected by `spctl` until notarization. We print it so the
  # maintainer sees the state but do NOT fail the build on it (NOTARIZE=1 fixes it).
  spctl --assess --type execute --verbose=4 "$APP_BUNDLE" 2>&1 || true
fi

# ── 4. optional: notarize + staple (removes the first-launch Gatekeeper warning)
if [ "${NOTARIZE:-0}" = "1" ] && [ "${SKIP_SIGN:-0}" != "1" ]; then
  PROFILE="${NOTARIZE_PROFILE:-gocode-notary}"
  echo "==> Notarizing (profile: $PROFILE)…"
  ZIP="$BUILD_TMP/$APP_NAME.zip"
  ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
  echo "==> Stapling…"
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
fi

echo ""
echo "==> Done. Signed bundle at:"
echo "    $APP_BUNDLE"
echo "    (commit it so it ships in the npm tarball; re-run after editing main.swift.)"
