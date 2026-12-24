#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "error: $*" >&2; exit 1; }
identity="${PM_SIGN_IDENTITY:-}"
unsigned=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --unsigned) unsigned=1; shift ;;
    --identity) [[ $# -ge 2 ]] || fail "missing identity"; identity="$2"; shift 2 ;;
    --help|-h) echo "Usage: bash scripts/build-app.sh [--unsigned] [--identity HASH]"; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done
if [[ "$(uname -s)" != Darwin ]]; then echo '需要 macOS 和 Xcode。' >&2; exit 1; fi
source scripts/signing-common.sh
if [[ "$unsigned" == 0 ]]; then resolve_sign_identity; fi
# Import the supplied icon catalog before Xcode plans the resource build.
# Rounded PNGs are the default for a single app supporting macOS 14 and later.
# Do not select by the build host OS: the resulting app may run on another OS.
case "${PM_APP_ICON_STYLE:-rounded}" in
  rounded) ICON_VARIANT=B_Rounded_Squircle ;;
  square) ICON_VARIANT=A_FullBleed_Square ;;
  *) echo 'error: PM_APP_ICON_STYLE must be rounded or square' >&2; exit 1 ;;
esac
ICON_SOURCE="$PWD/AppIcons/$ICON_VARIANT/AppIcon.appiconset"
SOURCE_ASSETS="$PWD/Sources/ProjectManagerApp/Assets.xcassets"
STAGED_PARENT="$PWD/DerivedData/PackagingAssets"
STAGED_ASSETS="$STAGED_PARENT/Assets.xcassets"
if [[ ! -s "$ICON_SOURCE/Contents.json" ]]; then
  echo "error: missing app icon catalog: $ICON_SOURCE/Contents.json" >&2; exit 1
fi
for size in 16 32 128 256 512; do
  for suffix in '' '@2x'; do
    image="$ICON_SOURCE/icon_${size}x${size}$suffix.png"
    if [[ ! -s "$image" ]]; then
      echo "error: missing app icon: $image" >&2; exit 1
    fi
  done
done
mkdir -p "$STAGED_ASSETS/AppIcon.appiconset"
# Keep other asset sets, if added in future, but never use the old AppIcon.
# Copy bytes verbatim, including alpha, without padding, rescaling or masking.
/usr/bin/rsync -a --checksum --delete --exclude='/AppIcon.appiconset/' "$SOURCE_ASSETS/" "$STAGED_ASSETS/"
/usr/bin/rsync -a --checksum --delete "$ICON_SOURCE/" "$STAGED_ASSETS/AppIcon.appiconset/"
printf 'App icon: %s\n' "$ICON_SOURCE"
LOG="$PWD/build-release.log"
if ! xcodebuild -skipPackagePluginValidation -project ProjectManager.xcodeproj -scheme ProjectManager -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$PWD/DerivedData" PM_APPICON_ASSETS_DIR="$STAGED_PARENT" CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$LOG"; then
  printf '\n编译失败，完整日志：%s\n' "$LOG" >&2
  grep -nE 'error:|fatal error:|File name too long|PhaseScriptExecution failed|BUILD FAILED|Build failed|DESERIALIZATION FAILURE|While running pass|While deserializing SIL function|result not found|Cross-reference to module|Please submit a bug report' "$LOG" >&2 || true
  exit 1
fi
APP="$PWD/DerivedData/Build/Products/Release/ProjectManager.app"
if [[ ! -s "$APP/Contents/Resources/AppIcon.icns" && ! -s "$APP/Contents/Resources/Assets.car" ]]; then
  echo "error: compiled app icon missing in $APP" >&2; exit 1
fi
if [[ ! -s "$APP/Contents/Resources/jenkins-build.sh" ]]; then
  echo "error: Jenkins build script missing in $APP" >&2; exit 1
fi
if [[ "$unsigned" == 0 ]]; then
  sign_app "$APP"
  echo "Developer ID 签名完成（未公证）"
else
  echo "未执行 Developer ID 签名"
fi
printf 'App: %s\n' "$APP"
