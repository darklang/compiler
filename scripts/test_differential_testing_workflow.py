#!/usr/bin/env python3
"""Verify ready-for-review PR handoff and continuation with the committed native runtime."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest


DIFFERENTIAL_TEST = Path(__file__).resolve().parents[1] / "differential-test"


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="dark-differential-test-workflow-")
        self.addCleanup(self.temporary.cleanup)
        self.repo = Path(self.temporary.name) / "repo"
        self.repo.mkdir()
        self.bin = Path(self.temporary.name) / "bin"
        self.bin.mkdir()
        self.remote = Path(self.temporary.name) / "github.git"
        self.prs = Path(self.temporary.name) / "pull-requests.txt"
        self.git("init", "-q", "-b", "main")
        self.git("init", "--bare", "-q", str(self.remote))
        self.git("config", "user.name", "Differential Testing Test")
        self.git("config", "user.email", "differential-testing@example.invalid")
        shutil.copy2(DIFFERENTIAL_TEST, self.repo / "differential-test")
        (self.repo / ".gitignore").write_text("_build/\ndifferential-test-results/\n*-calls.txt\n")
        self.executable(self.repo / "build", '''#!/bin/sh
set -e
mkdir -p _build/default/tools/differential-testing _build/default/bin
cp worker.py _build/default/tools/differential-testing/main.exe
cp worker.py _build/default/bin/dark.exe
chmod +x _build/default/tools/differential-testing/main.exe _build/default/bin/dark.exe
''')
        self.executable(self.repo / "run-tests", "#!/bin/sh\nprintf 'success: 1/1 passed in 0s\\n'\n")
        self.executable(self.repo / "benchmarks/verify_pr_benchmarks.py", '''#!/usr/bin/env python3
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
compiler = Path(args[args.index('--parent-compiler') + 1])
parent = args[args.index('--parent') + 1]
assert compiler.is_file()
build = subprocess.check_output(['git', '-C', str(compiler.parents[3]), 'rev-parse', 'HEAD'], text=True).strip()
assert build == parent
output = Path(args[args.index('--output') + 1])
output.mkdir()
(output / 'report.md').write_text('Geometric mean current/parent instruction ratio **1.000000**.\\n')
''')
        self.executable(self.bin / "darklang-interpreter", "#!/bin/sh\necho 1\n")
        self.executable(self.repo / "worker.py", f'''#!/usr/bin/env python3
from pathlib import Path
import sys
VERSION = 0
root = Path({str(self.repo)!r})
args = sys.argv[1:]
if '--minimize' in args:
    source = Path(args[args.index('--minimize') + 1])
    source.with_suffix('.min.dark').write_text(source.read_text())
    sys.exit(0)
if '--replay' in args:
    source = Path(args[args.index('--replay') + 1]).read_text()
    version = int(source.splitlines()[0].split()[-1])
    if VERSION > version:
        sys.exit(0)
    print('Replay reproduced: native executable printed 2', file=sys.stderr)
    sys.exit(1)
if '--artifacts' in args:
    calls = root / 'differential-test-calls.txt'
    with calls.open('a') as output:
        output.write(str(VERSION) + ':' + sys.argv[0] + '\\n')
    if VERSION > 0 and not ((root / 'two-findings').exists() and VERSION == 1):
        sys.exit(0)
    artifact = Path(args[args.index('--artifacts') + 1])
    (artifact / 'seed-1-case-0.dark').write_text('// finding version ' + str(VERSION) + '\\n1s64\\n')
    sys.exit(1)
sys.exit(2)
''')
        self.executable(self.bin / "codex", '''#!/usr/bin/env python3
from pathlib import Path
import subprocess
import sys
args = sys.argv[1:]
worktree = Path(args[args.index('-C') + 1])
assert 'Leave publishing to the differential testing controller' in sys.stdin.read()
worker = worktree / 'worker.py'
text = worker.read_text()
version = int(text.split('VERSION = ', 1)[1].splitlines()[0])
worker.write_text(text.replace('VERSION = ' + str(version), 'VERSION = ' + str(version + 1)))
subprocess.run(['git', 'add', 'worker.py'], cwd=worktree, check=True)
subprocess.run([
    'git', 'commit', '-qm', 'fix differential tester case ' + str(version + 1),
    '-m', 'Preserve the literal value in lowering.',
], cwd=worktree, check=True)
Path(args[args.index('--output-last-message') + 1]).write_text('Fix committed.\\n')
''')
        self.executable(self.bin / "gh", f'''#!/usr/bin/env python3
from pathlib import Path
import subprocess
import sys

repo = Path({str(self.repo)!r})
remote = {str(self.remote)!r}
records = Path({str(self.prs)!r})
args = sys.argv[1:]

def git(*args):
    return subprocess.check_output([
        'git', '--git-dir', remote, '-c', 'user.name=GitHub test',
        '-c', 'user.email=github@example.invalid', *args
    ], text=True).strip()

pr_url = 'https://github.com/darklang/compiler/pull/'
if args[:2] == ['pr', 'create']:
    assert '--draft' not in args and '-d' not in args, args
    assert args[args.index('--repo') + 1] == 'darklang/compiler'
    branch = args[args.index('--head') + 1]
    base = args[args.index('--base') + 1]
    tip = git('rev-parse', 'refs/heads/' + branch)
    body = Path(args[args.index('--body-file') + 1]).read_text()
    sections = [line for line in body.splitlines() if line.startswith('## ')]
    assert sections == [
        '## Problem', '## Solution', '## Implementation details',
        '## Committed', '## Verification', '## Benchmarks',
    ], body
    assert body.startswith('## Problem\\n'), body
    assert '    1s64\\n' in body and '    1\\n' in body and '    native executable printed 2\\n' in body, body
    assert 'Preserve the literal value in lowering.' in body, body
    assert tip in body and '`./run-tests --ai`' in body and '1/1 passed' in body, body
    assert 'Geometric mean current/parent instruction ratio **1.000000**.' in body, body
    number = len(records.read_text().splitlines()) + 1 if records.exists() else 1
    with records.open('a') as output:
        print(base, branch, tip, file=output)
    print(pr_url + str(number))
elif args[:2] == ['pr', 'view']:
    assert args[2].startswith(pr_url)
    if (repo / 'close-pr').exists():
        print('CLOSED')
    else:
        number = int(args[2].removeprefix(pr_url))
        base, _, tip = records.read_text().splitlines()[number - 1].split()
        base_ref = 'refs/heads/' + base
        parent = git('rev-parse', base_ref)
        assert git('merge-base', parent, tip) == parent
        merged = git('commit-tree', tip + '^{{tree}}', '-p', parent, '-m', 'Squash differential fix')
        git('update-ref', base_ref, merged, parent)
        print('MERGED\\t' + merged)
else:
    sys.exit(2)
''')
        self.git("add", ".")
        self.git("commit", "-qm", "initial")
        self.git("config", f"url.{self.remote.as_uri()}.insteadOf", "https://github.com/darklang/compiler.git")
        self.git("remote", "add", "origin", "https://github.com/darklang/compiler.git")
        self.git("push", "-q", "origin", "HEAD:refs/heads/main")

    def executable(self, path, source):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source)
        path.chmod(0o755)

    def git(self, *arguments):
        return subprocess.check_output(["git", *arguments], cwd=self.repo, text=True).strip()

    def run_differential_test(self, answers, *arguments):
        environment = dict(os.environ, PATH=str(self.bin) + ":" + os.environ["PATH"])
        return subprocess.run(["./differential-test", "--seed", "1", "--worktree-dir", self.temporary.name, *arguments],
                              cwd=self.repo, env=environment, input=answers, text=True,
                              capture_output=True, timeout=30, check=False)

    def test_fix_and_pr_approvals_use_committed_runtime(self):
        result = self.run_differential_test("yes\nyes\n")
        self.assertIn("Fix PR:", result.stdout, result.stdout + result.stderr)
        base, branch, tip = self.prs.read_text().strip().split()
        self.assertEqual(base, "main")
        self.assertEqual(self.git("ls-remote", "origin", f"refs/heads/{branch}").split()[0], tip)
        self.assertEqual(self.git("log", "-1", "--format=%s", "origin/main"), "initial")
        calls = (self.repo / "differential-test-calls.txt").read_text().splitlines()
        self.assertTrue(calls[0].startswith("0:") and calls[0].endswith("main.exe"), calls)
        self.assertTrue(calls[1].startswith("1:") and "codex-runtime." in calls[1], calls)

    def test_declining_pr_preserves_local_fix(self):
        result = self.run_differential_test("yes\nno\n")
        self.assertIn("Fix retained locally", result.stderr, result.stdout + result.stderr)
        self.assertFalse(self.prs.exists())
        self.assertEqual(self.git("ls-remote", "--heads", "origin", "differential-test/fix-*"), "")
        self.assertTrue(self.git("branch", "--list", "differential-test/fix-*"))

    def test_declining_fix_preserves_finding(self):
        result = self.run_differential_test("no\n")
        self.assertIn("Finding preserved without a compiler fix", result.stdout)
        self.assertEqual(self.git("branch", "--list", "differential-test/fix-*"), "")
        self.assertTrue(list((self.repo / "differential-test-results").glob("run.*/seed-*-case-*.min.dark")))

    def test_second_fix_starts_from_integrated_first_fix(self):
        (self.repo / "two-findings").write_text("yes\n")
        self.git("push", "-q", "origin", "HEAD:refs/heads/integration")
        result = self.run_differential_test("yes\nyes\nyes\nyes\n", "--integration-ref", "origin/integration")
        self.assertEqual(result.stdout.count("Fix PR:"), 2, result.stdout + result.stderr)
        first, second = [record.split() for record in self.prs.read_text().splitlines()]
        self.assertEqual([first[0], second[0]], ["integration", "integration"])
        self.assertNotEqual(first[2], self.git("rev-parse", "origin/integration"))
        self.assertEqual(self.git("rev-parse", f"{second[2]}^"), self.git("rev-parse", "origin/integration"))
        self.assertEqual(self.git("log", "-1", "--format=%s", "origin/main"), "initial")

    def test_closed_pr_stops_before_creating_another_fix(self):
        (self.repo / "two-findings").touch()
        (self.repo / "close-pr").touch()
        result = self.run_differential_test("yes\nyes\nyes\n")
        self.assertIn("closed before merging", result.stderr, result.stdout + result.stderr)
        self.assertEqual(len(self.prs.read_text().splitlines()), 1)


if __name__ == "__main__":
    unittest.main()
