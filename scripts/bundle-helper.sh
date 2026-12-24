#!/bin/bash
set -euo pipefail
# This script is called by Xcode. Never inherit its target build settings in
# a nested SwiftPM invocation (especially EMBED_PACKAGE_RESOURCE_BUNDLE_NAMES).
cd "$SRCROOT"
DEST="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
SCRATCH="$DERIVED_FILE_DIR/jenkins-helper-native"
DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
# Keep the selected Xcode, user home and temporary directory only. SwiftPM
# gets its own build environment, not the outer application's bundle settings.
DEVELOPER="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}"
clean_xcrun() {
    /usr/bin/env -i \
        HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        TMPDIR="${TMPDIR:-/tmp}" DEVELOPER_DIR="$DEVELOPER" \
        /usr/bin/xcrun --sdk macosx "$@"
}
SDK="$(clean_xcrun --show-sdk-path)"
mkdir -p "$SCRATCH" "$DEST"
# A multi-architecture SwiftPM invocation uses the Xcode build backend.
# Use the native backend for each individual target, then combine Mach-O slices.
read -r -a architectures <<< "${ARCHS:-$(/usr/bin/uname -m)}"
binaries=()
for arch in "${architectures[@]}"; do
    case "$arch" in arm64|x86_64) ;; *) echo "error: unsupported JenkinsHelper architecture: $arch" >&2; exit 1 ;; esac
    args=(--package-path "$SRCROOT" --scratch-path "$SCRATCH/$arch" --build-system native --triple "$arch-apple-macosx$DEPLOYMENT_TARGET" --sdk "$SDK" -c release)
    echo "Building JenkinsHelper ($arch) with isolated native SwiftPM"
    clean_xcrun swift build "${args[@]}" --product JenkinsHelper
    BIN="$(clean_xcrun swift build "${args[@]}" --show-bin-path)/JenkinsHelper"
    if [[ ! -x "$BIN" ]]; then echo "error: JenkinsHelper missing: $BIN" >&2; exit 1; fi
    clean_xcrun lipo "$BIN" -verify_arch "$arch"
    binaries+=("$BIN")
done
if [[ ${#binaries[@]} -eq 0 ]]; then echo 'error: no JenkinsHelper architectures' >&2; exit 1; fi
# Stage outside the app before replacing the destination; leave no temporary file in the bundle.
STAGED="$(/usr/bin/mktemp "$SCRATCH/JenkinsHelper.XXXXXX")"
trap 'rm -f "$STAGED"' EXIT
if [[ ${#binaries[@]} -eq 1 ]]; then
    cp "${binaries[0]}" "$STAGED"
else
    clean_xcrun lipo -create "${binaries[@]}" -output "$STAGED"
fi
clean_xcrun lipo "$STAGED" -verify_arch "${architectures[@]}"
chmod 755 "$STAGED"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$STAGED"
fi
mv -f "$STAGED" "$DEST/JenkinsHelper"
echo "JenkinsHelper bundled: $DEST/JenkinsHelper (${architectures[*]})"

# Install the script explicitly rather than relying on Xcode's SwiftPM bundle embedding.
RESOURCE_DEST="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Resources"
mkdir -p "$RESOURCE_DEST"
/usr/bin/install -m 644 "$SRCROOT/Sources/PMCore/Resources/jenkins-build.sh" "$RESOURCE_DEST/jenkins-build.sh"
