# Stdlib preparation progress

The compiler prepares the library from embedded sources unless you supply
a trusted file with `--prepared-stdlib FILE`. Use `prepare -o FILE` to build it.

With `--verbose=json`, darkc prints one JSON object per line on stderr as preparation goes on,
for a caller such as `dark compile` to show. Without the flag it prints nothing.

```text
$ darkc prepare --verbose=json -o library.bin
{"type":"progress","task":"prepare-stdlib","stage":"parse","percent":0,"elapsedMs":40}
{"type":"progress","task":"prepare-stdlib","stage":"type-check","percent":10,"elapsedMs":9825}
{"type":"progress","task":"prepare-stdlib","stage":"convert","percent":11,"elapsedMs":12092}
{"type":"progress","task":"prepare-stdlib","stage":"optimize","percent":39,"elapsedMs":38545}
{"type":"progress","task":"prepare-stdlib","stage":"lower","percent":83,"elapsedMs":78453}
{"type":"progress","task":"prepare-stdlib","stage":"write","percent":95,"elapsedMs":88416}
{"type":"progress","task":"prepare-stdlib","stage":"ready","percent":100,"elapsedMs":96149}
```

Every line has:

| Field | Meaning |
| --- | --- |
| `type` | always `"progress"` |
| `task` | always `"prepare-stdlib"` |
| `stage` | see below |
| `percent` | an estimate of how much of a cold preparation is done, 0 to 100 |
| `elapsedMs` | milliseconds since this darkc started |

The stages, in order:

| Stage | Meaning |
| --- | --- |
| `parse`, `type-check`, `convert`, `optimize`, `lower` | compilation stages |
| `write` | writing the explicit output of `prepare` |
| `ready` | preparation succeeded |

Reading an explicit input prints only `ready`. Readers should display the
reported percentage even for an unfamiliar stage.
