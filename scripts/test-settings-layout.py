#!/usr/bin/env python3
"""Static checks: no redundant settings category heading in the content pane."""
from pathlib import Path
s = (Path(__file__).resolve().parents[1]/'Sources/ProjectManagerApp/App.swift').read_text().split('struct SettingsView: View {',1)[1]
content = s.split('private var settingsContent: some View {',1)[1].split('private var settingsFooter:',1)[0]
header = s.split('private var settingsHeader:',1)[1].split('private var settingsContent:',1)[0]
form = s.split('private var settingsForm:',1)[1]
checks = {
    'all five sidebar categories retained': all(f'id: "{k}"' in s for k in ['general','cli','browser','jenkins','nicedb']),
    'sidebar retains selection binding': 'WorkspaceSidebar(title: "设置分类", items: menuItems, selection: $section,' in content and 'WorkspaceWindowLayout.sidebarWidth(contentWidth:' in content,
    'right pane directly displays form': 'Divider()\n        settingsForm\n' in content,
    'no repeated category title or horizontal separator': 'Text(' not in content and '.title2' not in content and content.count('Divider()') == 1,
    'form fills available space and retains category identity': '.frame(maxWidth: .infinity, maxHeight: .infinity)' in content and '.id(section)' in form,
    'form subgroup headings retained': all(f'Section("{x}")' in s for x in ['项目管理','外观','CLI 客户端','浏览器','Jenkins','NiceDB CLI']),
    'settings title and close retained': 'Text("系统设置")' in header and 'WorkspaceCloseButton { dismiss() }' in header,
    'autosave footer retained': 'Text("修改自动保存")' in s,
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
