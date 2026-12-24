#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "error: $*" >&2; exit 1; }
profile="${PM_NOTARY_PROFILE:-AC_NOTARY}"
identity="${PM_SIGN_IDENTITY:-}"
skip=0
sign_only=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-build) skip=1; shift ;;
    --sign-only) sign_only=1; shift ;;
    --profile) [[ $# -ge 2 ]] || fail "missing profile"; profile="$2"; shift 2 ;;
    --identity) [[ $# -ge 2 ]] || fail "missing identity"; identity="$2"; shift 2 ;;
    --help|-h) echo "Usage: bash scripts/release-app.sh [--skip-build] [--sign-only] [--profile NAME] [--identity HASH]"; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done
[[ "$(uname -s)" == Darwin ]] || fail "需要 macOS 和 Xcode"
if [[ -z "$identity" ]]; then
  identities="$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')"
  [[ -n "$identities" ]] || fail "未找到有效 Developer ID Application 证书"
  [[ "$(printf '%s\n' "$identities" | wc -l | tr -d ' ')" == 1 ]] || fail "存在多个证书，请使用 --identity HASH"
  identity="$identities"
fi
security find-identity -v -p codesigning | grep -F "$identity" | grep 'Developer ID Application:' >/dev/null || fail "无效 Developer ID Application 签名身份"
if [[ "$sign_only" == 0 ]]; then
  xcrun notarytool history --keychain-profile "$profile" >/dev/null
fi
mkdir -p dist
work="$(mktemp -d "$PWD/dist/.release.XXXXXXXX")"
# Keep failed staging output for diagnosis; never publish it as a successful release.
trap 'echo "工作目录: $work"' EXIT
exec > >(tee "$work/release.log") 2>&1
[[ "$skip" == 1 ]] || bash scripts/build-app.sh
source_app="$PWD/DerivedData/Build/Products/Release/ProjectManager.app"
app="$work/ProjectManager.app"
[[ -d "$source_app" ]] || fail "未找到编译产物"
ditto "$source_app" "$app"
[[ -x "$app/Contents/Helpers/JenkinsHelper" ]] || fail "JenkinsHelper missing"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$version" =~ ^[A-Za-z0-9._-]+$ ]] || fail "invalid version"
sign() { codesign --force --sign "$identity" --options runtime --timestamp "$1"; }
# Sign Mach-O files first, then nested bundles from deepest to shallowest.
while IFS= read -r -d '' file; do
  # The outer bundle signs its main executable after all nested code is signed.
  [[ "$file" != "$app/Contents/MacOS/ProjectManager" ]] || continue
  if /usr/bin/file -b "$file" | grep -q 'Mach-O'; then sign "$file"; fi
done < <(find "$app/Contents" -type f -print0)
while IFS= read -r -d '' bundle; do
  sign "$bundle"
done < <(find "$app/Contents" -depth -type d \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' -o -name '*.appex' \) -print0)
sign "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ "$sign_only" == 1 ]]; then
  echo "仅签名，未公证: $app"
  exit 0
fi
notarize() {
  local input="$1" result="$2" status id
  if ! xcrun notarytool submit "$input" --keychain-profile "$profile" --wait --output-format json > "$result"; then
    echo "公证命令失败: $result" >&2
  fi
  status="$(/usr/bin/plutil -extract status raw -o - "$result" 2>/dev/null || true)"
  if [[ "$status" != Accepted ]]; then
    id="$(/usr/bin/plutil -extract id raw -o - "$result" 2>/dev/null || true)"
    if [[ -n "$id" ]]; then xcrun notarytool log "$id" --keychain-profile "$profile" "$result.errors.json" || true; fi
    fail "公证未通过: $result"
  fi
}
ditto -c -k --keepParent "$app" "$work/submission.zip"
notarize "$work/submission.zip" "$work/notarization-app.json"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict --verbose=2 "$app"
spctl --assess --type execute --verbose=4 "$app"
mkdir "$work/dmg-root"
ditto "$app" "$work/dmg-root/ProjectManager.app"
ln -s /Applications "$work/dmg-root/Applications"
dmg="$work/ProjectManager-$version.dmg"
hdiutil create -volname ProjectManager -srcfolder "$work/dmg-root" -format UDZO "$dmg"
codesign --force --sign "$identity" --timestamp "$dmg"
notarize "$dmg" "$work/notarization-dmg.json"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --verbose=2 "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
(cd "$work"; shasum -a 256 "ProjectManager-$version.dmg" > SHA256SUMS.txt)
out="$PWD/dist/ProjectManager-$version-$(date +%Y%m%d-%H%M%S)-${work##*.}"
mkdir "$out"
mv "$app" "$dmg" "$work/SHA256SUMS.txt" "$work/notarization-app.json" "$work/notarization-dmg.json" "$out/"
cp "$work/release.log" "$out/release.log"
echo "正式发布成功: $out"
