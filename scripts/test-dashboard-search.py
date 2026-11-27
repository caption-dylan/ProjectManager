#!/usr/bin/env python3
"""Static checks for stable dashboard search geometry; native UI needs macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
s = (root / 'Sources/ProjectManagerApp/App.swift').read_text()
d = s.split('@MainActor struct Dashboard: View {', 1)[1]
field = d.split('private var projectSearchField: some View {', 1)[1].split('    var body: some View {', 1)[0]
header = d.split('    var body: some View {', 1)[1].split('        Divider()', 1)[0]
design = (root / 'Sources/ProjectManagerApp/WorkspaceDesign.swift').read_text()
checks = {
    'fixed outer geometry independent of query': '.frame(width: 200, height: 32)' in field and 'height: search' not in field,
    'no vertical padding causing clear-button height expansion': '.padding(.horizontal, 8)' in field and '.padding(8)' not in field,
    'permanent fixed clear slot': 'ZStack {' in field and 'Color.clear.allowsHitTesting(false).accessibilityHidden(true)' in field and '.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)' in field,
    'clear button only when nonempty, same action': 'if !search.isEmpty {' in field and 'WorkspaceIconButton(symbol: "xmark.circle.fill", title: "清空搜索") { search = "" }' in field,
    'preserve plain text field and search binding': 'TextField("搜索项目", text: $search)' in field and '.textFieldStyle(.plain)' in field,
    'header uses extracted field alongside unchanged actions': 'projectSearchField' in header and 'Label("刷新"' in header and 'Label("新增项目"' in header,
    'clear icon target fits outer geometry': 'static let iconTarget: CGFloat = 28' in design,
    'search filter unchanged': '$0.name.localizedCaseInsensitiveContains(query)' in d and 'search.trimmingCharacters(in: .whitespacesAndNewlines)' in d,
    'border does not intercept mouse': '.strokeBorder(.quaternary).allowsHitTesting(false)' in field,
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
