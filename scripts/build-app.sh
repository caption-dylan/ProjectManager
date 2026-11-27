#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then echo '需要 macOS 和 Xcode。' >&2; exit 1; fi
LOG="$PWD/build-release.log"
if ! xcodebuild -project ProjectManager.xcodeproj -scheme ProjectManager -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$LOG"; then
  printf '\n编译失败，完整日志：%s\n' "$LOG" >&2
  grep -nE 'error:|fatal error:|File name too long|PhaseScriptExecution failed|BUILD FAILED|Build failed|DESERIALIZATION FAILURE|While running pass|While deserializing SIL function|result not found|Cross-reference to module|Please submit a bug report' "$LOG" >&2 || true
  exit 1
fi
printf 'App: %s\n' "$PWD/DerivedData/Build/Products/Release/ProjectManager.app"
