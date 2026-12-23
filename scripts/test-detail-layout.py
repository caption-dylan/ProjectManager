#!/usr/bin/env python3
"""Static inspector contracts; native rendering and interactions require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app_dir = root / 'Sources/ProjectManagerApp'
editor = (app_dir/'Editor.swift').read_text()
app = (app_dir/'App.swift').read_text()
build = (app_dir/'BuildUI.swift').read_text()
inspector = (app_dir/'ProjectInspector.swift').read_text()
cli = (app_dir/'CLILaunch.swift').read_text()
design = (app_dir/'WorkspaceDesign.swift').read_text()
core = (root/'Sources/PMCore/NiceDBSync.swift').read_text()
project = (root/'ProjectManager.xcodeproj/project.pbxproj').read_text()
edit, detail = editor.split('struct ProjectDetail: View {',1)
layout = detail.split('private func environmentResources',1)[1].split('private func openInternationalization',1)[0]
menu = detail.split('private let menuItems:',1)[1].split('private var currentSnapshot',1)[0]
order = ['ProjectInspectorRepositorySection(', 'BuildControls(projectID:', 'ProjectInspectorDatabaseSection(', 'title: "Jenkins 服务"', 'inspectorEndpoints(draft, isXXLJob: true)', 'inspectorEndpoints(draft, isXXLJob: false)', 'ProjectInspectorCustomSection(']
positions = [layout.index(x) for x in order]
repo = inspector.split('struct ProjectInspectorRepositorySection:',1)[1].split('final class ProjectInspectorDatabaseTests:',1)[0]
db = inspector.split('struct ProjectInspectorDatabaseSection:',1)[1].split('enum ProjectInspectorService:',1)[0]
services = inspector.split('struct ProjectInspectorServiceSection:',1)[1].split('struct ProjectInspectorCustomSection:',1)[0]
checks = {
    'unified info route without production navigation': 'id: "TEST", title: "项目信息"' in menu and 'id: "PROD"' not in menu and all(f'id: "{key}"' in menu for key in ['REPO','HISTORY']),
    'legacy production selection mapped to workbench': 'session.section == "PROD" ? "TEST" : session.section' in detail,
    'native target includes inspector source': 'path = ProjectInspector.swift' in project and project.count('A00000000000000000000032') == 3 and project.count('A00000000000000000000033') == 2,
    'six flat modules ordered with custom resources retained': positions == sorted(positions) and '.workspaceContentSurface()' not in layout + inspector and 'Divider()' in layout,
    'single scrolling pane and original width constraints': 'ScrollView {' in detail and 'section == "TEST" ? 10 : WorkspaceDesign.group' in detail and 'resourceWidth: CGFloat = 320' in detail and 'GeometryReader' not in inspector and 'VSplitView' not in inspector,
    'repository actions grouped and unavailable actions disabled not hidden': all(x in repo for x in ['matrixLabel("拉取")', 'matrixLabel("外部")', 'matrixLabel("内部")', 'externalButton(.sourceTree', 'externalButton(.terminal', 'externalButton(.test', 'externalButton(.master', 'externalButton(.idea', 'ProjectWorkspaceShortcut.allCases', 'onInternationalization(repository)', '.disabled(!available)']) and 'inspectorMatrix' in cli,
    'build area independent of repo tools, still test only': 'inspectorBuildRow(row)' in build and 'RepositoryShortcutControl' not in build.split('private func inspectorBuildRow',1)[1].split('private func branchControl',1)[0] and '?? "test"' in build and 'm.startAll(projectID:' in build,
    'all environments rendered; no production filter in inspector': 'case test = "TEST", production = "PROD"' in inspector and 'ForEach(InspectorEnvironment.allCases)' in db and 'ForEach(InspectorEnvironment.allCases)' in services and '$0.isXXLJob == isXXLJob' in layout,
    'connection details default collapsed and are tab-owned': '@Published private var expanded: Set<UUID> = []' in inspector and 'let inspectorExpansion = ProjectInspectorExpansion()' in app and 'let inspectorTests = ProjectInspectorDatabaseTests()' in app and 'if open { databaseDetails(database) }' in db,
    'copy and test always visible, no open database action': 'CopyButton(value: database.copyText' in db and 'testButton(database)' in db and 'm.open(' not in db and 'InspectorColumnHeading(title: "复制")' in db and 'InspectorColumnHeading(title: "测试")' in db,
    'per field copying and masked credentials': 'CopyButton(value: value, title: "复制" + name)' in inspector and 'secret && !revealed' in inspector and 'InspectorField(name: "密码", value: database.password, secret: true)' in db,
    'batch test deduplicated, bounded and detached': 'concurrencyLimit = 3' in inspector and '!pendingIDs.contains($0.id)' in inspector and 'Task.detached(priority: .utility)' in inspector and 'result.database == database' in inspector,
    'all sync scopes use pre-existing conflict guard': 'environment: "ALL"' in db and 'environment: environment.rawValue' in db and 'only: database.id' in db and 'checkedImportPayload(plan' in core and 'guard conflicts.isEmpty else' in core and 'let env = db.environment == "TEST"' in core,
    'services first level visible with open/login and collapsed fields': 'ForEach(resources) { item in resourceRow(item) }' in services and 'm.open(resource.address, override: resource.browser)' in services and 'resource.login(using: m' in services and 'if open {' in services and 'BrowserLoginPlan.canAutoLogin(endpoint)' in inspector,
    'flat icon style scoped to inspector': '.environment(\\.workspaceInspectorFlatActions, true)' in detail and 'flat ? 0.0 : 0.025' in design,
    'original editing and history navigation retained': 'BuildHistoryView(projectID: projectID)' in detail and 'ConfigurationExportMenu(project: p)' in detail and all(x in edit for x in ['尚无 XXL-Job 配置','尚无数据库','尚无访问地址','尚无自定义资源']),
}
for title, passed in checks.items():
    assert passed, title
    print('PASS', title)
print(f'{len(checks)}/{len(checks)} static checks passed')
