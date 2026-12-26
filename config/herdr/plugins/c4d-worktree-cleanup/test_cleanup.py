"""Exercise Herdr cleanup safeguards with disposable Git checkouts."""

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
                                   cleanup.identity(self.checkout), apply, self.repo)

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
