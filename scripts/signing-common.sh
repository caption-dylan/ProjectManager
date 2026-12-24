#!/bin/bash
# Shared Developer ID signing functions; source from packaging scripts.
resolve_sign_identity() {
if [[ -z "$identity" ]]; then
  identities="$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')"
  [[ -n "$identities" ]] || fail "未找到有效 Developer ID Application 证书"
  [[ "$(printf '%s\n' "$identities" | wc -l | tr -d ' ')" == 1 ]] || fail "存在多个证书，请使用 --identity HASH"
  identity="$identities"
fi
security find-identity -v -p codesigning | grep -F "$identity" | grep 'Developer ID Application:' >/dev/null || fail "无效 Developer ID Application 签名身份"
}
sign_app() {
  local app="$1" file bundle
  [[ -x "$app/Contents/Helpers/JenkinsHelper" ]] || fail "JenkinsHelper missing"
sign_code() { codesign --force --sign "$identity" --options runtime --timestamp "$1"; }
# Sign Mach-O files first, then nested bundles from deepest to shallowest.
while IFS= read -r -d '' file; do
  # The outer bundle signs its main executable after all nested code is signed.
  [[ "$file" != "$app/Contents/MacOS/ProjectManager" ]] || continue
  if /usr/bin/file -b "$file" | grep -q 'Mach-O'; then sign_code "$file"; fi
done < <(find "$app/Contents" -type f -print0)
while IFS= read -r -d '' bundle; do
  sign_code "$bundle"
done < <(find "$app/Contents" -depth -type d \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' -o -name '*.appex' \) -print0)
sign_code "$app"
codesign --verify --deep --strict --verbose=2 "$app"
}
