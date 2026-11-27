#!/usr/bin/env python3
"""Static UI wiring checks; native SwiftUI runtime is not exercised."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'Sources/ProjectManagerApp'
app = (root / 'App.swift').read_text()
editor = (root / 'Editor.swift').read_text().split('struct ProjectDetail: View {', 1)[0]
partial = app.split('func saveSection(', 1)[1].split('func editorDidDismiss()', 1)[0]
dismiss = app.split('func editorDidDismiss()', 1)[1].split('private func refreshAfterClone()', 1)[0]
clone_refresh = app.split('private func refreshAfterClone()', 1)[1].split('func setArchived', 1)[0]
local = editor.split('private func saveCurrentSection(', 1)[1].split('private var menuItems', 1)[0]
checks = {
    'commit before marking refresh pending': partial.index('try await store.save(') < partial.index('editorNeedsRefresh = true'),
    'no dashboard reload or published scan in partial save': 'await reload()' not in partial and 'await scan()' not in partial and 'projects =' not in partial and 'bindings =' not in partial and 'builds =' not in partial,
    'dismiss refresh is consumed once': 'onDismiss: { m.editorDidDismiss() }' in app and 'guard editing == nil, editorNeedsRefresh' in dismiss and dismiss.index('editorNeedsRefresh = false') < dismiss.index('try await reload()'),
    'quiet scan publishes after dismiss': 'editorScanSnapshot = (scannedRoot, found)' in partial and 'candidates = scanSnapshot.candidates' in dismiss and 'root = scanSnapshot.root' in dismiss,
    'Git clone consults committed store before starting': 'let current = try await store.projects()' in partial and 'current.first' in partial and 'startClone(pid, t)' in partial,
    'clone refresh deferred while editing': 'if editing != nil' in clone_refresh and 'editorNeedsRefresh = true' in clone_refresh and app.split('func startClone(',1)[1].split('func open(',1)[0].count('await refreshAfterClone()') == 3,
    'editor is not subscribed to global model': 'let m: AppModel' in editor and '@EnvironmentObject var m: AppModel' not in editor and 'ProjectEditor(session: s, m: m)' in app,
    'stable draft, section and scroll identity': '.id(section)' in editor and 'draft = ' not in local and 'section = ' not in local and 'if projectID != result.id' in local,
    'fixed footer progress and no layout animation': '.frame(width: 16, height: 16)' in editor and 'opacity(saving ? 1 : 0)' in editor and 'transaction.disablesAnimations = true' in editor,
    'separate local save lock': 'scopedSave.busy = true' in local and 'defer { scopedSave.busy = false }' in local and 'saving = true' not in local and '.frame(maxHeight: .infinity).disabled(saving)' in editor,
    'toast overlay and five second timer retained': '.overlay(alignment: .topTrailing) { EditorSaveToastOverlay(state: scopedSave) }' in editor and 'Task.sleep(for: .seconds(5))' in editor and 'state.toast?.id == id' in editor,
    'form not subscribed to scoped save state': '@State private var scopedSave = EditorScopedSaveState()' in editor and '@StateObject private var scopedSave' not in editor and '.disabled(isSaving)' not in editor and '.interactiveDismissDisabled(isSaving)' not in editor,
    'only localized actions observe save lock': editor.count('.modifier(EditorScopedSaveLock(state: scopedSave))') == 4 and 'content.disabled(state.busy)' in editor and '@ObservedObject var state: EditorScopedSaveState' in editor,
    'footer never changes after first save': 'savedSection' not in editor and 'WorkspaceCloseButton { if !isSaving && !showingImportExamples { dismiss() } }' in editor and '单独保存立即生效；关闭将放弃未保存修改' in editor,
    'captured snapshot and separate lock': 'let savedID = projectID' in local and 'let shouldClone = clone' in local and 'm.saveSection(snapshot, id: savedID, section: target, clone: shouldClone)' in local and 'guard !isSaving' in local,
    'Jenkins completion preserves edits made after click': 'draft.discardCommittedJenkinsJobs(from: snapshot)' in local and 'importedJobs = []' not in local,
    'sheet dismissal policy stays constant': '.interactiveDismissDisabled(true)' in editor and '.keyboardShortcut(.cancelAction)' in (root / 'WorkspaceDesign.swift').read_text(),

}
for name, passed in checks.items():
    assert passed, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
