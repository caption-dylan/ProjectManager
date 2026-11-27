#!/bin/bash
# Actual native build verification. Requires macOS + Xcode, not a runtime dependency.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' '此脚本需要 macOS 和完整 Xcode。' >&2; exit 1
fi
xcodebuild -version
for script in scripts/*.sh Sources/PMCore/Resources/*.sh; do /bin/bash -n "$script"; done
/usr/bin/plutil -lint ProjectManager.xcodeproj/project.pbxproj
# Verify geometry against the actual selected macOS SDK before the full build.
/usr/bin/xcrun --sdk macosx swiftc -typecheck -sdk "$(/usr/bin/xcrun --sdk macosx --show-sdk-path)" Sources/PMCore/WorkspaceWindowZoomLayout.swift
swift test
for configuration in Debug Release; do
  xcodebuild -project ProjectManager.xcodeproj -scheme ProjectManager \
    -configuration "$configuration" -destination 'platform=macOS' \
    -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO build
  app="$PWD/DerivedData/Build/Products/$configuration/ProjectManager.app"
  helper="$app/Contents/Helpers/JenkinsHelper"
  test -x "$app/Contents/MacOS/ProjectManager"
  test -x "$helper"
  script="$(find "$app/Contents" -type f -name jenkins-build.sh -print -quit)"
  test -n "$script"
  test -n "$(find "$app/Contents" -type f -name 001_init.sql -print -quit)"
  /usr/bin/file "$app/Contents/MacOS/ProjectManager" "$helper"
  # Verify fallback discovery from the actual bundled resources, not a developer PATH.
  env -u PM_JENKINS_HELPER /bin/bash "$script" --help
  printf 'PASS native %s build, helper and resources\n' "$configuration"
done
printf '%s\n' '编译检查完成。浏览器自动化、真实 Jenkins 及所有页面仍需实际运行验收。'
