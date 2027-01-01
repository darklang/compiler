#!/usr/bin/env python3
"""Focused tests for diagnostic reference benchmark measurement."""

import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

from diagnostic_references import (
    adapt_interpreter_source,
    implementation_version,
    measure_one,
    parse_instruction_count,
    source_path,
)
from benchmark_profiles import load_invocation, load_profile


class DiagnosticReferenceTests(unittest.TestCase):
    def test_interpreter_passes_args_to_nested_helper(self) -> None:
        transformed = adapt_interpreter_source(
            "let benchmarkArg (index: Int64) : Int64 =\n"
            "    match Stdlib.Cli.__Args.int64(index) with | Ok(v) -> v\n"
            "benchmarkArg(1s64)"
        )
        self.assertIn("benchmarkArg (args: List<String>, index: Int64)", transformed)
        self.assertIn("Stdlib.List.getAt(args, index)", transformed)
        self.assertIn("Stdlib.Int64.parse(value)", transformed)
        self.assertIn("benchmarkArg(args, 1s64)", transformed)

    def test_version_and_script_isolate_both_runtime_paths(self) -> None:
        root = Path(__file__).resolve().parent.parent
        invocation = load_invocation(root, "quick", "js_minify")
        self.assertIn("\n", invocation.args[0])
        with tempfile.TemporaryDirectory() as temporary:
            build = Path(temporary)
            runtime = build / "prepared"
            runtime.mkdir()
            (runtime / "data.db").write_text("prepared")
            homes = []

            def run(command, *, env, **kwargs):
                home = Path(env["HOME"])
                homes.append(home)
                private = home / ".darklang"
                self.assertEqual(private, Path(env["DARK_CONFIG_RUNDIR"]))
                self.assertEqual("prepared", (private / "data.db").read_text())
                (private / "data.db").write_text("upgraded")
                if command[-1] == "version":
                    return CompletedProcess(command, 0, "test version", "")
                self.assertEqual(command[-1], invocation.args[0])
                self.assertNotIn(invocation.args[0], Path(command[-2]).read_text())
                return CompletedProcess(command, 0, invocation.expected_stdout, "I refs: 100")

            with patch("diagnostic_references.subprocess.run", side_effect=run):
                language = "darklang-interpreter"
                cli = build / "dark"
                self.assertEqual(implementation_version(language, cli, runtime), "test version")
                measure_one(root, build, "js_minify", language, "quick", cli, runtime, 60)
            self.assertEqual(len(set(homes)), 2)
            self.assertFalse(any(home.exists() for home in homes))
            self.assertEqual("prepared", (runtime / "data.db").read_text())

    def test_site_allows_only_the_disposable_output_directory(self) -> None:
        root = Path(__file__).resolve().parent.parent
        invocation = load_invocation(root, "quick", "static_site")
        with tempfile.TemporaryDirectory() as temporary:
            build = Path(temporary).resolve()
            runtime = build / "prepared"
            runtime.mkdir()
            cli = build / "dark"
            pages = build / "pages"
            with patch("diagnostic_references.subprocess.run") as run:
                run.return_value = CompletedProcess([], 0, invocation.expected_stdout, "I refs: 100")
                measure_one(root, build, "static_site", "darklang-interpreter", "quick", cli, runtime, 60)
            permission, measurement = run.call_args_list
            self.assertEqual(permission.args[0], [
                str(cli), "permissions", "allow", "file", "write", str(pages),
            ])
            self.assertEqual(permission.kwargs["env"], measurement.kwargs["env"])
            self.assertNotEqual(Path(permission.kwargs["env"]["DARK_CONFIG_RUNDIR"]), runtime)
            self.assertEqual(measurement.kwargs["cwd"], pages)
            self.assertTrue(pages.is_dir())

    def test_interpreter_patterns_and_fields(self) -> None:
        transformed = adapt_interpreter_source(
            "type T = Pair of (String * Int64) | Two of Int64 * Int64\n"
            "match Stdlib.Cli.__Args.get(0s64) with\n"
            '| Ok(s) -> match xs with | a :: b :: rest -> "out of range"'
        )
        self.assertIn("Pair((String * Int64)) | Two(Int64, Int64)", transformed)
        self.assertIn('[a, b, ...rest] -> "out of range"', transformed)

    def test_instruction_count_requires_one_positive_cachegrind_summary(self) -> None:
        self.assertEqual(parse_instruction_count("==1== I refs: 12,345\n"), 12345)
        with self.assertRaisesRegex(ValueError, "exactly one"):
            parse_instruction_count("==1== I refs: 12\n==2== I refs: 13\n")

    def test_interpreter_adapter_covers_each_full_workload(self) -> None:
        benchmarks_dir = Path(__file__).resolve().parent.parent
        for name in load_profile(benchmarks_dir, "full"):
            with self.subTest(name=name):
                source = source_path(benchmarks_dir, name, "darklang-interpreter").read_text()
                transformed = adapt_interpreter_source(source)
                self.assertNotIn("Stdlib.Cli.__Args.int64", transformed)
                self.assertNotRegex(transformed, r"Stdlib\.[A-Za-z0-9_.]*__")

    def test_float_conversion_retains_failure_on_out_of_range_values(self) -> None:
        transformed = adapt_interpreter_source(
            "Stdlib.Int64.fromFloat64 (1.5)\nStdlib.Cli.Args.int64(0)")
        self.assertIn("interpreterInt64FromFloat (1.5)", transformed)
        self.assertIn("| Some(number) -> Ok(number)", transformed)
        self.assertIn('| None -> Error("float is outside Int64 range")', transformed)

    def test_interpreter_adapter_translates_public_crash(self) -> None:
        transformed = adapt_interpreter_source(
            'Builtin.crash("failure")\nStdlib.Cli.Args.int64(0)')
        self.assertIn('Builtin.testRuntimeError("failure")', transformed)
        self.assertNotIn("Builtin.crash", transformed)

    def test_interpreter_adapter_translates_compatibility_only_syntax(self) -> None:
        source = (
            "type Tree = Leaf | Node of Int64\n"
            "let f (values: Dict<Int64>) (pair: (Int64 * Int64)) = pair.0\n"
            "Stdlib.Dict.get<Int64>(values, \"key\")\n"
            "Stdlib.String.equals(left, right)\n"
            "| Ok(closed) ->\n"
            "            let nextState = moveCompiler(closed.0, next, "
            "closed.0.reversed, closed.1, state.trimNext) in\n"
            "            let withGoto = emit(nextState, Goto(closed.2)) in\n"
            "| Ok(closed) -> use(closed.0, closed.1)\n"
            "Stdlib.Cli.__Args.int64(0)\n"
        )

        transformed = adapt_interpreter_source(source)

        self.assertIn("type Tree = Leaf | Node(Int64)", transformed)
        self.assertIn("Dict<String, Int64>", transformed)
        self.assertIn("Stdlib.Dict.get<String, Int64>", transformed)
        self.assertIn("Stdlib.Tuple2.first(pair)", transformed)
        self.assertIn("left == right", transformed)
        self.assertIn("Stdlib.Tuple3.second(closedFor)", transformed)
        self.assertIn("Stdlib.Tuple2.second(closed)", transformed)


if __name__ == "__main__":
    unittest.main()
