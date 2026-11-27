#!/usr/bin/env python3
"""Static wiring checks; actual AppKit event delivery requires macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = (root/'Sources/ProjectManagerApp/App.swift').read_text()
design = (root/'Sources/ProjectManagerApp/WorkspaceDesign.swift').read_text()
bridge = design.split('struct WorkspaceWindowZoomBridge:',1)[1].split('/// Shared desktop design tokens',1)[0]
geometry = (root/'Sources/PMCore/WorkspaceWindowZoomLayout.swift').read_text()
geometry_tests = (root/'Tests/PMCoreTests/WorkspaceWindowZoomLayoutTests.swift').read_text()
checks = {
    'geometry imports CoreGraphics explicitly': all('#if canImport(CoreGraphics)\nimport CoreGraphics\n#else\nimport Foundation\n#endif' in text for text in (geometry, geometry_tests)),
    'bridge attached once to main window': app.count('.background(WorkspaceWindowZoomBridge().allowsHitTesting(false))') == 1 and 'WindowGroup {' in app,
    'local monitor only, observes left double click': 'addLocalMonitorForEvents(matching: .leftMouseDown)' in bridge and 'event.clickCount == 2' in bridge and 'addGlobalMonitor' not in bridge,
    'monitor is scoped to its own key window': 'event.window === window' in bridge and 'window.isKeyWindow' in bridge,
    'monitor removed when detached': 'NSEvent.removeMonitor(monitor)' in bridge and 'dismantleNSView' in bridge and 'viewDidMoveToWindow()' in bridge,
    'fullscreen and sheets unaffected': 'styleMask.contains(.fullScreen)' in bridge and 'window.attachedSheet == nil' in bridge,
    'titlebar only': 'point.y >= window.contentLayoutRect.maxY' in bridge and 'view === window.contentView' in bridge,
    'native control actions preserved': all(x in bridge for x in ['.closeButton', '.miniaturizeButton', '.zoomButton', 'window.toolbar?.visibleItems', 'view is NSControl']),
    'system minimize and none respected': 'action != "minimize", action != "none"' in bridge,
    'per-window independent restore geometry': 'private var layout = WorkspaceWindowZoomLayout()' in bridge and 'visible: screen.visibleFrame' in bridge and 'layout.nextFrame' in bridge,
    'handled event does not trigger duplicate native zoom': 'window.setFrame(target, display: true, animate: false)' in bridge and 'return nil // Prevent a second' in bridge,
}
for name, ok in checks.items():
    assert ok, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
