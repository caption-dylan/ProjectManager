#!/usr/bin/env python3
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = (root/'Sources/ProjectManagerApp/App.swift').read_text()
ui = (root/'Sources/ProjectManagerApp/BuildUI.swift').read_text()
ed = (root/'Sources/ProjectManagerApp/Editor.swift').read_text()
release = ui.split('func releaseLocalBuild(',1)[1].split('func notifyFinished',1)[0]
full = app.split('func save(_ d:',1)[1].split('func saveSection(',1)[0]
checks = {
 'busy and row share remote identity': ui.count('BuildRecordSelection.blockingRecord(') >= 2 and 'BuildRecordSelection.record(projectID:' in ui,
 'detail for retired active slot': '|| m.builds.contains { $0.projectID == projectID && $0.type == t && $0.active }' in ui,
 'detail accessible before record': 'enabled: latest != nil || busy || launchFailed' in ui and 'recordID: pending ? nil : record?.id' in ui,
 'busy status opens detail without resubmission': 'if busy { openLog(' in ui and '点击详情' in ui,
 'pending route resolves and pins new record': 'route.recordID ?? resolvedID ?? candidate?.id' in ui and 'if resolvedID == nil, let candidate' in ui,
 'watchdog guarded and no automatic resubmit': 'markSubmissionUnknownIfPending' in ui and 'guard resume == nil else' in ui and 'watchdog.cancel()' in ui,
 'manual release not blocked by listener': 'processes[r.id] == nil' not in release and 'detachMonitor(r.id)' in release and 'store.releaseBuildLock' in release,
 'late callbacks isolated': 'guard processes[id] === p else { return }' in ui and 'monitorTasks.removeValue(forKey: id)?.cancel()' in ui,
 'no unknown remote operations': 'disabled(!hasRemoteID || m.buildActions.contains(r.id))' in ui and '尚无远程标识' in ui,
 'full save failure returned to editor': 'async throws -> (id: Int64, refreshFailed: Bool)' in full and 'self.error =' not in full and 'let result = try await m.save(' in ed,
 'whole sheet local toast': '}.frame(maxWidth: .infinity, maxHeight: .infinity)\n        .overlay(alignment: .topTrailing) { EditorSaveToastOverlay' in ed,
 'job save local toast': 'saveToast = WorkspaceToastMessage(source: .editorSave, title: "保存失败"' in ui and '.task(id: saveToast?.id)' in ui,
 'root alert guarded during editor/job sheet': 'm.editing == nil && configuringProject == nil && !showSettings' in app,
}
for name, ok in checks.items():
 assert ok, name
 print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
