#!/usr/bin/env python3
"""Structural regression checks; divider tracking and perceived jitter require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
editor = (root / 'Sources/ProjectManagerApp/Editor.swift').read_text()
build = (root / 'Sources/ProjectManagerApp/BuildUI.swift').read_text()
native = editor.split('class ProjectDetailNSSplitView:', 1)[1].split('struct ProjectDetailResizableSplit:', 1)[0]
split = editor.split('struct ProjectDetailResizableSplit:', 1)[1].split('struct ProjectDetail: View', 1)[0]
detail = editor.split('struct ProjectDetail: View', 1)[1]
left = detail.split('private var resourceContentRevision:', 1)[1].split('private var workspaceContentRevision:', 1)[0]
right = detail.split('private var workspaceContentRevision:', 1)[1].split('private var terminalPanel:', 1)[0]
resources = detail.split('private var resourcePanel:', 1)[1].split('private func detailNavigation', 1)[0]
history = build.split('struct BuildHistoryView:', 1)[1].split('struct BuildLogView:', 1)[0]
shared = detail.split('private var splitSharedRevision:', 1)[1].split('private var resourceContentRevision:', 1)[0]
checks = {
    'dimensions reach sheets without replacing split roots': 'workspaceSize' not in shared and detail.count('SplitEnvironment(dimensions: splitDimensions)') == 2,
    'hidden detail reloads only on activation': 'guard isActive, loadedRevision != revision' in detail and 'active && loadedRevision != m.detailRevision' in detail,
    'resources left, workspace right': 'leading: AnyView(resourcePanel' in detail and 'trailing: AnyView(terminalPanel' in detail,
    'default width remains 320 and resource width is left-owned': 'initialLeadingWidth: CGFloat = 320' in native and 'leadingWidth: resourceWidth' in detail and 'arrangedSubviews.first?.frame.width' in native,
    'left pane pinned during native resize': 'split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)' in split and 'split.setHoldingPriority(.defaultLow, forSubviewAt: 1)' in split,
    'native host intrinsic size does not resize panes on section change': split.count('.sizingOptions = []') == 2,
    'divider clamps left width and reserves 300 points for workspace': 'bounds.width - dividerThickness - 300' in native and 'min(260, available)' in native and 'min(460, available)' in native and native.count('constrainedResourceWidth(') >= 4,
    'independent revisions avoid replacing right workspace on left navigation': 'revision.append(section)' in left and 'section' not in right and 'selectedWorkspaceTabID' in right and 'selectedWorkspaceTabID' not in left,
    'native coordinator updates only changed host': 'leadingRevision != pending.revision' in split and 'trailingRevision != pending.revision' in split and 'leadingHost.rootView = pending.view' in split and 'trailingHost.rootView = pending.view' in split,
    'defer root updates during resize and drag': '!split.isDividerBeingDragged && !split.inLiveResize' in split and 'onLiveResizeEnded?()' in native,
    'left scroll identity stable and resets without animation': '.id(section)' not in resources and 'ScrollViewReader' in resources and 'reader.scrollTo("project-resource-top", anchor: .top)' in resources and 'transaction.disablesAnimations = true' in resources,
    'left resource host retains build environment dependencies': all(x in resources for x in ['.environmentObject(m.buildHistory)', '.environmentObject(m.buildLaunch)', '.environmentObject(m.buildActionsState)']),
    'history rows lazily constructed': 'LazyVStack' in history and 'BuildLogView(recordID:' in history,
    'compact layout still works and resource toggle icon matches': 'workspaceSize.width >= 800 && showResources' in detail and 'else if showResources' in detail and 'symbol: "sidebar.left"' in detail,
}
for name, passed in checks.items():
    assert passed, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
