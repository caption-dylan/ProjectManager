#!/usr/bin/env python3
from pathlib import Path
base = Path(__file__).resolve().parents[1]
editor = (base / 'Sources/ProjectManagerApp/Editor.swift').read_text()
app = (base / 'Sources/ProjectManagerApp/App.swift').read_text()
store = (base / 'Sources/PMCore/ProjectStore.swift').read_text()
cli = (base / 'Sources/PMCore/CLILaunchPlan.swift').read_text()
parser = (base / 'Sources/PMCore/ImportParser.swift').read_text()
checks = {
 'per-repository native folder chooser': 'ForEach(RepoType.allCases)' in editor and 'chooseGitDirectory(t)' in editor and 'panel.canChooseDirectories = true' in editor and 'panel.canChooseFiles = false' in editor,
 'clear binding restores auto mode': '恢复自动识别' in editor and 'draft.manualGitPaths.removeValue(forKey: t)' in editor,
 'invalid selection uses editor toast': 'WorkspaceToastMessage(source: .editorSave, title: "绑定失败"' in editor,
 'detail displays effective manual path': 'r.effectivePath' in editor and '本地目录（手动绑定）' in editor,
 'clone suppressed in both save paths and detail': app.count('r.manualPath.isEmpty, ["NOT_CLONED"') == 2 and 'r.manualPath.isEmpty && ["NOT_CLONED"' in editor and 'guard r.manualPath.isEmpty else' in store,
 'scan leaves manual records intact': "manual_path='' AND clone_status != 'CLONING'" in store and 'if let manual = old?.s("manual_path"), !manual.isEmpty' in store and 'fillMissingGitURL(projectID: pid, type: type, directory: URL(fileURLWithPath: manual, isDirectory: true))' in store,
 'manual CLI independent of scan root': cli.index('if let repository, !repository.manualPath.isEmpty') < cli.index('guard !project.root.isEmpty'),
 'full text import preserves manual bindings': 'd.manualGitPaths = old.manualGitPaths' in parser,
}
for label, passed in checks.items():
 print(('PASS' if passed else 'FAIL')+' '+label)
assert all(checks.values())
print(f'{len(checks)}/{len(checks)} static checks passed')
