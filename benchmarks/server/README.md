# Compiled-server benchmark

`server.dark` serves four handlers with `Stdlib.HttpServer.serve`:

| path | work |
|---|---|
| `/json` | parse a small JSON object into a record and serialize it back |
| `/html` | render a 200-row HTML table |
| `/csv` | split a 1 MB CSV body into rows and sum a column |
| `/sort` | build and sort a 100,000-element list |
| `/len` | return the body length (isolates request reading) |
| any other | answer `unknown` (the server loop alone) |

`server PORT fork` runs each handler body in a forked copy instead
(`Builtin.runtimeForkStart`), so every request gets a throwaway heap.

`run.py` starts the compiled server, drives one path with `loadgen.c`
(closed loop, keep-alive HTTP/1.1, 64 connections by default) and samples the
server's RSS from `/proc` once a second. `summary.py` turns result files into a
table.

```bash
./_build/default/bin/dark.exe benchmarks/server/server.dark --allow-internal -o /tmp/server
python3 benchmarks/server/run.py /tmp/server plain /json 120 --out /tmp/json.json
python3 benchmarks/server/summary.py /tmp/*.json
```
