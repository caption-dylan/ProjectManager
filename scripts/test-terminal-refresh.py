#!/usr/bin/env python3
"""Structural checks for terminal and import shortcut stability during refresh (not a native UI test)."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
cli = (root / 'Sources/ProjectManagerApp/CLILaunch.swift').read_text()
app = (root / 'Sources/ProjectManagerApp/App.swift').read_text()
models = (root / 'Sources/PMCore/Models.swift').read_text()
build = (root / 'Sources/ProjectManagerApp/BuildUI.swift').read_text()
view = cli.split('struct CLIOpenButton: View', 1)[1]
launch = cli.split('func openCLI(', 1)[1].split('@MainActor struct CustomCLICommandField', 1)[0]
reload = app.split('func reload() async throws {', 1)[1].split('func scan(', 1)[0]
scan = app.split('func scan(', 1)[1].split('func chooseRoot()', 1)[0]
import_button = app.split('struct ConfigurationImportButton: View', 1)[1].split('struct ConfigurationImportSheet: View', 1)[0]
import_sheet = app.split('struct ConfigurationImportSheet: View', 1)[1].split('struct EditorSession:', 1)[0]
store = (root / 'Sources/PMCore/ProjectStore.swift').read_text()
checks = {
    'import availability independent of scan flag': 'm.scanning' not in import_button and '.disabled(reading || session != nil || m.store == nil)' in import_button,
    'import prevents duplicate file and preview actions': 'guard let store = m.store, !reading, session == nil else { return }' in import_button and 'defer { reading = false }' in import_button,
    'import commit prevents duplicate submission': 'guard !saving, !completed' in import_sheet and '.interactiveDismissDisabled(saving)' in import_sheet,
    'scan and import serialized with confirmed preview revalidation': 'public actor ProjectStore' in store and 'guard preview == confirmed' in store,

    'shortcut availability independent of scan flag': 'm.scanning' not in view,
    'directory availability still validated': 'CLILaunchPlan.directory(project: project, repository: repository)' in view,
    'branch buttons still require Git success': 'canOpen && repository?.status == "SUCCESS"' in view,
    'click validates directory again': 'let directory = try CLILaunchPlan.directory' in launch,
    'click validates branch eligibility': 'mode.branch != nil && repository?.status != "SUCCESS"' in launch,
    'button geometry and availability remain tied to actual repo': 'actionButton(mode: .current, enabled: canOpen)' in view and '.fixedSize()' in view and '.disabled(!enabled)' in view,
    'project list only published when changed': 'if projects != snapshot { projects = snapshot }' in reload,
    'detail only published when changed': 'if detail != updated { detail = updated }' in reload,
    'scan snapshot only published when changed': 'if candidates != found { candidates = found }' in scan and 'if root != scannedRoot { root = scannedRoot }' in scan,
    'scan retains progress and duplicate protection': 'guard !scanning' in scan and 'scanning = true' in scan and 'defer { scanning = false }' in scan and '.disabled(m.scanning || m.root.isEmpty)' in app,
    'project and repository identity stable': 'ForEach(filtered) { p in card(p) }' in app and 'ForEach(visibleTypes)' in build,
    'snapshot equality includes stored project fields': all(f'struct {t}: ' in models and 'Equatable {' in models.split(f'struct {t}: ', 1)[1].split('\n', 1)[0] for t in ['Project', 'Repository', 'ScanCandidate']),
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
