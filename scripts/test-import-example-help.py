#!/usr/bin/env python3
"""Static wiring checks; native SwiftUI behavior requires macOS."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/'Sources/ProjectManagerApp/Editor.swift').read_text()
help=s.split('private struct QuickImportExampleHelp: View {',1)[1].split('private struct EditorGroup',1)[0]
body=s.split('struct ProjectEditor: View {',1)[1].split('private var sectionTitle',1)[0]
checks={
 'single entry in fixed window header': s.count('QuickImportExampleHelp(section: section, presented: $showingImportExamples)')==1 and body.index('QuickImportExampleHelp(section: section, presented: $showingImportExamples)')<body.index('ScrollView {'),
 'native anchored popover': '.popover(isPresented: $presented, arrowEdge: .bottom)' in help,
 'current scope with all fallback': 'QuickImportExample(rawValue: section) ?? .all' in help,
 'all example categories from shared model': 'ForEach(QuickImportExample.allCases)' in help and 'ForEach(selection.formats)' in help,
 'scrollable selectable example': 'ScrollView {' in help and 'Text(format.text)' in help and '.textSelection(.enabled)' in help,
 'copy only static example': 'NSPasteboard.general.setString(format.text, forType: .string)' in help and 'draft' not in help and 'ImportParser.parse' not in help,
 'copy feedback reset on category change': '.onChange(of: selection) { _, _ in formatID = "standard"; copied = false }' in help,
 'rules in same scroll area': 'selection.rules' in help and 'isOn: $showRules' in help,
 'format change resets copy feedback': '.onChange(of: formatID) { _, _ in copied = false }' in help,
 'explicit close': 'presented = false' in help and '关闭示例' in help,
}
for name,ok in checks.items():
 assert ok,name
 print('PASS',name)
print(f'{len(checks)}/{len(checks)} static checks passed')
