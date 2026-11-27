#!/usr/bin/env python3
"""Development-only packaging control-flow regression; fake macOS tools, not a Mach-O test."""
import os, pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='pm-helper-test-') as work:
    w = pathlib.Path(work)
    fake = w / 'xcrun'
    fake.write_text('''#!/usr/bin/python3
import os, pathlib, sys
assert not any(k in os.environ for k in ('EMBED_PACKAGE_RESOURCE_BUNDLE_NAMES','TARGET_BUILD_DIR','CONTENTS_FOLDER_PATH','ARCHS','OTHER_SWIFT_FLAGS'))
a=sys.argv[1:]; assert a[:2]==['--sdk','macosx']; a=a[2:]
if a==['--show-sdk-path']: print('/fake/sdk')
elif a[:2]==['swift','build']:
    assert a[a.index('--build-system')+1]=='native'
    triple=a[a.index('--triple')+1]; assert triple in ('arm64-apple-macosx14.0','x86_64-apple-macosx14.0')
    assert '--arch' not in a
    p=pathlib.Path(a[a.index('--scratch-path')+1])/'release'; p.mkdir(parents=True,exist_ok=True)
    if '--show-bin-path' in a: print(p)
    else:
        assert a[a.index('--product')+1]=='JenkinsHelper'; b=p/'JenkinsHelper'; b.write_text('x86_64' if os.environ.get('HOME','').endswith('wrong-slice') else triple.split('-')[0]); b.chmod(0o755)
elif len(a)>=4 and a[0]=='lipo' and a[2]=='-verify_arch':
    # Apple lipo consumes every argument after -verify_arch as an architecture.
    assert all(arch in ('arm64','x86_64') for arch in a[3:]), a
    assert set(a[3:]).issubset(pathlib.Path(a[1]).read_text().split()), a
elif a[:2]==['lipo','-create']:
    o=a.index('-output'); pathlib.Path(a[o+1]).write_text('arm64' if os.environ.get('HOME','').endswith('bad-merge') else ' '.join(pathlib.Path(p).read_text() for p in a[2:o]))
else: raise AssertionError(a)
''')
    fake.chmod(0o755)
    script = w / 'bundle-helper.sh'
    script.write_text((root/'scripts/bundle-helper.sh').read_text().replace('/usr/bin/xcrun --sdk macosx',str(fake)+' --sdk macosx'))
    dest=w/'products'/'ProjectManager.app'/'Contents'/'Helpers'/'JenkinsHelper'
    env = dict(os.environ, SRCROOT=str(root), DERIVED_FILE_DIR=str(w/'derived'), TARGET_BUILD_DIR=str(w/'products'), CONTENTS_FOLDER_PATH='ProjectManager.app/Contents', DEVELOPER_DIR='/fake/Xcode', MACOSX_DEPLOYMENT_TARGET='14.0', EMBED_PACKAGE_RESOURCE_BUNDLE_NAMES='ProjectManager_PMCore', OTHER_SWIFT_FLAGS='invalid inherited flags', CODE_SIGNING_ALLOWED='NO')
    for archs in ('arm64','x86_64','arm64 x86_64'):
        result=subprocess.run(['/bin/bash',str(script)],env=dict(env,ARCHS=archs),capture_output=True,text=True)
        assert result.returncode==0,(result.stdout,result.stderr)
        assert dest.read_text()==archs and os.access(dest,os.X_OK)
        assert not list(dest.parent.glob('JenkinsHelper.*'))
        print('PASS isolated packaging flow:',archs)
    bad=subprocess.run(['/bin/bash',str(script)],env=dict(env,ARCHS='invalid'),capture_output=True,text=True)
    assert bad.returncode!=0 and dest.read_text()=='arm64 x86_64'
    print('PASS unsupported architecture fails without replacing helper')

    # The former order must fail, not be accepted by an overly permissive mock.
    old_order=subprocess.run([str(fake),'--sdk','macosx','lipo','-verify_arch','arm64',str(dest)],env={'HOME':str(w),'PATH':'/usr/bin:/bin'},capture_output=True,text=True)
    assert old_order.returncode!=0
    print('PASS legacy invalid verify_arch order rejected')
    for mode in ('wrong-slice','bad-merge'):
        fail=subprocess.run(['/bin/bash',str(script)],env=dict(env,ARCHS='arm64 x86_64',HOME=str(w/mode)),capture_output=True,text=True)
        assert fail.returncode!=0,(fail.stdout,fail.stderr)
        assert dest.read_text()=='arm64 x86_64'
        assert not list((w/'derived'/'jenkins-helper-native').glob('JenkinsHelper.*'))
        print('PASS failed architecture verification preserves previous helper:',mode)
