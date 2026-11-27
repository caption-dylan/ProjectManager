#!/usr/bin/env python3
from pathlib import Path
root = Path(__file__).resolve().parents[1]
a = (root/'Sources/ProjectManagerApp/App.swift').read_text()
store = (root/'Sources/PMCore/ProjectStore.swift').read_text()
view = a.split('struct ConfigurationImportButton: View',1)[1].split('struct EditorSession:',1)[0]
apply = store.split('public func importConfiguration(',1)[1].split('private func active(',1)[0]
checks = {
 'global import beside export': 'ConfigurationImportButton()\n          ConfigurationExportMenu()' in a,
 'single JSON file chooser': 'panel.allowedContentTypes = [.json]' in view and 'panel.allowsMultipleSelection = false' in view,
 'preview before presenting': view.index('store.previewConfigurationImport(file)') < view.index('session = ImportSession(file: file, preview: preview)'),
 'confirm before write': 'Button("确认导入") { commit() }' in view and 'confirmed: resolvedPreview' in view,
 'scope and overwrite counts': 'scopeTitle' in view and 'resolvedPreview.overwriteCount' in view and 'resolvedPreview.createCount' in view,
 'no Git warning': 'preview.noGitCount > 0' in view,
 'scrollable list and close': 'ScrollView {' in view and 'WorkspaceCloseButton' in view and '.interactiveDismissDisabled(saving)' in view,
 'errors within sheet and no double submit': 'if let message' in view and 'guard !saving, !completed' in view,
 'local reload only': 'try await m.reload()' in view and 'm.scan(' not in view and 'prepareClone(' not in apply,
 'unmatched rows expose manual binding menu': 'if preview.rows[row.id].existingID == nil' in view and 'Label(resolvedPreview.manualBindings[row.id] == nil ? "手动绑定" : "更换绑定"' in view,
 'reset to new': 'Button("新增项目（不绑定）") { chooseTarget(nil, for: row.id) }' in view,
 'candidate name and folder': 'ForEach(preview.candidates)' in view and 'candidate.folder' in view,
 'occupied targets disabled': 'resolvedPreview.rows.contains { $0.id != row.id && $0.existingID == candidate.id }' in view,
 'selection preview without writes': 'resolvedPreview = try preview.applyingManualBindings(choices)' in view,
 'transaction revalidates manual selection': 'previewConfigurationImport(file).applyingManualBindings(confirmed.manualBindings)' in apply,
 'transaction and stale check': 'try db.transaction {' in apply and 'guard preview == confirmed' in apply,
 'preserve local bindings and historical jobs': 'draft.manualGitPaths = previous.manualGitPaths' in apply and 'UPDATE jenkins_job SET retired=1' in apply and 'DELETE FROM jenkins_build_record' not in apply,
}
for name, passed in checks.items():
 assert passed, name
 print('PASS',name)
print(f'{len(checks)}/{len(checks)} passed')
