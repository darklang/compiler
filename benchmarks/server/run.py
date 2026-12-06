#!/usr/bin/env python3
"""Compiled-server benchmark: serve one handler, drive it with loadgen, sample the server's RSS from /proc.

usage: run.py SERVER_BINARY MODE PATH SECONDS [--connections N] [--out FILE.json]
MODE is plain or fork (handler body run in a forked copy). PATH is /json, /html, /csv or /sort.
"""
import argparse, json, os, pathlib, select, signal, socket, subprocess, sys, threading, time

HERE = pathlib.Path(__file__).resolve().parent


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def body_for(path, directory):
    if path in ("/json",):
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
    ap.add_argument("server"); ap.add_argument("mode"); ap.add_argument("path"); ap.add_argument("seconds", type=float)
    ap.add_argument("--connections", type=int, default=64)
    ap.add_argument("--out")
    ap.add_argument("--build", default="", help="label stored in the result")
    args = ap.parse_args()
    work = pathlib.Path(os.environ.get("TMPDIR", "/tmp")) / f"server-bench-{os.getpid()}"
    work.mkdir(parents=True, exist_ok=True)
    loadgen = work / "loadgen"
    subprocess.run(["cc", "-O2", "-o", str(loadgen), str(HERE / "loadgen.c")], check=True)
    body = body_for(args.path, work)
    port = free_port()
    errors = open(work / "server.stderr", "wb")
    server = subprocess.Popen([args.server, str(port), args.mode], stdout=subprocess.PIPE, stderr=errors)
    assert select.select([server.stdout], [], [], 20)[0] and server.stdout.readline().strip() == b"LISTENING"
    samples, stop = [], threading.Event()

    def sample():
        start = time.monotonic()
        while not stop.is_set():
            samples.append((round(time.monotonic() - start, 1), rss_kb(server.pid)))
            stop.wait(1.0)

    sampler = threading.Thread(target=sample); sampler.start()
    load = subprocess.run([str(loadgen), str(port), args.path, body, str(args.connections), str(args.seconds)],
                          capture_output=True, text=True)
    stop.set(); sampler.join()
    server.send_signal(signal.SIGTERM)
    try:
        server.wait(10)
    except subprocess.TimeoutExpired:
        server.kill()
    errors.close()
    died = [l for l in (work / "server.stderr").read_text(errors="replace").splitlines() if not l.startswith("[HttpServer]")]
    done = [l for l in load.stdout.splitlines() if l.startswith("done")][0]
    result = dict(kv.split("=") for kv in done.split()[1:])
    result = {k: float(v) for k, v in result.items()}
    rss = [kb for _, kb in samples]
    tail = rss[len(rss) // 2:] or [0]
    result.update(build=args.build or args.mode, mode=args.mode, path=args.path, seconds=args.seconds, connections=args.connections,
                  rss_start_mb=round(rss[0] / 1024, 1) if rss else 0, rss_peak_mb=round(max(rss or [0]) / 1024, 1),
                  rss_steady_mb=round(sum(tail) / len(tail) / 1024, 1), rss_end_mb=round(rss[-1] / 1024, 1) if rss else 0,
                  first_body=load.stderr.strip(), server_errors=died[-3:], server_exit=server.returncode, rss_series=samples, load1=os.getloadavg()[0])
    print(json.dumps({k: v for k, v in result.items() if k != "rss_series"}))
    if args.out:
        pathlib.Path(args.out).write_text(json.dumps(result))


if __name__ == "__main__":
    main()
