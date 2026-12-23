#!/usr/bin/env python3
"""Static contract checks; native SwiftUI layout and timing still require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'Sources/ProjectManagerApp'
editor = (root / 'Editor.swift').read_text()
app = (root / 'App.swift').read_text()
design = (root / 'WorkspaceDesign.swift').read_text()
inspector = (root / 'ProjectInspector.swift').read_text()
checks = {
    'toast in overlay, not list': '.overlay(alignment: .topTrailing) { toastOverlay }' in editor and 'loginFeedback' not in editor and 'niceDBNotices' not in editor + app,
    'five second timer': '.task(id: toast?.id)' in editor and 'Task.sleep(for: .seconds(5))' in editor,
    'replacement/cancellation identity': 'guard !Task.isCancelled, toast?.id == id else { return }' in editor and 'let id = UUID()' in design,
    'login callback scoped and deduplicated': 'guard self.detailVisible, self.loginAttempt == attempt else { return }' in editor and 'source: .login' in editor,
    'all sync entry points use same result callback': inspector.count('onResult: onResult)') == 3 and 'source: .niceDB' in editor and 'onResult(report.message,' in app,
    'sheet lifetime and close': 'detailVisible = false\n        loginAttempt = UUID()\n        toast = nil' in editor and 'guard detailVisible else { return }' in editor and 'guard toast?.id == notice.id else { return }' in editor,
    'shared toast view': 'struct WorkspaceToast: View' in design and 'WorkspaceIconButton(symbol: "xmark", title: "关闭提示", action: dismiss)' in design,
}
for title, passed in checks.items():
    assert passed, title
    print('PASS', title)
print(f'{len(checks)}/{len(checks)} static checks passed')
