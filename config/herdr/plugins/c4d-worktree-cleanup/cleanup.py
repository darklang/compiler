#!/usr/bin/env python3
"""Reclaim idle Herdr worktrees and surface cleanup problems in the workspace."""

import argparse
import fcntl
import json
import os
import re
import shutil
import subprocess
import tomllib
from dataclasses import dataclass
from pathlib import Path


COMPILER_REMOTE = re.compile(
    r'(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)'
    r'(?:darklang/compiler|pbiggar/darklang-compiler)(?:\.git)?/?',
    re.IGNORECASE,
)
CWD_FIELDS = ('cwd', 'foreground_cwd')
PROCESS_PATH_FIELDS = {'PATH', 'PWD', 'TMPDIR', 'OPAMROOT', 'OPAM_SWITCH_PREFIX',
                       'CAML_LD_LIBRARY_PATH', 'DUNE_BUILD_DIR'}
CLEANUP_LABEL = 'Cleanup: '


@dataclass(frozen=True)
class CleanupResult:
    message: str
    attention: str | None = None


def command(*args, env=None, timeout=10):
    return subprocess.run(args, env=env, timeout=timeout, text=True, check=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def git(path, *args, timeout=10):
    return command('git', '--no-optional-locks', '-C', str(path), *args, timeout=timeout)


def git_accepts(path, *args):
    try:
        git(path, *args)
    except subprocess.CalledProcessError:
        return False
    return True


def herdr(*args, endpoint):
    env = dict(os.environ, HERDR_SOCKET_PATH=str(endpoint))
    return json.loads(command(os.environ.get('HERDR_BIN_PATH', 'herdr'), *args, env=env))


def snapshot(endpoint):
    data = herdr('api', 'snapshot', endpoint=endpoint)['result']['snapshot']
    # Older or incomplete responses must not be interpreted as an empty session.
    for field in ('workspaces', 'panes'):
        if not isinstance(data[field], list):
            raise ValueError(f'Invalid Herdr snapshot field: {field}')
    return data


def worktrees(repo):
    records = git(repo, 'worktree', 'list', '--porcelain', '-z').strip('\0').split('\0\0')
    result = {}
    for entry in records[1:]:  # Git lists the primary checkout first.
        record = dict(line.partition(' ')[::2] for line in entry.split('\0'))
        path = Path(record['worktree'])
        marker = path / '.git'
        if (path == repo or not marker.is_file() or marker.is_symlink()
                or path.resolve() != path):
            continue
        result[path] = record
    return result


def linked_checkout(path):
    marker = path / '.git'
    if not marker.is_file() or marker.is_symlink():
        return None
    top, git_dir, common = (Path(value) for value in git(
        path, 'rev-parse', '--show-toplevel', '--absolute-git-dir',
        '--path-format=absolute', '--git-common-dir').splitlines())
    if top == path and common.name == '.git' and git_dir.parent == common / 'worktrees':
        return common.parent, git_dir
    return None


def checkout_for(path):
    path = Path(path).resolve()
    return next((part for part in (path, *path.parents)
                 if os.path.lexists(part / '.git')), None)


def merge_remotes(repo, repo_scope):
    remotes = git(repo, 'remote').splitlines()
    if repo_scope is not None:
        return remotes if repo == repo_scope else []
    return [remote for remote in remotes
            if COMPILER_REMOTE.fullmatch(git(repo, 'remote', 'get-url', remote).strip())]


def workspace_paths(data):
    for workspace in data['workspaces']:
        path = (workspace.get('worktree') or {}).get('checkout_path')
        if path:
            yield workspace['workspace_id'], path
    for pane in data['panes']:
        for field in CWD_FIELDS:
            if pane.get(field):
                yield pane['workspace_id'], pane[field]


def identity(path):
    info = path.stat()
    return [info.st_dev, info.st_ino]


def record_usage(state, data, repo_scope):
    current = {item['workspace_id']: {} for item in data['workspaces']}
    checkouts = {}
    allowed_repos = {}
    for workspace_id, location in workspace_paths(data):
        path = checkout_for(location)
        if path is None or workspace_id not in current:
            continue
        if path not in checkouts:
            try:
                checkouts[path] = linked_checkout(path)
            except (OSError, ValueError, subprocess.SubprocessError):
                checkouts[path] = None
        if info := checkouts[path]:
            repo, _ = info
            if repo not in allowed_repos:
                allowed_repos[repo] = bool(merge_remotes(repo, repo_scope))
            if allowed_repos[repo]:
                current[workspace_id][str(path)] = {'repo': str(repo), 'identity': identity(path)}
    # Keep a closed workspace's last snapshot until its close hook handles it.
    state.update(current)


def active_panes(endpoint):
    sessions = herdr('session', 'list', '--json', endpoint=endpoint)['sessions']
    endpoints = {Path(item['socket_path']) for item in sessions if item['running']}
    endpoints.add(endpoint)
    for session in endpoints:
        yield from (path for _, path in workspace_paths(snapshot(session)))


def process_using(path):
    path_pattern = re.compile(re.escape(str(path)) + r'(?=$|[/\s\x00:\x27\x22;,])')
    for process in Path('/proc').iterdir():
        if not process.name.isdecimal() or process.name == str(os.getpid()):
            continue
        try:
            if process.stat().st_uid != os.getuid():
                continue
            args = (process / 'cmdline').read_bytes().decode(errors='replace')
            if not args:
                continue
            refs = [args]
            for entry in (process / 'cwd', process / 'exe', *(process / 'fd').iterdir()):
                try:
                    refs.append(os.readlink(entry))
                except (FileNotFoundError, ProcessLookupError):
                    pass
            refs.append((process / 'maps').read_text(errors='replace'))
            env = (process / 'environ').read_bytes().decode(errors='replace').split('\0')
            refs.extend(item.partition('=')[2] for item in env
                        if item.partition('=')[0] in PROCESS_PATH_FIELDS)
            if any(path_pattern.search(ref) for ref in refs):
                return f'PID {process.name}'
        except (FileNotFoundError, ProcessLookupError):
            continue
        except PermissionError:
            return f'unreadable process {process.name}'
    return None


def has_mount(path):
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        mount = re.sub(r'\\([0-7]{3})', lambda match: chr(int(match[1], 8)), line.split()[4])
        if Path(mount).is_relative_to(path):
            return True
    return False


def has_nested_repo(path, *, allow_root_git=False):
    depth = '2' if allow_root_git else '1'
    return bool(command('find', str(path), '-xdev', '-mindepth', depth, '-name', '.git',
                        '-print', '-quit', timeout=30).strip())


def verified_merge(repo, head, remotes):
    for remote in remotes:
        try:
            tip = git(repo, 'ls-remote', '--exit-code', remote, 'refs/heads/main').split()[0]
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            continue
        if git_accepts(repo, 'merge-base', '--is-ancestor', head, tip):
            return True
    return False


def cleanup(repo, endpoint, path, earlier_identity, apply, repo_scope):
    remotes = merge_remotes(repo, repo_scope)
    if not remotes:
        return CleanupResult('kept: checkout repository is outside the configured scope')
    record = worktrees(repo).get(path)
    if not record or {'locked', 'prunable', 'bare'} & record.keys():
        return CleanupResult('kept: checkout is unavailable, locked, or protected')
    if identity(path) != earlier_identity:
        return CleanupResult('kept: checkout identity changed')
    linked = linked_checkout(path)
    if linked is None or linked[0] != repo:
        return CleanupResult('kept: Git does not identify this as a linked c4d worktree')
    _, git_dir = linked
    if any((git_dir / name).exists() for name in ('MERGE_HEAD', 'CHERRY_PICK_HEAD',
           'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'BISECT_LOG', 'sequencer')):
        return CleanupResult('kept: a Git operation is in progress', 'A Git operation is in progress.')

    build = path / '_build'
    build_ok = (build.is_dir() and not build.is_symlink() and not has_mount(build)
                and not git(path, 'ls-files', '--', '_build').strip()
                and git_accepts(path, 'check-ignore', '--', '_build/')
                and not has_nested_repo(build))
    status = git(path, 'status', '--porcelain=v1', '--untracked-files=normal',
                 '--ignored=matching').splitlines()
    # Only the Dune build directory is disposable. Keep logs and other ignored data.
    clean = not status or (build_ok and status == ['!! _build/'])
    removable = clean and not has_mount(path) and not has_nested_repo(path, allow_root_git=True)
    full = removable and verified_merge(repo, record['HEAD'], remotes)
    attention = None
    if not clean:
        attention = 'Local changes or files are still present.'
    elif removable and not full:
        attention = 'The worktree commit could not be verified on remote main.'
    if not full and not build_ok:
        return CleanupResult('kept: no disposable build output or verified clean merge', attention)

    if any(Path(location).resolve().is_relative_to(path) for location in active_panes(endpoint)):
        return CleanupResult('kept: another Herdr workspace still uses it', attention)
    if user := process_using(path):
        return CleanupResult(f'kept: checkout may still be in use ({user})', attention)
    if identity(path) != earlier_identity or linked_checkout(path) != linked:
        return CleanupResult('kept: checkout identity changed')

    if full:
        if apply:
            if git(path, 'rev-parse', 'HEAD').strip() != record['HEAD']:
                return CleanupResult('kept: checkout commit changed during the check',
                                     'The checked-out commit changed during cleanup.')
            if status != git(path, 'status', '--porcelain=v1', '--untracked-files=normal',
                             '--ignored=matching').splitlines():
                return CleanupResult('kept: checkout files changed during the check',
                                     'Local changes or files appeared during cleanup.')
            git(repo, 'worktree', 'remove', '--', str(path), timeout=None)
            return CleanupResult('removed merged worktree')
        return CleanupResult('would remove merged worktree')
    if apply:
        shutil.rmtree(build)
        return CleanupResult('removed _build', attention)
    return CleanupResult('would remove _build', attention)


def report_attention(endpoint, path, checkout, label, reason):
    try:
        if (path.exists() and identity(path) == checkout['identity']
                and (linked := linked_checkout(path)) and linked[0] == Path(checkout['repo'])
                and not any(Path(location).resolve().is_relative_to(path)
                            for location in active_panes(endpoint))):
            herdr('workspace', 'create', '--cwd', str(path), '--label',
                  CLEANUP_LABEL + (label or path.name), '--focus', endpoint=endpoint)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f'{path}: could not reopen workspace: {error}', flush=True)
    herdr('notification', 'show', 'Worktree cleanup needs attention', '--body',
          f'{path.name}: {reason}', endpoint=endpoint)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('observe', 'closed'))
    parser.add_argument('--repo', type=Path, help='Restrict cleanup to this primary checkout')
    args = parser.parse_args()
    repo_scope = args.repo.resolve(strict=True) if args.repo else None
    if repo_scope and Path(git(repo_scope, 'rev-parse', '--absolute-git-dir').strip()) != repo_scope / '.git':
        raise ValueError('The configured repo must be the primary checkout')
    endpoint = Path(os.environ['HERDR_SOCKET_PATH'])
    socket_id = '-'.join(map(str, identity(endpoint)))
    state_dir = Path(os.environ['HERDR_PLUGIN_STATE_DIR'])
    state_dir.mkdir(parents=True, exist_ok=True)
    state_file = state_dir / f'{socket_id}-worktrees.json'
    settings = Path(os.environ['HERDR_PLUGIN_CONFIG_DIR']) / 'config.toml'
    apply = settings.is_file() and tomllib.loads(settings.read_text()).get('apply') is True
    attention = []

    with (state_dir / 'cleanup.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = json.loads(state_file.read_text()) if state_file.exists() else {}
        current = snapshot(endpoint)
        record_usage(state, current, repo_scope)

        if args.action == 'closed':
            event = json.loads(os.environ['HERDR_PLUGIN_EVENT_JSON'])['data']
            workspace = event.get('workspace') or {}
            workspace_id = event.get('workspace_id') or workspace['workspace_id']
            label = workspace.get('label', '')
            if all(item['workspace_id'] != workspace_id for item in current['workspaces']):
                paths = state.pop(workspace_id, {})
                for path, checkout in paths.items():
                    path = Path(path)
                    try:
                        result = cleanup(Path(checkout['repo']), endpoint, path,
                                         checkout['identity'], apply, repo_scope)
                    except (OSError, ValueError, subprocess.SubprocessError) as error:
                        details = getattr(error, 'stderr', None) or str(error)
                        if isinstance(details, bytes):
                            details = details.decode(errors='replace')
                        reason = ' '.join(details.split())[:300] or type(error).__name__
                        result = CleanupResult(f'kept or incomplete: {reason}', reason)
                    print(f'{path}: {result.message}', flush=True)
                    if apply and result.attention and not label.startswith(CLEANUP_LABEL):
                        attention.append((path, checkout, label, result.attention))

        temporary = state_file.with_suffix('.tmp')
        temporary.write_text(json.dumps(state), encoding='utf-8')
        temporary.replace(state_file)

    for path, checkout, label, reason in attention:
        report_attention(endpoint, path, checkout, label, reason)


if __name__ == '__main__':
    main()
