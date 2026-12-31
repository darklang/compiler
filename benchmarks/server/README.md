# Compiled-server benchmarks

Build the HTTP server with `./build --ai` and then run

```bash
./dark --allow-internal benchmarks/server/server.dark -o /tmp/server
```

## TechEmpower Plaintext and JSON

The `tfb` mode implements the two database-free
[TechEmpower Framework Benchmarks workloads](https://github.com/TechEmpower/FrameworkBenchmarks/wiki/Project-Information-Framework-Tests-Overview).
Both use the compiled Dark HTTP/1.1 server with keep-alive.

| Request | Response | Requests per batch |
| --- | --- | ---: |
| `GET /plaintext` | `text/plain` with exactly `Hello, World!` | 16 |
| `GET /json` | `application/json` with `{"message":"Hello, World!"}` | 1 |

The JSON handler constructs and serializes a record on each request. The
runner checks two batches on one connection before timing, including status,
body, media type, length, Server and current GMT Date. Plaintext batches
shrink to four requests before the server closes each 100-request connection.
Latency is measured from the start of a batch to each completed response.

```bash
python3 benchmarks/server/run.py /tmp/server tfb /plaintext 15 --connections 256 --out /tmp/text.json
python3 benchmarks/server/run.py /tmp/server tfb /json 15 --connections 16 --out /tmp/message.json
python3 benchmarks/server/summary.py /tmp/text.json /tmp/message.json
```

These are local throughput and latency diagnostics. They run the load
generator on the server host and carry no official TechEmpower ranking.
For an external client, `/tmp/server 8080 tfb 2>/dev/null` listens on all
interfaces and discards request logs. Use an isolated benchmark network.

## Local diagnostics

The `plain` and `fork` modes listen on loopback. The latter runs each
handler body in a forked copy with a throwaway heap.

| Request | Work |
| --- | --- |
| `POST /json` | Parse a small JSON object, increment its ID and serialize it |
| `GET /html` | Render a 200-row HTML table |
| `POST /csv` | Split a 1 MB CSV body into rows and sum a column |
| `GET /sort` | Build and sort a 100,000-element list |
| `POST /len` | Return the body length |
| Other paths | Answer `unknown` to exercise the server loop |

```bash
python3 benchmarks/server/run.py /tmp/server plain /json 120 --out /tmp/echo.json
```

For all modes, `run.py` starts the server, builds the Linux `loadgen.c`
client with `cc`, drives one path for the given number of seconds and
samples server RSS from `/proc` once a second. The default is 64 connections.
