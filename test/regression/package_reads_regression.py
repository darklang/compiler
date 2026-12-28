#!/usr/bin/env python3
"""--reads lists every package server path a compile reads, also when the answer came from the cache."""
import http.server
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import darkc_cache

FN = dict(hash={"Hash": ["helper-hash"]}, typeParams=[], bounds=[], returnType={"TInt64": []},
          parameters=[dict(name="x", typ={"TInt64": []})],
          body={"EInfix": [1, {"InfixFnCall": [{"ArithmeticPlus": []}]}, {"EArg": [2, 0]},
                           {"EInt64": [3, 1]}, {"Unknown": []}]})
LOCATION = dict(owner="Big", modules=["Math"], name="twice")
# twice calls Big.Lib.helper, which no listing names, so the helper is read by its hash.
HELPER_LOCATION = dict(owner="Big", modules=["Lib"], name="helper")
TWICE = dict(FN, hash={"Hash": ["twice-hash"]}, body={"EApply": [1, {"EFnName": [2, dict(
    originalName=["Big", "Lib", "helper"], resolved={"Ok": [dict(
        name={"Package": [{"Hash": ["helper-hash"]}]}, location=HELPER_LOCATION)]}), []]},
    [], [{"EArg": [3, 0]}]]})
EMPTY = dict(submodules=[], types=[], values=[], fns=[], traits=[], impls=[], tests=[])


def answer(path):
    parts = path.split("?")[0].strip("/").split("/")
    if parts == ["function", "find", "Big.Math.twice"]:
        return {"Hash": ["twice-hash"]}
    if parts == ["function", "get", "with-location", "helper-hash"]:
        return dict(entity=FN, location=HELPER_LOCATION)
    if parts == ["search"] or (len(parts) == 1 and parts[0].startswith("Big")):
        listing = dict(EMPTY)
        if path.endswith("Big.Math") or "modules=Big.Math&" in path:
            listing["fns"] = [dict(entity=TWICE, location=LOCATION)]
        return listing
    return None


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    requests = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append(self.path)
            payload = answer(self.path)
            self.send_response(200 if payload is not None else 404)
            self.end_headers()
            self.wfile.write(json.dumps(payload).encode())

        def log_message(self, *_):
            pass

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory(prefix="package-reads-") as temporary:
            directory = Path(temporary)
            cache = darkc_cache.flags(compiler, temporary)
            source, program, reads = directory / "input.dark", directory / "program", directory / "reads"
            source.write_text("Big.Math.twice(41L)\n")
            listed = []
            for _ in range(2):
                requests.clear()
                reads.write_text("")
                result = subprocess.run([compiler, *cache, "-q", "--emit-result", "--package-server",
                    f"http://127.0.0.1:{server.server_port}", "--reads", str(reads), str(source),
                    "-o", str(program)], capture_output=True, text=True, timeout=300)
                assert result.returncode == 0, result.stdout + result.stderr
                assert json.loads(subprocess.check_output([str(program)], text=True, timeout=10)) == 42
                listed.append((set(reads.read_text().splitlines()), set(requests)))
            (first, asked_first), (second, asked_second) = listed
            # Each read is a path the server answers, and a second compile reads the same ones
            # even though the cache now answers some of them.
            assert first == asked_first, (first, asked_first)
            assert "/function/get/with-location/helper-hash" in first, first
            assert second == first, (second, first)
            assert asked_second < asked_first, (asked_second, asked_first)
            result = subprocess.run([compiler, "--reads", str(reads), "-e", "1L"],
                                    capture_output=True, text=True, timeout=60)
            assert result.returncode != 0 and "--reads requires --package-server" in result.stderr, \
                result.stdout + result.stderr
        server.shutdown()
    print("--reads lists every package server path a compile reads, cached or not")


if __name__ == "__main__":
    main()
