# Multi-major prototype: limitation probes

Each numbered directory is a self-contained root package that stresses one assumption of the
multi-major prototype. They are probes, not tests: several are *expected* to fail, and the useful
output is how and where they fail. The predictions in each `Package.swift` were written from reading
the prototype, not from running it, so treat them as hypotheses.

Nothing here needs the network. `Shared` and `SharedC` are local git repos with real version tags
(multi-major only applies to source-control dependencies; path dependencies have no majors).

## Setup

```sh
./setup-fixtures.sh        # creates /tmp/multi-major-fixtures/{Shared,SharedC}; safe to re-run
```

Then, using your prototype `swift-build` / `swift-run` (same way you run `Examples/multi-major-versions/basic-example`):

```sh
swift run --package-path aliased-bucket-names probe
```

Look for the `[MultiMajor][1-Resolution]`, `[3-Graph]` and `[4-Aliasing]` lines alongside the program output.
Delete `.build` and `Package.resolved` between runs if you re-create the fixtures, since the tags are new commits.

## Shape of the fixtures

| Repo | Tags | Modules |
|------|------|---------|
| `Shared` | 1.0.0, 2.0.0, 3.0.0 | `Shared` -> `SharedSupport` (two modules, so aliasing has to chain) |
| `SharedC` | 1.0.0, 2.0.0 | `SharedC` -> `CSharedC` (C target, same symbol in both majors) |

`libs/LibOne|LibTwo|LibThree` each pin `Shared` to exactly one major and re-expose its `Token` type,
its `major`, and its process-global log, so a root can observe which major a library really got.

## The probes

Results are from running the prototype (edge-scoping approach, see below). "Measured" means observed, not predicted.

| # | Question | Measured outcome |
|---|----------|------------------|
| 01 | Can one package use both majors through their aliased names? Root depends on `Shared 1..<3` plus LibOne (v1) and LibTwo (v2). | **Yes, with an asymmetric spelling.** The root's own bucket is `Shared`; the other is `Shared_v1`. Both link and run, with isolated state. `canImport` says `yes` for every spelling, so it is not a reliable probe. |
| 02 | What happens when values from the two majors meet in one package? | Builds. `Shared_v1.Token` and `Shared_v2.Token` are distinct types. Build with `-Xswiftc -DMISMATCH` to see the compile error; the only bridge is primitive values. |
| 03 | Can a manifest declare the dependency twice, once per major? | **Resolves, then crashes in the graph.** Validation only warns (`duplicate dependency 'shared'`). The resolver decides `shared@1` and `shared@2` for both declarations. The graph then traps with `Duplicate values for key: 'shared_Shared'` (`ModulesGraph+Loading.swift`, `productDependencyMap`), because both declarations have the same name and the lookup key is `<name>_<product>`. This should be a diagnostic, not a crash. |
| 04 | Three majors at once, is global state isolated? | Works. `sharedMajor` is `1 2 3`, and each log only contains its own library's entries. |
| 05 | Does the bucket choice hold for a non-root package that uses both majors? | Works. `Middle` sees its own bucket as `Shared` (2.x) and LibOne's 1.x as `Shared_v1`. |
| 06 | Does aliasing protect against non-Swift symbol collisions? | **No.** The Swift side compiles; linking fails with `duplicate symbol '_shared_c_version'` between `CSharedC_v1.o` and `CSharedC_v2.o`. Module aliasing cannot rename symbols inside compiled C objects. |
| 07 | Baseline: two libraries on two majors, no direct declaration by the root. | Works. Same shape as `basic-example`. |
| 08 | Same as 03, but each declaration gets its own explicit name (`.package(name: "SharedV1", ...)`, deprecated spelling). | **Works, symmetrically.** The root imports `Shared_v1` and `Shared_v2` directly, both link and run, state is isolated. This is the only way found so far for one package to name both buckets, with no new API. |
| 09 | Does a package with only ONE major still get its modules renamed? | Not run. Predicted: yes (`Shared_v1.Token`), because every versioned dependency is scoped. Compare with and without `--experimental-multiple-major-versions`. |
| 10 | Libraries that `@_exported import Shared` at different majors. | Not run. Predicted: one re-export is fine; with `-Xswiftc -DBOTH`, `Token` is ambiguous. |
| 11 | Three majors reached through a diamond of intermediate packages, plus a direct `1..<4` declaration. | Not run. Predicted: one copy per major, shared by everyone who needs it; the root's own bucket is `Shared` (3.x). |
| 12a | Traits: SharedT's declared trait list differs per major (1.x: Logging, Legacy; 2.x: Metrics, Tracing). One consumer enables `Legacy` on 1.x, another enables `Tracing` on 2.x. | **Works after a fix.** 1.x gets `["Legacy"]`, 2.x gets `["Tracing"]`. Before the fix every request was silently dropped (see Findings). |
| 12b | Same fixture; only 1.x is asked for a non-default trait, the 2.x consumer takes its defaults. | **Works after the fix.** 1.x `["Legacy"]`, 2.x its default `["Metrics"]`. |
| 12c | Control: one major only, `Legacy` enabled on 1.x. | **Works after the fix.** `["Legacy"]`. Before the fix it printed the default `["Logging"]` with the flag on (and `["Legacy"]` without it). |

The trait probes (12a-12c) need the `SharedT` fixture: `./setup-fixtures.sh SharedT` (builds only that one and leaves the others untouched).

Run `nonroot-uses-both-majors` and `c-symbol-collision-wrapped-c-target` from their `root/` subdirectory: `swift run swift-run --package-path nonroot-uses-both-majors/root root`.

## How multiple majors are resolved here (prototype heuristic)

A version range that spans majors (`1.0.0..<3.0.0`) means "1.x OR 2.x", which one PubGrub node cannot express.
Rather than rework the solver, the OR is decided up front with the heuristic the graph layer already used:
a dependency binds to the **highest** major its range reaches (`majorVersionIdentity`,
`resolvedPackage(for:consumer:)`). `PackageContainerConstraint.scopedToHighestMajor()` rewrites each versioned
source-control constraint to the scoped package `pkg@M`, with the range sliced to major M, at the points where
constraints become nodes (`PubGrubPackageContainer.incompatibilites`, `VersionBasedConstraint.constraints`, and the
two places in `processInputs`). The solver then only sees single-major scoped nodes. It is switched by
`PackageContainerConstraint.scopesToHighestMajor`.

Known limitations of the heuristic:

- **No fallback to a lower major.** If the highest major can't be satisfied, nothing tries a lower one.
- **Possible duplicate copies.** A `1..<3` dependent plus a dependent that needs 1.x gets both `@2` and `@1`, where
  one `@1` would satisfy both.
- **Highest major with no versions** (e.g. `1.0.0..<3.0.0` on a repo with only 1.x tags) fails instead of falling back.
- **C/non-Swift symbols collide** across majors (probe 06).
- **The undeclared bucket is reachable only through the flat module search path** (probes 01, 05), which may be accidental.
- Pins in `Package.resolved` are keyed by plain identity, so existing pins won't match scoped identities.

The earlier approach (keep a plain `shared` node, flag packages requested at two majors, widen the term to a union) is
still in the code but unused while the switch is on. It failed whenever a package pinned one major directly and a
dependency wanted another (a later single-major requirement narrowed the union back to one major), and with three
majors (the union is no longer a single major).

Fixes that were needed on the way, independent of the approach:

1. *Workspace*: the root's own dependencies were tracked under the plain identity while everything else used the
   scoped one, so the plain one was reported missing ("exhausted attempts").
2. *Aliasing*: `addMultiMajorAliases` aliases every module in a bucket, so `fillInRest` (which only runs when a
   product has an unaliased module) never gave `Shared` the alias for its sibling `SharedSupport`. Each module now
   gets the full alias set.

## Spelling in the root: `Shared` vs `Shared_v1`

The root's compile is given `-module-alias Shared=Shared_v2`, and the compiler rejects `import Shared_v2` for an aliased
module ("use 'Shared' instead"). The bucket the root did not declare has no alias entry, so it is spelled `Shared_v1`.
Probe 08 shows one way a package can already get symmetric spelling today: declare the dependency once per major
with distinct explicit names. Each declaration's own range then picks its own bucket, and because the target depends
on two same-named modules from different products, the build uses the renamed names directly (no alias entry), so
`import Shared_v1` and `import Shared_v2` both work. The cost is the deprecated `.package(name:url:...)` spelling, and
nothing stops two declarations from sharing a name (probe 03 crashes instead of diagnosing it).

Other options to make this symmetric without that: skip the bucket alias entry for modules in root packages (plain `import Shared` then
stops working there), use the existing `directRefAliases` path (needs a consumer that sees both buckets), or add a
manifest opt-in. Libraries need the alias entry because their sources say `import Shared`.

## Limitations module aliasing can impose (identified, mostly untested)

Grounded in the code unless marked otherwise:

- **Every versioned dependency is renamed, not just ones with several majors.** `isMultipleMajorVersionPackage` is
  "the identity is scoped", and edge scoping scopes every versioned dependency, so with the flag on each such package
  gets `<Module>_v<major>` even when there is only one major (probe 09). Anything that depends on the module name changes
  (type names in `String(reflecting:)`, `Mirror`, Codable / `NSKeyedArchiver` type names, ObjC class names).
  A fix is to alias only packages with at least two buckets.
- **Resource bundle names do not follow the rename.** The bundle name is `manifest.displayName + "_" + module name`,
  computed at load time from the original names (`PackageBuilder`), so both majors of `Shared` ask for
  `Shared_Shared.bundle`. Predicted: they collide on disk and one major reads the other's resources. Untested.
- **Product names do not follow the rename.** Only modules are renamed. A dynamic library or executable product keeps its
  name, so two majors would write the same `libShared.dylib` / executable path. Untested.
- **Symbols below the Swift module level collide** (probe 06 for C): `@_cdecl`, `@_silgen_name`, `@objc(Name)` class names
  and selectors, and anything registered by name at load time have no `-module-alias` protection.
- **Re-exports** (`@_exported import`, public typealiases) leak the renamed types to clients, which cannot qualify them by
  a module name they never imported (probe 10).
- **Public API that mentions a dependency's types** cannot be composed across majors (probe 02), including protocol
  conformances and extensions, which belong to one major's types only.
- **Per-process state is duplicated per major** (verified for `static var`). The same holds for anything process-global:
  signal handlers, swizzling, notification names, `UserDefaults` keys, files and ports.
- **With more than two majors**: the bucket is always the highest major a range reaches, and each consumer sees at most
  one bucket by its own alias. Reaching the others relies on the flat search path or on distinct explicit names
  (probe 08), and a consumer depending on two buckets gets direct renamed names with no alias entry. Probe 11 exercises
  this; probe 04 already shows three flat majors work.
- **Untested**: macros and plugins (they load by module name), `@testable import` of a renamed module, and mixed
  static/dynamic linking of the same package.

## Not covered (ideas for next probes)

- Registry and branch/revision requirements (`supportedMajorVersions` is `[]` for those).
- Macros, plugins, and executable products that come from a multi-major package.
- Test targets that `@testable import` an aliased module.
- Traits interacting with a scoped bucket (see the trait unification notes).
- `swift package update` / `Package.resolved` round-trips and `swift package edit` on a scoped bucket.
