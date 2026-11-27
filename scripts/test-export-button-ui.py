#!/usr/bin/env python3
from pathlib import Path
root=Path(__file__).resolve().parents[1]/'Sources'/'ProjectManagerApp'
a=(root/'App.swift').read_text(); e=(root/'Editor.swift').read_text(); b=(root/'BuildUI.swift').read_text(); d=(root/'WorkspaceDesign.swift').read_text()
checks={
 'all and individual entries': 'ConfigurationExportMenu()' in a and 'ConfigurationExportMenu(project: p, iconOnly: true)' in a and 'ConfigurationExportMenu(project: p)' in e,
 'three scope menu': 'ForEach(ConfigurationExportScope.allCases)' in a,
 'credential warning before write': a.index('导出文件包含明文账号') < a.index('ConfigurationExport.write(data, to: url)'),
 'save panel and cancellation': 'guard panel.runModal() == .OK, let url = panel.url else { return }' in a,
 'neutral primary and secondary': 'WorkspaceActionStyle(kind: .primary)' in d and 'WorkspaceActionStyle(kind: .secondary)' in d and '.glassProminent' not in d and '.borderedProminent' not in d,
 'semantic danger': 'configuration.role == .destructive' in d and 'Color(nsColor: .systemRed)' in d,
 'danger controls': b.count('.workspaceDangerAction()') == 2 and 'Button("解除本地锁定", role: .destructive) { confirm = true }' in b,
 'existing confirmation retained': '.confirmationDialog("解除将停止本地监控' in b and 'Button("移除", role: .destructive)' in a,
 'adaptive states': '@Environment(\\.isEnabled)' in d and 'configuration.isPressed' in d and 'contrast == .increased' in d and 'reduceMotion ? nil' in d,
 'fixed geometry': '.frame(minHeight: kind == .icon ? WorkspaceDesign.iconTarget : 30)' in d,
 'icon action style': '.workspaceIconAction()\n    .workspaceTooltip(title)' in d,
}
for k,v in checks.items():
 assert v,k
 print('PASS',k)
print(f'{len(checks)}/{len(checks)} passed')
