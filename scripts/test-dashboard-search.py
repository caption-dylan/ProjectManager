#!/usr/bin/env python3
"""Static checks for stable dashboard search geometry; native UI needs macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
s = (root / 'Sources/ProjectManagerApp/App.swift').read_text()
field = s.split('private struct DashboardSearchField: View {', 1)[1].split('@MainActor private struct DashboardHome: View {', 1)[0]
dashboard = s.split('@MainActor private struct DashboardHome: View {', 1)[1]
header = dashboard.split('var body: some View {', 1)[1].split('        Divider()', 1)[0]
design = (root / 'Sources/ProjectManagerApp/WorkspaceDesign.swift').read_text()
layout = (root / 'Sources/PMCore/Models.swift').read_text()
checks = {
    'width adapts to window, not query; height remains fixed': '.frame(width: width, height: 32)' in field and 'WorkspaceWindowLayout.searchWidth(windowWidth:' in header,
    'compact and regular search widths': 'windowWidth < 680 ? 144 : 200' in layout,
    'permanent fixed clear slot': 'ZStack {' in field and 'Color.clear.allowsHitTesting(false).accessibilityHidden(true)' in field and '.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.logControlHeight' in field,
    'clear resets local and applied query': 'if !search.isEmpty {' in field and 'clearSearch()' in field and 'appliedQuery = ""' in field,
    'preserve text field, focus and debounce': 'TextField("搜索项目", text: $search)' in field and '.focused($searchFocused)' in field and 'Task.sleep(for: .milliseconds(120))' in field,
    'header preserves actions and search identity': all(x in header for x in ['.id(searchReset)', 'ConfigurationImportButton()', 'ConfigurationExportMenu()', '刷新项目', '新增项目']),
    'clear icon target fits outer geometry': 'static let iconTarget: CGFloat = 28' in design,
    'border does not intercept mouse': '.allowsHitTesting(false).accessibilityHidden(true)' in field,
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
