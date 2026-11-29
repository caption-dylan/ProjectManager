#!/usr/bin/env python3
"""Packaging flow regression with fake Xcode; no native icon rendering claim."""
import os
import pathlib
import shutil
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="pm icon test ") as tmp:
    work = pathlib.Path(tmp)
    scripts = work / "scripts"
    scripts.mkdir()
    script = scripts / "build-app.sh"
    shutil.copyfile(root / "scripts/build-app.sh", script)
    subprocess.run(["/bin/bash", "-n", str(script)], check=True)
    assets = work / "Sources/ProjectManagerApp/Assets.xcassets"
    old = assets / "AppIcon.appiconset"
    old.mkdir(parents=True)
    (old / "old.png").write_bytes(b"old")
    (assets / "Contents.json").write_text("{}")
    (assets / "Other.imageset").mkdir()
    (assets / "Other.imageset/Contents.json").write_text("{}")
    variants = {}
    for style, name in (("rounded", "B_Rounded_Squircle"), ("square", "A_FullBleed_Square")):
        src = work / "AppIcons" / name / "AppIcon.appiconset"
        src.mkdir(parents=True)
        variants[style] = src
        (src / "Contents.json").write_text("{}")
        for size in (16, 32, 128, 256, 512):
            for suffix in ("", "@2x"):
                (src / f"icon_{size}x{size}{suffix}.png").write_text(style)
    tools = work / "bin"
    tools.mkdir()
    (tools / "uname").write_text("#!/bin/sh\nprintf 'Darwin\\n'\n")
    (tools / "xcodebuild").write_text("""#!/bin/bash
set -euo pipefail
for arg in "$@"; do
    case "$arg" in PM_APPICON_ASSETS_DIR=*) dir="${arg#*=}";; esac
done
[[ "$(cat "$dir/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png")" == "$EXPECTED_STYLE" ]]
[[ ! -e "$dir/Assets.xcassets/AppIcon.appiconset/old.png" ]]
[[ -f "$dir/Assets.xcassets/Other.imageset/Contents.json" ]]
touch "$PWD/xcode-called"
out="$PWD/DerivedData/Build/Products/Release/ProjectManager.app/Contents/Resources"
mkdir -p "$out"
rm -f "$out/Assets.car"
if [[ "${OMIT_ICON:-0}" != 1 ]]; then echo fake > "$out/Assets.car"; fi
""")
    for path in tools.iterdir():
        path.chmod(0o755)
    env = dict(os.environ, PATH=str(tools) + ":" + os.environ["PATH"])
    env.pop("PM_APP_ICON_STYLE", None)
    env.pop("OMIT_ICON", None)
    staged = work / "DerivedData/PackagingAssets/Assets.xcassets/AppIcon.appiconset"
    for style in ("rounded", "square", "rounded"):
        extra = {} if style == "rounded" else {"PM_APP_ICON_STYLE": style}
        subprocess.run(["/bin/bash", str(script)], env=dict(env, EXPECTED_STYLE=style, **extra), check=True)
        assert {p.name: p.read_bytes() for p in staged.iterdir()} == {
            p.name: p.read_bytes() for p in variants[style].iterdir()
        }
        assert (old / "old.png").read_bytes() == b"old"
    print("PASS default, alternate, switching and original assets")
    marker = work / "xcode-called"
    marker.unlink()
    result = subprocess.run(["/bin/bash", str(script)], env=dict(env, PM_APP_ICON_STYLE="invalid"))
    assert result.returncode != 0 and not marker.exists()
    (variants["rounded"] / "icon_16x16.png").unlink()
    result = subprocess.run(["/bin/bash", str(script)], env=env)
    assert result.returncode != 0 and not marker.exists()
    (variants["rounded"] / "icon_16x16.png").write_text("rounded")
    result = subprocess.run(["/bin/bash", str(script)], env=dict(env, EXPECTED_STYLE="rounded", OMIT_ICON="1"))
    assert result.returncode != 0 and marker.exists()
    print("PASS invalid selection, missing input and missing compiled output")
