# Multiple major versions: examples and scenarios

Material for exercising `--experimental-multiple-major-versions` in the prototype.

## Layout

| Path | What it is |
|---|---|
| `basic-example/` | The original functional example: a root package with two dependencies on different majors |
| `scenarios/` | Every scenario. `s*.txt` files are generated roots over a local mini ecosystem; the numbered directories (`01-...` to `12c-...`) are hand-written packages with their shared `libs/`. Described in `scenarios/PROBES.md` |
| `run.py` | The scenario runner and local "publish a major" tool |
| `run-grpc-merged.sh` | Wrapper that runs s08 against real grpc-swift checkouts |
| `FINDINGS.md` | What has been observed, predicted and left untested |

Status: the `s*.txt` scenarios run through `run.py` with pass/fail checks. The numbered directories are still run by hand
(see `scenarios/PROBES.md`); porting them to `run.py` is the next step so everything runs one way.

## The runner: a local mini ecosystem

A fixture for exercising the flag against realistic graphs and many permutations, without publishing anything, with a
scenario runner and a way to **publish new majors locally**.

## How it works

- `run.py init` builds a **mirror**: a directory of local git repos (default `/tmp/multi-major-corpus/mirror`) with real
  version tags. Publishing a version = committing a tree and tagging it.
- Root packages use realistic URLs (`https://example.test/mini/mini-nio.git`). A generated
  `.swiftpm/configuration/mirrors.json` redirects each URL to its local repo, so **manifests never contain local paths**, and the
  same manifests work for real packages (see "Using real packages").
- `run.py run` generates a root package per scenario, runs it against a *fresh copy* of the mirror (so scenario-specific
  publishes never leak), builds with the prototype, runs the binary, and checks the output.

Setup (the prototype binary must be current; a stale `.build/debug/swift-build` rejects the flag):

```sh
swift build --product swift-build            # from the repo root, if the binary is old
cd Examples/multi-major-versions
python3 run.py init
python3 run.py run                           # all scenarios; or: python3 run.py run s03-two-nio-majors
```

Output for each scenario is in `/tmp/multi-major-corpus/work/<scenario>/output.log` (the generated root is in `pkg/`).
Override with `SWIFT_BUILD=...`, `MULTIMAJOR_MIRROR=...`, `MULTIMAJOR_WORK=...`.

## The universe

Synthetic stand-ins; every module's `report()` prints its version and, recursively, the versions of the dependencies it
actually linked, e.g. `GRPC v2.1.0 (NIOCore v4.0.0 c=4)`. That is how a scenario observes which major each consumer got.

| Package | Versions | Depends on | Stands in for |
|---|---|---|---|
| `mini-nio` | 2.0.0, 2.1.0, 3.0.0 | (C target `CNIOAtomics`) | swift-nio. Majors >= 3 prefix C symbols by default |
| `mini-collections` | 1.0.0, 2.0.0 | | swift-collections |
| `mini-grpc` | 1.0.0 (nio 2.x), 2.0.0 (nio 3.x) | `mini-nio` | grpc-swift 1.x / the merged 2.x |
| `mini-vapor` | 4.0.0 | nio 2.x, collections 1.x | a service framework |
| `mini-libcas` | 1.0.0 | grpc `1.0.0..<3.0.0` | libCAS: declares a range spanning majors |
| `mini-cas-legacy` | 1.0.0 | grpc `1.0.0..<2.0.0` | a client still pinned to grpc 1 |

Edit `PKGS`, `DEPS`, `BASELINE` at the top of `run.py` to reshape it. A version whose major has no `DEPS` row inherits
the nearest lower major's row.

## Scenarios

`scenarios/*.txt`, one file each. `#` lines are docs. Keys: `dep:` (`NAME LO..<HI [url=..] [product=..] [package=..]`),
`publish:` (applied to this scenario's mirror copy only), `build: ok|fail`, `contains:`, `not-contains:`, `flag: on|off`
(default on). **Expectations are predictions from reading the prototype, not measurements.** A FAIL means either a bug or a wrong prediction.

| Scenario | Question |
|---|---|
| s01 | Control: one major everywhere |
| s02 | libCAS shape: both grpc majors (and NIO 2 + 3 beneath them) via a spanning range plus a pinned client |
| s03 | Two NIO majors reached transitively, C symbols prefixed |
| s04 | Same, but the new NIO doesn't prefix C symbols: expect a duplicate-symbol link error |
| s05 | A new NIO major (4.0.0) published locally; does grpc move to it while Vapor stays on 2? |
| s06 | Root declares a spanning range while a dependent needs the lower major: duplicate copy |
| s07 | Three grpc majors reachable at once |

## Publishing new majors locally

Persistent (into the base mirror, visible to every later run):

```sh
python3 run.py publish mini-nio 4.0.0
python3 run.py publish mini-grpc 2.1.0 --dep mini-nio=3.0.0..\<5.0.0     # widen a dependency range
python3 run.py publish mini-nio 3.0.1 --c-unprefixed                      # re-introduce the C collision
python3 run.py list
```

`init` resets to the baseline.

## Permutations

`permute` runs one scenario under every subset (up to `--max`, default 2) of a pool of extra publishes and prints build
outcome plus each report line:

```sh
python3 run.py permute s03-two-nio-majors \
  "mini-nio 3.1.0" "mini-nio 4.0.0" "mini-nio 3.0.1 --c-unprefixed" "mini-grpc 2.1.0 --dep mini-nio=3.0.0..<5.0.0"
```

## Using real packages (grpc-swift 2.0 merged into grpc-swift, libCAS)

`--from DIR` publishes an existing checkout instead of a synthetic tree, and `--url` says which real URL it mirrors, so
real manifests that depend on that URL are redirected to your local copy:

```sh
# grpc-swift 1.x as-is, then your working copy with the v2 merge as 2.0.0
python3 run.py publish grpc-swift 1.27.0 --from ~/src/grpc-swift --url https://github.com/grpc/grpc-swift.git
python3 run.py publish grpc-swift 2.0.0  --from ~/src/grpc-swift-merged --url https://github.com/grpc/grpc-swift.git
```

Then add a scenario whose `dep:` lines carry the real URL and product, e.g.
`dep: grpc-swift 1.0.0..<3.0.0 url=https://github.com/grpc/grpc-swift.git product=GRPC` (real packages are only imported, since they have no `report()`).
Their transitive dependencies (swift-nio, swift-protobuf, ...) must be published the same way, or the mirror lookup will fall
through to the network. For a libCAS-style root, copy its `Package.swift` into a scenario dir and mirror every URL it uses.
(The runner currently generates roots from `dep:` lines only; supporting a hand-written root package is the natural next step.)

C targets: expect collisions like s04. Prefix the symbols in the mirrored copy of the package before publishing it.
