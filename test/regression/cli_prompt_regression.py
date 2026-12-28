#!/usr/bin/env python3
"""Exercise the shared CLI prompts with terminal and redirected descriptors."""

import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time

import darkc_cache


def run_prompt(binary, exchanges, stdout, *, stdin_tty=True, stderr_tty=True, ci="0"):
    env = dict(os.environ, CI=ci, TERM="xterm")
    env.pop("NO_COLOR", None)
    env.pop("CLICOLOR_FORCE", None)
    master, slave = pty.openpty()
    try:
        attrs = termios.tcgetattr(slave)
        attrs[1] &= ~termios.OPOST
        attrs[3] = (attrs[3] | termios.ICANON) & ~(termios.ECHO | termios.ECHONL)
        attrs[6][termios.VEOF] = b"\x04"
        termios.tcsetattr(slave, termios.TCSANOW, attrs)
        with subprocess.Popen(
            [binary],
            env=env,
            stdin=slave if stdin_tty else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=slave if stderr_tty else subprocess.PIPE,
        ) as process:
            try:
                for prompt, answer in exchanges:
                    # Wait for the full stderr prompt before supplying input.
                    deadline = time.monotonic() + 15
                    received = b""
                    while len(received) < len(prompt):
                        remaining = max(0, deadline - time.monotonic())
                        assert select.select([master], [], [], remaining)[0], (
                            binary.name, prompt, received
                        )
                        received += os.read(master, 4096)
                    assert received == prompt, (binary.name, prompt, received)
                    os.write(master, answer)
                result, stderr = process.communicate(timeout=15)
                assert (process.returncode, result, stderr or b"") == (0, stdout, b""), (
                    binary.name, process.returncode, result, stderr
                )
                assert not select.select([master], [], [], 0)[0], (binary.name, os.read(master, 4096))
            finally:
                if process.poll() is None:
                    process.kill()
    finally:
        os.close(slave)
        os.close(master)


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="dark-prompt-") as directory:
        root = Path(directory)
        calls = {
            "ask": 'ask("Name?")',
            "confirm": 'confirm("Continue?")',
            "select": 'select("Pick", ["alpha", "beta"])',
        }
        batch = [compiler, "--batch", *darkc_cache.flags(compiler), "-q", "--leak-check", "--"]
        for name, call in calls.items():
            expression = f"Stdlib.Cli.UI.Prompt.{call}"
            if name == "confirm":
                report = f'if {expression} then "true" else "false"'
            else:
                report = f'match {expression} with | None -> "none" | Some(answer) -> "some:" + answer'
            source = root / f"{name}.dark"
            source.write_text(f"let report = {report} in\nStdlib.printLine(report)\n")
            batch.extend([str(source), str(root / name)])
        subprocess.run(batch, check=True, timeout=180)

        for name, expected in [("ask", b"none\n"), ("confirm", b"false\n"), ("select", b"none\n")]:
            run_prompt(root / name, [], expected, stdin_tty=False)
            run_prompt(root / name, [], expected, stderr_tty=False)
            run_prompt(root / name, [], expected, ci=" true ")

        ask = b"Name? "
        for answer, expected in [
            ("Zoë\n".encode(), "some:Zoë\n".encode()),
            (b"\n", b"some:\n"),
            (b"\x04", b"none\n"),
            (b"\xff\n", b"none\n"),
        ]:
            run_prompt(root / "ask", [(ask, answer)], expected)

        confirm = b"Continue? [y/N] "
        for answer, expected in [(b"  YeS  \n", b"true\n"), (b"yep\n", b"false\n"), (b"\x04", b"false\n")]:
            run_prompt(root / "confirm", [(confirm, answer)], expected)

        menu = b"Pick\n  \x1b[1m1\x1b[0m. alpha\n  \x1b[1m2\x1b[0m. beta\nEnter number: "
        run_prompt(root / "select", [
            (menu, b"wat\n"),
            (b"\x1b[31mPlease enter a number\x1b[0m\n" + menu, b"3\n"),
            (b"\x1b[31mInvalid selection\x1b[0m\n" + menu, b" +2 \n"),
        ], b"some:beta\n")
        for answer in [b"\x04", b"\xff\n"]:
            run_prompt(root / "select", [(menu, answer)], b"none\n")


if __name__ == "__main__":
    main()
