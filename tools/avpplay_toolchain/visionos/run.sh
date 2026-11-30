#!/bin/sh
# run.sh device: build reVC for visionOS and install it on the player's Vision Pro, the way AVP Play
# (github.com/myMartek/avp-play) asks a toolchain to.
#
# AVP Play's side of the contract (core/Sources/AVPPlayCore/Toolchain.swift, buildAndInstall):
#   it runs `visionos/run.sh device` in this toolchain folder with PATH=/usr/bin:/bin:/usr/sbin:/sbin and
#     KLEPTON_TARGET     revc
#     KLEPTON_TEAM       the Apple Developer Team ID (10 characters; a free team works too)
#     KLEPTON_DEVICE     the Vision Pro's CoreDevice identifier
#     KLEPTON_BUNDLE_ID  the app's bundle id (optional: targets.py's `bundle`)
#     KLEPTON_APP_VERSION / KLEPTON_APP_BUILD   CFBundleShortVersionString / CFBundleVersion (optional)
#     KLEPTON_DISPLAY_OVERRIDE / KLEPTON_DISPLAY_SUFFIX   the app's name (optional)
#     KL_LX_GAME         the player's Vice City folder (the recipe's tree `game`; read only, used by stage_sync.py)
#     KLEPTON_ROOM_GUARD 1 or 0: whether the play area (Measure room, the wall at its edge) is on from the start (optional)
#     KL_SKIP_STAGE=1    AVP Play copies the game data itself afterwards (stage_sync.py); without it this script does
#   and it takes exit status 0 together with the line BUILD SUCCEEDED as success. A line starting with
#   `!! install FAILED:` means built but not installed; `!! signing:` a signing problem; anything else a build failure.
#   It then reads the built app's Info.plist and embedded.mobileprovision from
#   visionos/build/dd-device-<target>/Build/Products/Debug-xros/*.app.
#
# What this script does with that:
#   1. copies this repository (without .git) into a work folder, AVPPLAY_REVC_STATE (default ~/.avpplay/revc), so that
#      the picture, icon and name AVP Play chose never change the checkout itself;
#   2. runs the project's own ./setup.sh there: the engine (revc-visionos, at the release tag setup.sh names) goes to
#      <work>/Source/reVC, the prebuilt ANGLE and OpenAL Soft libraries are downloaded and checked by SHA-256 (first
#      run only; afterwards setup.sh only verifies);
#   3. puts AVP Play's start picture and icon into the copy, builds the Release app with the player's team and
#      installs it with devicectl.
# Nothing of the game is part of the app: the game data goes into the app's Documents/Game (stage_sync.py).
set -u

say() { printf '%s\n' "$*"; }
die() { say "!! build FAILED: $*"; exit 1; }

[ "${1:-}" = device ] || { say "usage: run.sh device   (see the comment at the top of this file)"; exit 2; }

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$HERE/../../.." && pwd)
PY=/usr/bin/python3
[ -f "$REPO/AvpViceCity.xcodeproj/project.pbxproj" ] || die "this toolchain is not inside a revc-visionos-app checkout ($REPO)"

TARGET=${KLEPTON_TARGET:-revc}
[ "$TARGET" = revc ] || die "this toolchain builds reVC only (target revc), not '$TARGET'"
TEAM=${KLEPTON_TEAM:-}
[ ${#TEAM} -eq 10 ] || die "KLEPTON_TEAM is not set to a 10-character Apple Developer Team ID"
DEVICE=${KLEPTON_DEVICE:-}
[ -n "$DEVICE" ] || { say "!! no physical Vision Pro: KLEPTON_DEVICE is not set"; exit 1; }
BUNDLE=${KLEPTON_BUNDLE_ID:-$("$PY" "$HERE/targets.py" "$TARGET" bundle)}
[ -n "$BUNDLE" ] || die "no bundle id"
NAME=${KLEPTON_DISPLAY_OVERRIDE:-$("$PY" "$HERE/targets.py" "$TARGET" display)}${KLEPTON_DISPLAY_SUFFIX:-}
case "$BUNDLE" in *[!A-Za-z0-9.-]*) die "the bundle id '$BUNDLE' has characters a bundle id cannot carry";; esac
for v in "${KLEPTON_APP_VERSION:-1}" "${KLEPTON_APP_BUILD:-1}"; do
  case "$v" in *[!A-Za-z0-9.]*) die "the app version or build stamp '$v' has characters a build setting cannot carry";; esac
done

WORK=${AVPPLAY_REVC_STATE:-$HOME/.avpplay/revc}
case "$WORK" in *" "*) die "the work folder has a blank in its path ($WORK); set AVPPLAY_REVC_STATE to a path without blanks";; esac
APPW="$WORK/AvpViceCity"
DD="$WORK/dd"
mkdir -p "$APPW" || die "cannot create $APPW"
T0=$(date +%s)
say "== revc: bundle $BUNDLE, team $TEAM, work folder $WORK"

# 1. The app's sources, as they are in this toolchain. What setup.sh fetched (ThirdParty binaries, its downloads)
#    stays in the copy; everything else follows this checkout exactly.
say "== revc: [1/4] copying the app's sources ..."
/usr/bin/rsync -a --delete \
  --exclude '/.git' --exclude '/build' --exclude '/tools/avpplay_toolchain/visionos/build' \
  --exclude '/tools/avpplay_toolchain/visionos/Assets.xcassets' --exclude '/tools/avpplay_toolchain/toolchain.json' \
  --exclude '/ThirdParty/.downloads' --exclude '/ThirdParty/ANGLE/*.xcframework' --exclude '/ThirdParty/openal-soft/lib/*.a' \
  --exclude 'xcuserdata' --exclude '.DS_Store' \
  "$REPO/" "$APPW/" || die "copying the sources to $APPW failed"

# 2. Engine and prebuilt libraries (the project's own script).
say "== revc: [2/4] engine and libraries (setup.sh; downloads on the first run) ..."
( cd "$APPW" && /bin/bash ./setup.sh ) || die "setup.sh failed (see above; on the first run it needs an internet connection)"

# 3. What AVP Play chose for this game: the start picture (the player's own: a custom image, or the art of their Steam
#    library) as StartHero.png in the app's resources, and the icon stack in place of the app's own. Written anew each
#    time, so that a changed or withdrawn picture reaches the app. The folder AvpPlayArt is inside the synchronized
#    group AvpViceCity, so Xcode takes whatever lies there as a resource.
ART="$APPW/AvpViceCity/AvpPlayArt"
rm -rf "$ART" && mkdir -p "$ART" || die "cannot prepare $ART"
HERO="$HERE/Assets.xcassets/StartHero-$TARGET.imageset/hero.png"
if [ -f "$HERO" ]; then cp "$HERO" "$ART/StartHero.png" || die "cannot copy the start picture"; say "== revc: start picture from AVP Play"; fi
ICON="$HERE/Assets.xcassets/AppIcon-$TARGET.solidimagestack"
if [ -f "$ICON/Contents.json" ]; then
  DEST="$APPW/AvpViceCity/Assets.xcassets/AppIcon.solidimagestack"
  rm -rf "$DEST" && cp -R "$ICON" "$DEST" || die "cannot copy the icon"
  say "== revc: icon from AVP Play"
fi
/usr/bin/plutil -replace CFBundleDisplayName -string "$NAME" "$APPW/AvpViceCity/Info.plist" || die "cannot set the app's name"

# 4. Build. generic/platform, not id=: the build must not depend on the device being awake. A team that has never had
#    a device cannot be given a profile at all; then once more FOR this device, the one form in which Xcode may
#    register it with the team.
say "== revc: [3/4] building the app ..."
LOG="$WORK/build.log"
SETTINGS="DEVELOPMENT_TEAM=$TEAM PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE CODE_SIGN_STYLE=Automatic"
[ -z "${KLEPTON_APP_VERSION:-}" ] || SETTINGS="$SETTINGS MARKETING_VERSION=$KLEPTON_APP_VERSION"
[ -z "${KLEPTON_APP_BUILD:-}" ] || SETTINGS="$SETTINGS CURRENT_PROJECT_VERSION=$KLEPTON_APP_BUILD"
# The play area (KLEPTON_ROOM_GUARD, AVP Play's "Measure room" setting for new games): 1 on from the start, 0 off until switched on
# in the app (Info.plist KLRoomGuardDefault). Anything else is left to the app's default (on).
case "${KLEPTON_ROOM_GUARD:-}" in 0|1) SETTINGS="$SETTINGS VC_ROOM_GUARD=$KLEPTON_ROOM_GUARD";; esac
build() {  # build <destination> [extra xcodebuild flags]
  D=$1; shift
  # shellcheck disable=SC2086
  xcodebuild -project "$APPW/AvpViceCity.xcodeproj" -scheme AvpViceCity-Release -configuration Release \
    -destination "$D" -derivedDataPath "$DD" -allowProvisioningUpdates "$@" $SETTINGS build > "$LOG" 2>&1
  RC=$?
  grep -E 'error:|\*\* BUILD' "$LOG" | tail -20
  return $RC
}
build 'generic/platform=visionOS'; RC=$?
if [ $RC -ne 0 ] && grep -qiE 'no devices from which to generate a provisioning profile|no devices registered' "$LOG"; then
  say "  the Apple team has no device registered yet - registering this headset and building again ..."
  build "id=$DEVICE" -allowProvisioningDeviceRegistration; RC=$?
  [ $RC -eq 0 ] || { say "!! signing: the Apple team has no registered device, and registering this Vision Pro did not work. Keep the headset on, unlocked and on the same Wi-Fi, then try again."; exit 1; }
fi
if [ $RC -ne 0 ]; then
  grep -qiE 'signing|provisioning profile|No Account for Team|code ?sign' "$LOG" && { say "!! signing: $(grep -iE 'error:' "$LOG" | tail -1 | cut -c1-200)"; exit 1; }
  die "xcodebuild failed (full log: $LOG)"
fi
APP="$DD/Build/Products/Release-xros/AvpViceCity.app"
[ -f "$APP/Info.plist" ] || die "no usable app at $APP"
[ -f "$APP/embedded.mobileprovision" ] || { say "!! signing: the app was built without a provisioning profile"; exit 1; }

# Where AVP Play looks for the built app (signing expiry, defaults).
PRODUCTS="$HERE/build/dd-device-$TARGET/Build/Products/Debug-xros"
mkdir -p "$PRODUCTS" && rm -rf "$PRODUCTS/AvpViceCity.app" && ln -s "$APP" "$PRODUCTS/AvpViceCity.app" || die "cannot link the app into $PRODUCTS"

say "== revc: [4/4] installing on the Vision Pro ..."
INSTALL_LOG="$HERE/build/install-$TARGET.log"
install_app() { xcrun devicectl device install app --device "$DEVICE" "$APP" > "$INSTALL_LOG" 2>&1; }
if ! install_app; then
  if grep -qiE 'provisioning profile|not registered|0xe8008015|0xe8008012' "$INSTALL_LOG"; then
    say "  this headset is not in the signing profile yet - registering it and signing again ..."
    build "id=$DEVICE" -allowProvisioningDeviceRegistration || { say "!! signing: registering this Vision Pro did not work"; exit 1; }
  else
    say "  install failed - once more in 5 s"
    sleep 5
  fi
  if ! install_app; then
    cat "$INSTALL_LOG"
    say "!! install FAILED: $(grep -iE 'error|failed' "$INSTALL_LOG" | tail -1 | cut -c1-200)"
    exit 1
  fi
fi
grep -E 'bundleID|installationURL|App installed' "$INSTALL_LOG" || true

if [ "${KL_SKIP_STAGE:-0}" != 1 ]; then
  say "== revc: copying the game data to the Vision Pro ..."
  KLEPTON_TARGET="$TARGET" KLEPTON_BUNDLE_ID="$BUNDLE" "$PY" "$HERE/stage_sync.py" --phase all --device "$DEVICE" || exit 1
fi

say "== revc: built and installed in $(( $(date +%s) - T0 )) s"
say "** BUILD SUCCEEDED **"
