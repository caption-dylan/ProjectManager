#!/usr/bin/env python3
"""Static wiring checks for local close actions; native key routing needs macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'Sources/ProjectManagerApp'
a = (root/'App.swift').read_text()
e = (root/'Editor.swift').read_text()
b = (root/'BuildUI.swift').read_text()
d = (root/'WorkspaceDesign.swift').read_text()
button = d.split('struct WorkspaceCloseButton: View {', 1)[1].split('struct WorkspaceMenuItem',1)[0]
editor = e.split('struct ProjectEditor: View {',1)[1].split('private func saveAll()',1)[0]
header, footer = editor.split('sectionActionBar',1)
help = e.split('struct QuickImportExampleHelp: View {',1)[1].split('struct EditorGroup',1)[0]
detail = e.split('struct ProjectDetail: View {',1)[1].split('WorkspaceSidebar',1)[0]
settings_header = a.split('private var settingsHeader:',1)[1].split('private var settingsContent:',1)[0]
settings_footer = a.split('private var settingsFooter:',1)[1].split('private var niceDBSettings:',1)[0]
route = b.split('struct BuildLogRouteView: View {',1)[1].split('struct JobConfigurationSheet:',1)[0]
job = b.split('struct JobConfiguration: View {',1)[1].split('struct BuildHistoryView:',1)[0]
job_header = job.split('private var configurationHeader:',1)[1].split('private var configurationForm:',1)[0]
job_save = job.split('func save() {',1)[1]
log = b.split('struct BuildLogView: View {',1)[1].split('private func compactMessage',1)[0]
checks = {
 'shared neutral xmark, native Esc and accessible help': all(s in button for s in ['Button(role: .cancel, action: action)', 'Image(systemName: "xmark")', '.workspaceIconAction()', '.keyboardShortcut(.cancelAction)', '.accessibilityLabel(Text(title))', '（Esc）']),
 'editor close after help in header and not footer': header.index('QuickImportExampleHelp(') < header.index('WorkspaceCloseButton') and 'WorkspaceCloseButton' not in footer and 'Button("关闭")' not in footer,
 'editor save guard and scoped observation': 'if !isSaving && !showingImportExamples { dismiss() }' in header and '.disabled(saving || showingImportExamples)' in header and '.modifier(EditorScopedSaveLock(state: scopedSave))' in header and '.interactiveDismissDisabled(true)' in editor,
 'editor save action stays in footer': '保存全部' in footer and 'saveAll()' in footer,
 'help popover closes only itself': '@Binding var presented: Bool' in help and 'WorkspaceCloseButton(title: "关闭示例") { presented = false }' in help and 'presented: $showingImportExamples' in header,
 'settings close moved to header': 'Spacer()' in settings_header and 'WorkspaceCloseButton { dismiss() }' in settings_header and 'WorkspaceCloseButton' not in settings_footer and '修改自动保存' in settings_footer,
 'detail close remains after export': detail.index('ConfigurationExportMenu') < detail.index('WorkspaceCloseButton { m.detailTabs.close(projectID) }'),
 'pending build detail can close': 'WorkspaceCloseButton { dismiss() }' in route,
 'job header guards save but not discovery': 'WorkspaceCloseButton { if !saving { dismiss() } }' in job_header and '.disabled(saving)' in job_header and '.interactiveDismissDisabled(saving)' in job and 'saving = true' in job_save and 'defer { busy = false; saving = false }' in job_save and 'saving = true' not in job.split('func save() {',1)[0],
 'build log header close is presentation only': 'WorkspaceCloseButton { dismiss() }' in log.split('if let message',1)[0],
 'danger confirmation retains explicit action': '.confirmationDialog(' in log and 'm.releaseLocalBuild(r)' in log and 'Button("取消", role: .cancel)' in log,
 'no legacy close text buttons or duplicate cancel shortcuts in app sheets': all('Button("关闭")' not in s and '.keyboardShortcut(.cancelAction)' not in s for s in [a,e,b]),
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
