#!/usr/bin/env python3
"""Stash source contracts + real Git fixture for the new read-only command forms.
Swift and macOS UI tests must still be run on a supported toolchain.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
core = (root / 'Sources/PMCore/GitManager.swift').read_text()
ui = (root / 'Sources/ProjectManagerApp/GitWorkspace.swift').read_text()
browser = ui.split('final class GitStashBrowserModel:', 1)[1].split('struct GitStashBrowser:', 1)[0]
view = ui.split('struct GitStashBrowser:', 1)[1].split('struct GitWorkspace: View', 1)[0]
checks = {
    'separate per-Git-tab state and release': 'let stashBrowser = GitStashBrowserModel()' in ui and 'stashBrowser.close()' in ui,
    'metadata loaded independently of file Diff': 'GitManager.stashDetails' in browser and 'GitManager.stashFileDiff' in browser.split('func selectFile(', 1)[1] and 'GitManager.stashFileDiff' not in browser.split('func selectFile(', 1)[0],
    'stale async results guarded': browser.count('!Task.isCancelled') == 6 and 'self.selected?.hash == stash.hash' in browser and 'self.selectedFile == file' in browser,
    'tree is hierarchical and disclosure toggles cached rows': 'children: nodes(' in core and 'func toggleFolder' in browser and 'append(node.children, depth: depth + 1)' in browser and 'CGFloat(row.depth) * 14' in view,
    'resize and render do not launch Git commands': 'GitManager.' not in view and 'GeometryReader' not in view and 'LazyVStack' in view and 'VSplitView' in view,
    'stash Diff is read-only, existing line renderer reused': 'diffLine($0, allowActions: false)' in ui and 'if allowActions && selectedChange != nil' in ui,
    'every mutation validates snapshot identity': ui.count('expectedHash: stash.hash') == 3 and core.count('try validateStashIdentity(reference, expectedHash: expectedHash') == 3,
    'stash delete and branch dialog are scoped to sheet': '.alert("删除此 Stash？"' in view and '.alert("从 Stash 创建分支"' in view and 'role: .destructive' in view,
    'all operations refresh stash and retain Git operation lock': 'defer { loadStashes() }' in ui and 'run(title, onFailure:' in ui and '!workspace.isBusy' in view,
    'no forced diff from merge parents': '[hash + "^1", hash]' in core and '[hash + "^3"]' in core and '"--no-renames"' in core,
    'adaptive system colors and sheet bounds': 'Color(nsColor: .windowBackgroundColor)' in view and 'WorkspaceSheet(width: 1000, height: 660)' in ui and 'ViewThatFits' in view,
}
for name, passed in checks.items():
    assert passed, name
    print('PASS', name)

with tempfile.TemporaryDirectory() as directory:
    repo = Path(directory)
    def git(*args):
        return subprocess.check_output(['git', '-C', directory, *args], stderr=subprocess.STDOUT)
    git('init', '-q')
    git('config', 'user.name', 'Stash test')
    git('config', 'user.email', 'stash@example.invalid')
    (repo / 'Sources').mkdir()
    (repo / 'Sources/a.txt').write_text('base\n')
    (repo / 'Sources/removed.txt').write_text('removed\n')
    git('add', '.')
    git('commit', '-qm', 'base')
    (repo / 'Sources/a.txt').write_text('staged\n')
    git('add', 'Sources/a.txt')
    (repo / 'Sources/a.txt').write_text('final worktree\n')
    (repo / 'Sources/removed.txt').unlink()
    (repo / 'Sources/子目录').mkdir()
    untracked = 'Sources/子目录/[new] file.txt'
    (repo / untracked).write_text('new file\n')
    (repo / 'binary.dat').write_bytes(b'\x00\xff')
    git('stash', 'push', '-u', '-m', 'mixed snapshot')
    ref, sha, date, subject = git('stash', 'list', '--format=%gd%x1f%H%x1f%cI%x1f%gs').decode().strip().split('\x1f', 3)
    assert ref == 'stash@{0}' and 'mixed snapshot' in subject and 'T' in date
    tracked = ['diff', '--no-renames', '--no-ext-diff', '--no-textconv']
    extra = ['diff-tree', '--root', '--no-commit-id', '-r', '--no-renames', '--no-ext-diff']
    assert git(*tracked, '--name-status', '-z', sha+'^1', sha).split(b'\0')[:-1] == [b'M', b'Sources/a.txt', b'D', b'Sources/removed.txt']
    untracked_names = git(*extra, '--name-status', '-z', sha+'^3').split(b'\0')
    assert untracked.encode() in untracked_names and b'binary.dat' in untracked_names
    assert b'1\t1\tSources/a.txt\0' in git(*tracked, '--numstat', '-z', sha+'^1', sha)
    assert b'-\t-\tbinary.dat\0' in git(*extra, '--numstat', '-z', sha+'^3')
    flags = ['--patch', '--no-ext-diff', '--no-textconv', '--no-color', '--no-renames', '--binary']
    diff = git('diff', *flags, sha+'^1', sha, '--', ':(literal)Sources/a.txt')
    assert b'-base' in diff and b'+final worktree' in diff and b'+staged' not in diff
    diff = git('diff-tree', '--root', '--no-commit-id', '-r', *flags, sha+'^3', '--', ':(literal)'+untracked)
    assert b'+new file' in diff
    assert b'GIT binary patch' in git('diff-tree', '--root', '--no-commit-id', '-r', *flags, sha+'^3', '--', ':(literal)binary.dat')
    assert not git('status', '--porcelain')
    assert git('rev-parse', '--verify', ref).decode().strip() == sha
    git('stash', 'branch', 'recovered', ref)
    assert git('branch', '--show-current').strip() == b'recovered'
    assert not git('stash', 'list')
    assert (repo / untracked).read_text() == 'new file\n'
    print('PASS real Git fixture: tracked, staged/unstaged, deleted, untracked literal path, binary, stats, branch recovery')

print(f'{len(checks)} source contracts + real Git fixture passed')
