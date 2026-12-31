#!/usr/bin/env python3
"""Compiled-server benchmark: serve one handler, drive it with loadgen, sample the server's RSS from /proc.

usage: run.py SERVER_BINARY MODE PATH SECONDS [--connections N] [--out FILE.json]
MODE is plain, fork (isolated handler), or tfb (GET /plaintext or /json).
"""
import argparse, http.client, json, os, pathlib, random, select, signal, socket, subprocess, tempfile, threading, time
from datetime import datetime, timezone
from hashlib import sha256
from email.utils import formatdate

HERE = pathlib.Path(__file__).resolve().parent


def free_port(tfb):
    with socket.socket() as s:
        if tfb:
            for port in random.sample(range(1024, 10000), 50):
                try:
                    s.bind(("0.0.0.0", port))
                    return port
                except OSError:
                    continue
            raise RuntimeError("no free four-digit port")
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def verify_tfb(port, path, depth):
    """Check the wire contract and a second batch on the same connection."""
    request = f"GET {path} HTTP/1.1\r\nHost: localhost\r\n\r\n".encode()
    media = "text/plain" if path == "/plaintext" else "application/json"
    with socket.create_connection(("127.0.0.1", port), timeout=10) as sock, sock.makefile("rb") as stream:
        for _ in range(2):
            start = int(time.time())
            sock.sendall(request * depth)
            for _ in range(depth):
                status = stream.readline()
                headers = http.client.parse_headers(stream)
                dates = {formatdate(t, usegmt=True) for t in range(start - 1, int(time.time()) + 1)}
                if (not status.startswith(b"HTTP/1.1 200 ") or not headers.get("Server")
                        or headers.get("Date") not in dates
                        or headers.get("Content-Type", "").partition(";")[0].strip().lower() != media
                        or "Content-Encoding" in headers or "Content-Length" not in headers):
                    raise ValueError(f"invalid TFB response: {status!r} {headers}")
                length = int(headers["Content-Length"])
                body = stream.read(length)
                valid = (body == b"Hello, World!" if path == "/plaintext"
                         else json.loads(body) == {"message": "Hello, World!"})
                if len(body) != length or not valid:
                    raise ValueError(f"invalid TFB body: {body!r}")


def body_for(path, directory):
    if path == "/json":
        data = b'{"id": 41, "name": "widget", "tags": ["a", "b", "c"], "score": 1.5}'
    elif path in ("/csv", "/len"):
        rows, size, i = [], 0, 0
        while size < 1 << 20:
            i += 1
            line = f"row{i},name {i},{i % 1000}"
            rows.append(line)
            size += len(line) + 1
        data = "\n".join(rows).encode()
    else:
        return "-"
    file = directory / (path.strip("/") + ".body")
    file.write_bytes(data)
    return str(file)


def rss_kb(pid):
    for line in open(f"/proc/{pid}/status"):
        if line.startswith("VmRSS:"):
            return int(line.split()[1])
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("server")
    ap.add_argument("mode", choices=("plain", "fork", "tfb"))
    ap.add_argument("path")
    ap.add_argument("seconds", type=float)
    ap.add_argument("--connections", type=int, default=64)
    ap.add_argument("--out")
    ap.add_argument("--build", default="", help="label stored in the result")
    args = ap.parse_args()
    tfb = args.mode == "tfb"
    if tfb and args.path not in ("/plaintext", "/json"):
        ap.error("tfb requires /plaintext or /json")
    if not tfb and args.path == "/plaintext":
        ap.error("use tfb mode for /plaintext")
    if args.connections < 1 or args.seconds <= 0:
        ap.error("connections and seconds must be positive")
    with tempfile.TemporaryDirectory(prefix="server-bench-") as work:
        result = run(args, pathlib.Path(work))
    print(json.dumps({k: v for k, v in result.items() if k != "rss_series"}))
    if args.out:
        pathlib.Path(args.out).write_text(json.dumps(result))


def run(args, work, *, axum=False, cpu=None):
    tfb = args.mode == "tfb"
    depth = 16 if tfb and args.path == "/plaintext" else 1
    loadgen = work / "loadgen"
    subprocess.run(["cc", "-O2", "-o", str(loadgen), str(HERE / "loadgen.c")], check=True)
    body = "-" if tfb else body_for(args.path, work)
    if axum:
        # The upstream binary always binds port 8000 with SO_REUSEPORT.
        # Refuse to share its traffic with an already-running listener.
        port = 8000
        with socket.socket() as probe:
            probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            probe.bind(("0.0.0.0", port))
        command = [args.server]
        ready = b"started axum server on port 8000."
    else:
        port = free_port(tfb)
        command = [args.server, str(port), args.mode]
        ready = b"LISTENING"
    if cpu is not None:
        command = ["taskset", "--cpu-list", str(cpu), *command]
    samples, stop = [], threading.Event()

    def sample():
        start = time.monotonic()
        while not stop.is_set():
            samples.append((round(time.monotonic() - start, 1), rss_kb(server.pid)))
            stop.wait(1.0)

    # TFB disallows disk logging during the run.
    with open(os.devnull if tfb else work / "server.stderr", "wb") as errors:
        # Keep Python's ignored SIGPIPE for both servers. When the client exits
        # with replies in flight, a final socket write should return EPIPE.
        server = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=errors, restore_signals=not tfb)
        try:
            if not select.select([server.stdout], [], [], 20)[0] or server.stdout.readline().strip() != ready:
                raise RuntimeError("server failed to start")
            if tfb:
                verify_tfb(port, args.path, depth)
            sampler = threading.Thread(target=sample)
            sampler.start()
            try:
                load = subprocess.run([str(loadgen), str(port), args.path, body, str(args.connections),
                                       str(args.seconds), str(depth)], capture_output=True, text=True, check=True)
            finally:
                stop.set()
                sampler.join()
        finally:
            server.terminate()
            server.stdout.close()
            try:
                server.wait(10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()
    died = [] if tfb else [l for l in (work / "server.stderr").read_text(errors="replace").splitlines() if not l.startswith("[HttpServer]")]
    done = next(line for line in load.stdout.splitlines() if line.startswith("done "))
    result = dict(kv.split("=") for kv in done.split()[1:])
    result = {k: float(v) for k, v in result.items()}
    rss = [kb for _, kb in samples]
    tail = rss[len(rss) // 2:] or [0]
    result.update(method="GET" if body == "-" else "POST", pipeline=depth,
                  build=args.build or args.mode, mode=args.mode, path=args.path, seconds=args.seconds, connections=args.connections,
                  rss_start_mb=round(rss[0] / 1024, 1) if rss else 0, rss_peak_mb=round(max(rss or [0]) / 1024, 1),
                  rss_steady_mb=round(sum(tail) / len(tail) / 1024, 1), rss_end_mb=round(rss[-1] / 1024, 1) if rss else 0,
                  first_body=load.stderr.strip(), server_errors=died[-3:], server_exit=server.returncode, rss_series=samples, load1=os.getloadavg()[0])
    if tfb and (result["dead"] or result["errors"] or not result["requests"] or server.returncode not in (0, -signal.SIGTERM)):
        raise ValueError(f"{args.server} {args.path}: TFB load failed ({done}, "
                         f"exit={server.returncode}, peak RSS={result['rss_peak_mb']} MB)")
    return result


def compare(dark, axum, seconds, plaintext, json_connections):
    """Measure the official Axum binary and Dark sequentially on one server CPU."""
    if min(seconds, plaintext, json_connections) <= 0:
        raise ValueError("seconds and connection counts must be positive")
    cpu = min(os.sched_getaffinity(0))
    servers = {"dark": dark, "axum": axum}
    report = {
        "measured": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "cpu": cpu, "seconds": seconds,
        "loadgen_sha256": sha256((HERE / "loadgen.c").read_bytes()).hexdigest(),
        "binaries": {name: sha256(path.read_bytes()).hexdigest() for name, path in servers.items()},
        "workloads": {},
    }
    with tempfile.TemporaryDirectory(prefix="tfb-") as directory:
        for path, connections in [("/plaintext", plaintext), ("/json", json_connections)]:
            row = {"connections": connections}
            for name, binary in servers.items():
                args = argparse.Namespace(server=binary.resolve(), mode="tfb", path=path,
                                          seconds=seconds, connections=connections, build=name)
                result = run(args, pathlib.Path(directory), axum=name == "axum", cpu=cpu)
                row["pipeline"] = result["pipeline"]
                row[name] = {key: result[key] for key in ("rps", "p50_ms", "p99_ms", "rss_peak_mb", "errors", "requests", "load1")}
            report["workloads"][path] = row
    return report


if __name__ == "__main__":
    main()
