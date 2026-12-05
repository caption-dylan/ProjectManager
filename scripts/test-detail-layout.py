#!/usr/bin/env python3
"""Static layout contract checks; actual rendering requires macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
editor = (root / 'Sources/ProjectManagerApp/Editor.swift').read_text()
edit, s = editor.split('struct ProjectDetail: View {',1)
layout = s.split('private func environmentResources',1)[1].split('private func jenkinsSection',1)[0]
order = ['jenkinsSection(draft.servers)', 'endpointSection(draft: draft, isXXLJob: true)', 'NiceDBResourceSection(draft: draft, environment: section, onResult: showNiceDBToast)', 'endpointSection(draft: draft, isXXLJob: false)', 'customResourceSection(draft)']
positions = [layout.index(x) for x in order]
pane = s.split('WorkspaceSidebar(title: "项目详情"',1)[1].split('.overlay(alignment: .topTrailing)',1)[0]
checks = {
    'no redundant selected category heading in detail content': 'menuItems.first' not in pane and '.font(.title3.weight(.semibold))' not in pane,
    'all four detail categories and sidebar selection preserved': all(f'id: "{key}"' in s for key in ['TEST','PROD','REPO','HISTORY']) and 'selection: $section' in pane,
    'right pane starts with actual category content': 'VStack(alignment: .leading, spacing: 20) {\n              if section == "REPO"' in pane and 'BuildHistoryView(projectID: projectID)' in pane and 'environmentResources(d)' in pane,
    'detail title, export and close remain in header': all(x in s.split('WorkspaceSidebar',1)[0] for x in ['Text(p?.name ?? "项目详情")', 'ConfigurationExportMenu(project: p)', 'WorkspaceCloseButton { m.detailTabs.close(projectID) }']),
    'section ordering': positions == sorted(positions),
    'Jenkins test only and configured': 'if section == "TEST", !draft.servers.isEmpty {\n        jenkinsSection(draft.servers)' in layout,
    'mutually exclusive environment and type filter': '$0.environment == section && $0.isXXLJob == isXXLJob' in s and 'type == "XXL_JOB"' in (root / 'Sources/PMCore/Models.swift').read_text(),
    'endpoint title and rows guarded together': 'if !endpoints.isEmpty {\n        VStack' in s and 'Text(isXXLJob ? "XXL-Job" : "访问地址")' in s,
    'database section guarded by current environment': 'if draft.databases.contains(where: { $0.environment == section }) {\n        NiceDBResourceSection' in layout and 'if !databases.isEmpty {\n        VStack' in s,
    'custom resource title and rows guarded together': 'let resources = draft.resources.filter { $0.environment == section }\n      if !resources.isEmpty {\n        VStack' in s,
    'no resource empty cards in detail': all(x not in s for x in ['尚无 Jenkins 服务', '尚无 XXL-Job 配置', '尚无数据库', '尚无访问地址', '尚无自定义资源']),
    'editor and repository empty states preserved': all(x in edit for x in ['尚无 XXL-Job 配置', '尚无数据库', '尚无访问地址', '尚无自定义资源']) and '尚无代码仓库' in s,
    'shared row and preserved open/login/copy': all(x in s for x in ['ForEach(endpoints) { e in endpointRow(e) }', 'm.open(e.url, override: e.browser)', 'BrowserLoginPlan.canAutoLogin(e)', 'm.visit(e, onFailure: loginFailureHandler())', 'field("地址", e.url)', 'field("账号", e.username)', 'field("密码", e.password)', 'CopyButton(value: value)']),
    'existing build and sync actions preserved': all(x in s for x in ['BuildControls(projectID: projectID)', 'Button("一键同步到 NiceDB")', 'Button("同步到 NiceDB")']),
}
for title, passed in checks.items():
    assert passed, title
    print('PASS', title)
print(f'{len(checks)}/{len(checks)} static checks passed')
