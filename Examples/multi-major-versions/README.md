# Multiple major versions (experimental prototype)

Lets one package graph contain several majors of the same package, for example `grpc-swift` 1.x and 2.x side by side.
Off by default; with it off SwiftPM behaves as before.

## Enable it

Pass the hidden flag to the build commands:

```sh
swift build --experimental-multiple-major-versions
swift run   --experimental-multiple-major-versions
```

How it works, in short: every versioned source-control dependency is scoped to `pkg@M` (highest major its range reaches)
inside PubGrub. After solving, only packages that really resolved to two or more majors keep `pkg@N` (in `Package.resolved`,
checkouts under `checkouts/<pkg>/<pkg>@N`, and state). Their modules are renamed `<Module>_v<N>` with `-module-alias`.

## Example projects

- `basic-example/`: root package with `foodependency` (Alamofire 4.x) and `bardependency` (Alamofire 5.x). Needs the network.
- `scenarios/s*.txt`: generated roots over a local mini ecosystem (no network). Each checks its build and output.
  - `s01` control, one major everywhere.
  - `s02` libCAS shape: a range spanning grpc 1-2 plus a client pinned to grpc 1.
  - `s03` two NIO majors reached transitively.
  - `s04` a NIO major with unprefixed C symbols (expected link failure).
  - `s05` a new NIO major published locally.
  - `s06` root range spanning majors plus a dependent needing the lower one.
  - `s07` three grpc majors at once.
  - `s08` the real grpc-swift 1.x and grpc-swift-2 published as one package (needs the network).
- `scenarios/<name>/`: hand-written packages, each probing one question. Run by hand and read the output.
  - `aliased-bucket-names` (`probe`), `nonroot-uses-both-majors` (`root/`), `explicit-named-declarations` (`named`): how a package names both majors.
  - `cross-major-type-mismatch` (`mismatch`), `reexport-ambiguity` (`reexport`): types and re-exports across majors.
  - `duplicate-declarations-crash` (`dup`): declaring one URL twice (known crash).
  - `three-majors-isolated-state` (`three`), `three-majors-diamond` (`root/`), `two-majors-libs-only` (`two`): several majors and per-major state.
  - `single-major-still-renamed` (`single`): single-major behavior with the flag on versus off.
  - `c-symbol-collision-wrapped-c-target` (`root/`): C symbols colliding across majors (expected link failure).
  - `traits-both-majors` (`traitsboth`), `traits-one-major-only` (`traitsone`), `traits-single-major-control` (`traitscontrol`): traits per major.

## Run them

Build the prototype first, with the same toolchain Xcode uses for manifests (mixing toolchains fails with a module error):

```sh
cd <swift-package-manager repo>
xcrun swift build --product swift-build --product swift-run
```

Scenarios `s01` to `s07` (no network):

```sh
cd Examples/multi-major-versions
python3 run.py init                       # builds the local mirror (git repos with version tags)
python3 run.py run                        # all scenarios, or: python3 run.py run s03-two-nio-majors
```
Each scenario builds with the flag and prints PASS or FAIL. The full log is at
`/tmp/multi-major-corpus/work/<scenario>/output.log` (set `SWIFT_BUILD`, `MULTIMAJOR_WORK` or `MULTIMAJOR_MIRROR` to override).
`python3 run.py publish ...` publishes another major locally and `python3 run.py permute ...` tries combinations; see the
header of `run.py`.

Real grpc (`s08`, needs the network; clones both repos read-only and publishes them locally, nothing is pushed):

```sh
./run-grpc-merged.sh                      # newest 1.x and 2.x tags, or pass --grpc1-tag / --grpc2-tag
```

Hand-written scenarios:

```sh
./scenarios/setup-fixtures.sh             # local git repos in /tmp/multi-major-fixtures
<repo>/.build/debug/swift-run --experimental-multiple-major-versions \
  --package-path scenarios/aliased-bucket-names probe
```
Use the executable name in parentheses above and the `root/` subdirectory where noted. Delete `.build` and
`Package.resolved` between runs. Look for the `[MultiMajor][1-Resolution]`, `[3-Graph]` and `[4-Aliasing]` log lines.

`basic-example`:

```sh
<repo>/.build/debug/swift-run --experimental-multiple-major-versions \
  --package-path basic-example/rootpackage multi-majors-example
```

## Known limitations

- **Not minimal.** The highest major is chosen per dependency up front, so a root range `1..<3` plus a dependent needing 1.x
  gets two copies, where one 1.x would satisfy both. There is no fallback to a lower major if the highest can't be satisfied.
- **C targets.** C symbols collide at link time across majors (aliasing renames Swift modules only), and a multi-major package
  whose C target has a hand-written `module.modulemap` can't be aliased.
- **Types and names.** Types don't cross majors, re-exporting two majors is ambiguous, and aliased module names show up at
  runtime (`String(reflecting:)`, Codable, `NSKeyedArchiver`).
- **Spelling.** A package's own bucket is `Shared` and the other is `Shared_v1`, unless each major is declared with its own name.
  Declaring the same URL twice crashes instead of diagnosing.
- **Traits.** A single-major package given explicit non-default traits may fall back to its defaults.
- **Pins and diagnostics.** `Package.resolved` holds `pkg@N` for multi-major packages, which stock SwiftPM can't read, and
  errors can show `pkg@N`. Rerunning with existing pins, `swift package update` and changing ranges are untested.
- **Scope.** Only versioned source-control dependencies are scoped. Registry, branch, revision and path dependencies aren't.
  Plugins, macros, resource bundles, dynamic libraries and non-macOS platforms are untested.
