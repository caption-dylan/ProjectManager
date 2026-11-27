#!/usr/bin/env python3
"""Verify editor navigation order and stable section routing."""
from pathlib import Path
import re
root = Path(__file__).resolve().parents[1]
editor = (root / 'Sources/ProjectManagerApp/Editor.swift').read_text()
menu = editor.split('private var menuItems: [WorkspaceMenuItem]', 1)[1].split('private var importSection', 1)[0]
expected = [('general', '基本信息'), ('git', 'Git 仓库'), ('databases', '数据库'), ('jenkins', 'Jenkins'), ('xxlJob', 'XXL-Job'), ('endpoints', '访问地址'), ('resources', '自定义资源'), ('import', '快速识别')]
assert re.findall(r'\.init\(id: "([^"]+)", title: "([^"]+)"', menu) == expected + [('preview', '覆盖预览')]
assert 'if parsed {' in menu and 'items.append(.init(id: "preview"' in menu
assert '@State private var section = "general"' in editor
assert 'ProjectEditSection(rawValue: section)' in editor
print('4/4 editor menu order checks passed')
