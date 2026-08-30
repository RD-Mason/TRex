#!/usr/bin/env bash
#
# Build and install a locally signed TRex.
#
# Building without amebalabs' certificate needs three things handled:
#   1. Signing falls back to ad-hoc, so the Team-ID scoped App Group entitlement has
#      to go — TRex-SelfSigned.entitlements is the same file minus that key.
#      Preferences.swift migrates existing settings out of the container on first run.
#   2. Bundled frameworks still carry the original Team ID; dyld refuses to load them
#      into an ad-hoc signed process, so they must be re-signed from the inside out.
#   3. Swift macros need -skipMacroValidation, since nothing has approved them here.
#
set -euo pipefail
cd "$(dirname "$0")/.."

DERIVED="./build"
ENTITLEMENTS="TRex/Resources/TRex-SelfSigned.entitlements"
APP="$DERIVED/Build/Products/Release/TRex.app"

# Prefer a local certificate over ad-hoc. Ad-hoc pins the designated requirement to
# the binary's cdhash, so TCC treats every rebuild as a new app and Screen Recording
# has to be re-granted each time. A certificate pins it to the identifier plus the
# certificate hash, which rebuilds do not change.
CERT_NAME="TRex Local Signing"
if security find-certificate -c "$CERT_NAME" >/dev/null 2>&1; then
    SIGN_IDENTITY="$CERT_NAME"
    echo "Signing identity: $CERT_NAME (permissions persist across rebuilds)"
else
    SIGN_IDENTITY="-"
    echo "Signing identity: ad-hoc — run Scripts/create-signing-cert.sh once to stop"
    echo "  having to re-grant Screen Recording after every rebuild."
fi

echo "==> Building (Release)"
# Entitlements are applied at the final codesign step, not here: passing
# CODE_SIGN_ENTITLEMENTS to xcodebuild leaks it into every SPM dependency target,
# where the relative path resolves under their checkout directory and the build dies.
BUILD_LOG="$DERIVED/xcodebuild.log"
mkdir -p "$DERIVED"
set +e
xcodebuild -project TRex.xcodeproj -scheme TRex -configuration Release \
    -derivedDataPath "$DERIVED" -skipMacroValidation \
    CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
    PROVISIONING_PROFILE_SPECIFIER="" \
    build > "$BUILD_LOG" 2>&1
BUILD_STATUS=$?
set -e
grep -E "error:" "$BUILD_LOG" | head -10 || true
if [ $BUILD_STATUS -ne 0 ]; then
    echo "Build failed (full log: $BUILD_LOG)"
    exit 1
fi
echo "    BUILD SUCCEEDED"

[ -d "$APP" ] || { echo "Build produced no app bundle"; exit 1; }

echo "==> Re-signing embedded frameworks"
# Inside out: a framework signed after its host invalidates the host's seal.
find "$APP/Contents/Frameworks" -maxdepth 1 \
    \( -name "*.framework" -o -name "*.dylib" \) -print0 2>/dev/null |
while IFS= read -r -d '' framework; do
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$framework" 2>/dev/null || true
done
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
    --entitlements "$ENTITLEMENTS" "$APP" 2>/dev/null

echo "==> Carrying over existing settings"
# The suite name is Team-ID scoped: an officially signed TRex stores preferences in
# ~/Library/Group Containers/<group>/..., a self-signed one falls back to
# ~/Library/Preferences/<group>.plist. Copying is done here rather than inside the app
# because macOS only lets a process into a Group Container when it holds that App
# Group entitlement — which is exactly what a self-signed build cannot have. This
# script runs as the user, so it can read both.
SUITE="X93LWC49WV.TRex.preferences"
CONTAINER_PLIST="$HOME/Library/Group Containers/$SUITE/Library/Preferences/$SUITE.plist"
FALLBACK_PLIST="$HOME/Library/Preferences/$SUITE.plist"
if [ -f "$CONTAINER_PLIST" ] && [ ! -f "$FALLBACK_PLIST" ]; then
    cp "$CONTAINER_PLIST" "$FALLBACK_PLIST"
    killall cfprefsd 2>/dev/null || true   # drop the cached (empty) view of the domain
    echo "    Copied settings from the App Group container"
elif [ -f "$FALLBACK_PLIST" ]; then
    echo "    Existing settings already in place, left untouched"
else
    echo "    No previous settings found, starting fresh"
fi

echo "==> Installing to /Applications"
pkill -x TRex 2>/dev/null || true
sleep 1
rm -rf /Applications/TRex.app
cp -R "$APP" /Applications/TRex.app
xattr -dr com.apple.quarantine /Applications/TRex.app 2>/dev/null || true

echo ""
echo "Installed. Entitlements now carried by the app:"
codesign -d --entitlements - /Applications/TRex.app 2>/dev/null |
    tr -d '\0' | grep "Key]" | sed 's/.*\[Key\] /  /'
echo ""
echo "Launch with: open -a TRex"
