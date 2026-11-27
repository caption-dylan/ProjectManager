#!/usr/bin/env python3
"""Static wiring checks for the fixed editor toolbar; native layout needs macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
s = (root / 'Sources/ProjectManagerApp/Editor.swift').read_text().split('struct ProjectDetail: View {', 1)[0]
body = s.split('@MainActor struct ProjectEditor: View {',1)[1].split('private var sectionTitle',1)[0]
bar = s.split('private var sectionActionBar:',1)[1].split('private func sectionSaveButton',1)[0]
actions = s.split('private func sectionResourceActions',1)[1].split('private func endpointAddButton',1)[0]
sections = s.split('private var selectedSection:',1)[1].split('private var previewSection:',1)[0]
group = s.split('private struct EditorGroup',1)[1].split('private extension View',1)[0]
checks = {
    'toolbar outside scroll and stable scroll identity': 'sectionActionBar\n            ScrollView' in body and '.id(section)' in body,
    'toolbar and body share right pane background': '.background(Color(nsColor: .windowBackgroundColor))' in body and '.background(' not in bar,
    'one row with resource actions and trailing save': 'HStack(spacing: WorkspaceDesign.row)' in bar and bar.index('sectionResourceActions(target)') < bar.index('Spacer(minLength: 0)') < bar.index('sectionSaveButton(target)'),
    'database actions in toolbar': 'case .databases:' in actions and 'draft.databases.append(DBResource())' in actions and 'showDatabaseImport.toggle()' in actions,
    'Jenkins actions in toolbar': 'case .jenkins:' in actions and 'draft.servers.append(Server())' in actions and 'webImportButton(.jenkins)' in actions,
    'endpoint actions in toolbar': 'endpointAddButton(isXXLJob: true)' in actions and 'endpointAddButton(isXXLJob: false)' in actions and 'webImportButton(.xxlJob)' in actions and 'webImportButton(.endpoints)' in actions,
    'custom resource action in toolbar': 'case .resources:' in actions and 'draft.resources.append(CustomResource())' in actions,
    'basic and Git save only': 'case .general, .git:\n        EmptyView()' in actions,
    'no duplicated category action in scrolling content': all(x not in sections for x in ['draft.databases.append(DBResource())','draft.servers.append(Server())','draft.endpoints.append(Endpoint(', 'draft.resources.append(CustomResource())','webImportButton(.jenkins)','webImportButton(isXXLJob','showDatabaseImport.toggle()']),
    'no repeated group title': 'EditorGroup(' not in s and 'Text(title)' not in group and 'let title:' not in group,
    'full import action fixed and preview still explicit': 'else if section == "import"' in bar and 'importPreviewButton' in bar and 'section = "preview"' in s and '确认覆盖并保存' in body,
    'save prerequisites and localized lock preserved': '请先保存基本信息' in s and '全量识别后请确认覆盖并保存' in s and '.disabled(saving || parsed' in s and '.modifier(EditorScopedSaveLock(state: scopedSave))' in s,
    'existing import panels remain inside form': 'if showDatabaseImport { databaseImportPanel }' in sections and 'if webImportScope == .jenkins { webImportPanel(.jenkins) }' in sections and 'webImportPanel(isXXLJob ? .xxlJob : .endpoints)' in sections,
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
