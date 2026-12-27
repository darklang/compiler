"""Exercise worktree cleanup and workspace recovery with disposable Git checkouts."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cleanup


class CleanupTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.create_repo('primary checkout')
        (self.repo / '.gitignore').write_text('/_build/\n/TestResults/\n')
        cleanup.git(self.repo, 'add', '.gitignore')
        self.commit(self.repo)
        self.checkout = self.root / 'linked checkout'
        cleanup.git(self.repo, 'worktree', 'add', '-qb', 'task', str(self.checkout))
        (self.checkout / '_build').mkdir()
        self.remote = self.root / 'local remote'
        self.remote.mkdir()
        cleanup.git(self.remote, 'init', '-q', '--bare')
        cleanup.git(self.repo, 'remote', 'add', 'origin', str(self.remote))
        cleanup.git(self.repo, 'push', '-q', 'origin', 'main')

    def create_repo(self, name):
        path = self.root / name
        path.mkdir()
        cleanup.git(path, 'init', '-qb', 'main')
        self.commit(path)
        return path

    def commit(self, path):
        cleanup.git(path, '-c', 'user.name=Cleanup Test', '-c', 'user.email=cleanup@example.invalid',
                    'commit', '-qm', 'Fixture', '--allow-empty')

    def attempt(self, *, active=(), process=None, apply=True):
        with patch.object(cleanup, 'active_panes', return_value=active), \
                patch.object(cleanup, 'process_using', return_value=process):
            return cleanup.cleanup(self.repo, self.root / 'unused.sock', self.checkout,
                                   cleanup.identity(self.checkout), apply, self.repo).message

    def close_workspace(self, *, label='Task'):
        endpoint = self.root / 'herdr.sock'
        endpoint.touch()
        socket_id = '-'.join(map(str, cleanup.identity(endpoint)))
        (self.root / f'{socket_id}-worktrees.json').write_text(json.dumps({
            'w1': {str(self.checkout): {
                'repo': str(self.repo), 'identity': cleanup.identity(self.checkout),
            }},
        }))
        (self.root / 'config.toml').write_text('apply = true\n')
        env = {
            'HERDR_SOCKET_PATH': str(endpoint),
            'HERDR_PLUGIN_STATE_DIR': str(self.root),
            'HERDR_PLUGIN_CONFIG_DIR': str(self.root),
            'HERDR_PLUGIN_EVENT_JSON': json.dumps({
                'data': {'workspace': {'workspace_id': 'w1', 'label': label}},
            }),
        }
        empty_session = {'workspaces': [], 'panes': []}
        with patch.dict(os.environ, env), \
                patch.object(sys, 'argv', ['cleanup.py', 'closed', '--repo', str(self.repo)]), \
                patch.object(cleanup, 'snapshot', return_value=empty_session), \
                patch.object(cleanup, 'active_panes', return_value=()), \
                patch.object(cleanup, 'process_using', return_value=None), \
                patch.object(cleanup, 'herdr', return_value={'result': {}}) as herdr:
            cleanup.main()
        return [call.args for call in herdr.call_args_list]

    def assert_reopened(self, calls, reason):
        self.assertIn(('workspace', 'create', '--cwd', str(self.checkout),
                       '--label', 'Cleanup: Task', '--focus'), calls)
        notifications = [args for args in calls if args[:2] == ('notification', 'show')]
        self.assertEqual(len(notifications), 1)
        self.assertIn(reason, notifications[0][notifications[0].index('--body') + 1])

    def test_reopens_unmerged_worktree_after_reclaiming_build_output(self):
        self.commit(self.checkout)
        self.assert_reopened(self.close_workspace(), 'remote main')
        self.assertTrue(self.checkout.is_dir())
        self.assertFalse((self.checkout / '_build').exists())

    def test_reopens_worktree_with_local_files(self):
        pending = self.checkout / 'local change.txt'
        pending.write_text('keep')
        self.assert_reopened(self.close_workspace(), 'Local changes or files')
        self.assertTrue(pending.is_file())

    def test_reopens_after_worktree_removal_error(self):
        real_git = cleanup.git

        def git(path, *args, **kwargs):
            if args[:2] == ('worktree', 'remove'):
                raise subprocess.CalledProcessError(1, args, stderr='fatal: checkout is busy')
            return real_git(path, *args, **kwargs)

        with patch.object(cleanup, 'git', side_effect=git):
            self.assert_reopened(self.close_workspace(), 'fatal: checkout is busy')
        self.assertTrue(self.checkout.is_dir())

    def test_reopens_after_git_timeout_with_stderr(self):
        real_git = cleanup.git

        def git(path, *args, **kwargs):
            if args[0] == 'status':
                raise subprocess.TimeoutExpired(args, 10, stderr=b'checkout status timed out')
            return real_git(path, *args, **kwargs)

        with patch.object(cleanup, 'git', side_effect=git):
            self.assert_reopened(self.close_workspace(), 'checkout status timed out')

    def test_second_close_dismisses_reopened_workspace(self):
        self.commit(self.checkout)
        self.assertEqual(self.close_workspace(label='Cleanup: Task'), [])
        self.assertTrue(self.checkout.is_dir())

    def test_successful_close_does_not_reopen_workspace(self):
        self.assertEqual(self.close_workspace(), [])
        self.assertFalse(self.checkout.exists())

    def test_discovery_uses_compiler_remotes_and_skips_primary_and_standalone(self):
        other = self.create_repo('standalone')
        nested = self.checkout / 'nested'
        nested.mkdir()
        cleanup.git(nested, 'init', '-q')
        cleanup.git(self.repo, 'remote', 'set-url', 'origin', 'git@github.com:darklang/compiler.git')
        folders = [self.repo, other, nested, self.checkout]
        data = {
            'workspaces': [{'workspace_id': str(index)} for index in range(len(folders))],
            'panes': [{'workspace_id': str(index), 'cwd': str(path)}
                      for index, path in enumerate(folders)],
        }
        state = {}
        cleanup.record_usage(state, data, None)
        self.assertEqual(list(state['3']), [str(self.checkout)])
        self.assertEqual(state['3'][str(self.checkout)]['repo'], str(self.repo))
        self.assertEqual([state[str(index)] for index in range(3)], [{}, {}, {}])
        cleanup.git(self.repo, 'remote', 'set-url', 'origin', 'https://github.com/example/other.git')
        cleanup.record_usage(state, data, None)
        self.assertEqual(state['3'], {})

    def test_report_and_shared_checkout_keep_files(self):
        self.assertEqual(self.attempt(apply=False), 'would remove merged worktree')
        self.assertIn('another Herdr workspace', self.attempt(active=[str(self.checkout)]))
        self.assertIn('still be in use', self.attempt(process='PID 123'))
        self.assertTrue((self.checkout / '_build').is_dir())

    def test_unmerged_and_local_receipts_are_preserved(self):
        self.commit(self.checkout)
        receipt = self.checkout / 'TestResults' / 'log'
        receipt.parent.mkdir()
        receipt.write_text('keep')
        self.assertEqual(self.attempt(), 'removed _build')
        self.assertTrue(receipt.is_file())
        self.assertTrue(self.checkout.is_dir())

    def test_removes_merged_worktree_but_retains_branch(self):
        head = cleanup.git(self.checkout, 'rev-parse', 'HEAD')
        self.assertEqual(self.attempt(), 'removed merged worktree')
        self.assertFalse(self.checkout.exists())
        self.assertEqual(cleanup.git(self.repo, 'rev-parse', 'refs/heads/task'), head)

    def test_registered_path_replaced_by_standalone_is_preserved(self):
        self.checkout.rename(self.root / 'moved old checkout')
        self.create_repo(self.checkout.name)
        (self.checkout / '_build').mkdir()
        self.assertTrue(self.attempt().startswith('kept:'))
        self.assertTrue((self.checkout / '_build').is_dir())


if __name__ == '__main__':
    unittest.main()
