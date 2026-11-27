#!/usr/bin/env python3
"""Static wiring checks; actual rendering and interaction require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
editor = (root / 'Sources/ProjectManagerApp/Editor.swift').read_text().split('struct ProjectDetail: View {', 1)[0]
app = (root / 'Sources/ProjectManagerApp/App.swift').read_text()
checks = {
    'section button before scrolling content': 'sectionActionBar\n            ScrollView' in editor,
    'only persistable menu sections': 'ProjectEditSection(rawValue: section)' in editor and '.disabled(saving || parsed' in editor,
    'independent persistence and full save': 'm.saveSection(snapshot, id: savedID, section: target, clone: shouldClone)' in editor and 'm.save(d, id: projectID, clone: clone)' in editor,
    'partial save does not dismiss and retains draft': 'projectID = result.id' in editor and 'draft = ' not in editor.split('private func saveCurrentSection',1)[1].split('private var menuItems',1)[0],
    'new project ID and folder reused': '_projectID = State(initialValue: session.projectID)' in editor and '.disabled(projectID != nil)' in editor,
    'toast overlay five seconds and identity': '.overlay(alignment: .topTrailing) { EditorSaveToastOverlay(state: scopedSave) }' in editor and '.task(id: state.toast?.id)' in editor and 'Task.sleep(for: .seconds(5))' in editor and 'state.toast?.id == id' in editor,
    'scope passed to store and clone only Git': 'store.save(d, projectID: id, section: section)' in app and 'if section == .git, clone' in app,
    'partial save blocks dismiss and concurrent saves, not form edits': '.interactiveDismissDisabled(true)' in editor and '.frame(maxHeight: .infinity).disabled(saving)' in editor and 'guard !isSaving else { return }' in editor and 'if !isSaving && !showingImportExamples { dismiss() }' in editor,
}
for name, passed in checks.items():
    assert passed, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
