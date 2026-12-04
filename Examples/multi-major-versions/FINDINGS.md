# Multiple major versions in SwiftPM: prototype findings

Enabled with `--experimental-multiple-major-versions` (hidden, off by default). With the flag off, SwiftPM behaves
as before: requirements on different majors of one package are an ordinary resolution error.

Labels: **observed** = seen in a run. **predicted** = reasoned from the code, not run. **untested** = not examined.

## How it works

- A dependency whose version range spans majors means "1.x OR 2.x", which one PubGrub node cannot express.
- The prototype decides the OR with a heuristic: a dependency binds to the **highest** major its range reaches
  (`1.0.0..<3.0.0` -> major 2). Each constraint is rewritten to a major-scoped package (`shared@2`), with its range
  sliced to that major, before the solver sees it. The solver only ever sees single-major scoped nodes.
- Each scoped package is checked out separately and its modules are renamed `<Module>_v<major>`
  (`Shared` -> `Shared_v1`, `Shared_v2`) using the compiler's `-module-alias`, so same-named modules can coexist.

## What each example showed

| # | Setup | Result |
|---|-------|--------|
| 01 | Root declares `Shared 1..<3`; LibOne uses 1.x, LibTwo uses 2.x | **Observed: works.** The root writes `Shared` for its own bucket (2.x) and `Shared_v1` for the other. `import Shared_v2` is a compiler error (it is an alias target). Per-major state is isolated. `canImport` says `yes` for every spelling, so it is not a reliable probe. |
| 02 | Root pins 2.x; LibOne is 1.x, LibTwo is 2.x | **Observed: works.** `Shared_v1.Token` and `Shared_v2.Token` are different types. With `-Xswiftc -DMISMATCH` the compiler reports "cannot convert Shared_v1.Token to Shared_v2.Token". Only primitives bridge majors. |
| 03 | Same URL declared twice, once per major | **Observed: crashes in the graph.** Resolution succeeds (both majors decided), but the product lookup key `<declared name>_<product>` is `shared_Shared` for both, so `Dictionary(uniqueKeysWithValues:)` traps. Validation only warns "duplicate dependency". Should be a diagnostic. |
| 04 | Three libraries on majors 1, 2, 3 | **Observed: works.** `sharedMajor` is `1 2 3`, state is isolated per major. |
| 05 | A non-root package uses its own bucket and a sibling's other major | **Observed: works.** Same spelling rule as 01. |
| 06 | C target with the same symbol in two majors | **Observed: fails at link time.** `duplicate symbol '_shared_c_version'`. Aliasing renames Swift modules (the objects become `CSharedC_v1.o` and `_v2.o`) but cannot rename symbols inside compiled C. A real limit. |
| 07 | Two libraries on two majors, no direct declaration | **Observed: works.** The baseline (same shape as `basic-example`). |
| 08 | Same URL declared twice with distinct explicit names (`.package(name: "SharedV1", ...)`, `SharedV2`) | **Observed: works, symmetrically.** The root imports `Shared_v1` and `Shared_v2`. Distinct names keep the lookup keys apart, and the build uses renamed names directly. Uses the deprecated `name:` spelling. |
| 09 | Only ONE major in the graph | **Observed:** still renamed (`Shared_v1.Token` with the flag, `Shared.Token` without). Every versioned dependency is renamed, not just those with several majors. |
| 10 | Two libraries re-export different majors of `Shared` | **Observed:** one re-export is fine; with `-Xswiftc -DBOTH`, "ambiguous use of 'Token'" (candidates in `Shared_v1` and `Shared_v2`). |
| 11 | Three majors through a diamond of intermediate packages, plus a direct `1..<4` declaration | **Observed:** resolution and aliasing succeed (one checkout per major), but the root's `import Shared` failed: its compile had no `-module-alias` at all, so its own bucket is only reachable as `Shared_v3`. Cause is a hypothesis. The rerun with `import Shared_v3` has **not been reported yet**. |
| 12a-c | One package whose declared trait list differs per major; consumers request different traits of each major; plus a single-major control | **Observed: works after a fix.** Each major gets exactly the traits requested of it. Before the fix, requests were silently dropped for every versioned dependency (see Traits). |

## What works

- Resolving two and three majors side by side, including through a diamond.
- Libraries whose source says `import Shared` keep compiling against their own major, unmodified.
- Isolation: separate types and separate global state per major.
- One package using two majors: its own bucket as `Shared` plus the other as `Shared_v1`, or both symmetrically via
  distinct explicit declaration names (08).
- Default mode: meant to match stock SwiftPM. Reported as working, but no specific check (for example SwiftPM's own graph) was seen.

## Limits that were observed

- C and other non-Swift symbols collide at link time (06).
- Values cannot cross majors; only primitives bridge them (02).
- Re-exports become ambiguous when two majors are re-exported (10).
- Every versioned dependency is renamed even with a single major (09). Runtime-visible names change:
  `String(reflecting:)`, `Mirror`, Codable and `NSKeyedArchiver` type names, ObjC class names.
- Every versioned dependency is also **checked out under the scoped layout** with the flag on, even with a single major
  (09: `checkouts/Shared/shared@1`, observed; without the flag it is a plain `checkouts/Shared`). `from:`, `.upToNextMajor`,
  `.exact` and ranges crossing a major are scoped; `.upToNextMinor`, branch, revision, path and registry dependencies keep
  the plain layout. The directory name is the major (`@1`), not the full version.
- Duplicate same-named declarations crash instead of producing a diagnostic (03).
- The spelling of a package's own bucket (`Shared` vs `Shared_v3`) appears to depend on what else is in the graph (11).
  Source can break from a change elsewhere in the graph.
- The undeclared bucket (`Shared_v1` in the root) is reachable through SwiftPM's flat module search path rather than a
  declared dependency, so it may break if scoping gets stricter.

## Heuristic limits

- No fallback to a lower major if the highest cannot be satisfied.
- Possible duplicate copies: a `1..<3` dependent plus a dependent needing 1.x gets both `@2` and `@1`.
- A highest major with no published versions fails instead of falling back.
- Pins in `Package.resolved` are keyed by plain identity, so existing pins will not match scoped identities.

## Predicted from the code, untested

- Resource bundles: the name is `displayName_moduleName`, built from the original names, so both majors want
  `Shared_Shared.bundle` and likely collide on disk.
- Product names: only modules are renamed, so dynamic libraries and executables from two majors likely write the same path.
- `@_cdecl`, `@_silgen_name`, and `@objc(Name)` class names and selectors collide (no module-level protection).
- Process-global state is duplicated per major (signal handlers, swizzling, notification names, `UserDefaults` keys,
  files, ports). Verified only for `static var`.
- Public API that exposes a dependency's types cannot be composed across majors, including conformances and extensions.
- Macros and plugins (loaded by module name), `@testable import` of a renamed module, mixed static and dynamic linking.

## Traits

Probes 12a-12c use `SharedT`, whose declared trait list differs per major (1.x: `Logging` default, `Legacy`;
2.x: `Metrics` default, `Tracing`). Each enabled trait becomes a compilation condition, so the module reports the
traits it was built with.

**Observed bug (fixed): requested traits were silently dropped for every versioned dependency while the flag was on.**
Even the single-major control printed the default (`["Logging"]`) instead of the requested `["Legacy"]`; with the flag off
it printed `["Legacy"]`. No error or warning was produced.

Cause: trait requests were written under the plain identity (`enabledTraitsMap[dependency.identity]`, so `sharedt`),
but a scoped checkout's manifest is loaded under the scoped identity (`manifest.packageIdentity` is `sharedt@1`), so the
read missed the request and the package fell back to its defaults.

Fix: key all trait-request accesses by `dependency.majorVersionIdentity` (five sites: two writes in
`Workspace+Traits.updateEnabledTraits(forDependency:)`, `PackageGraphRoot.constraints`, and two lookups in
`Workspace+Manifests`). With the flag off `majorVersionIdentity == identity`, so default behaviour is unchanged. Each
major now has its own entry, so requests cannot leak between majors.

**Observed after the fix:** each major receives exactly the traits requested of it (12a: 1.x `["Legacy"]`, 2.x
`["Tracing"]`; 12b: 1.x `["Legacy"]`, 2.x its default `["Metrics"]`; 12c: `["Legacy"]`).

Correction to an earlier prediction: reading only the write side suggested that requests from both majors would be
merged under one key and cause cross-major invalid-trait errors. That did not happen, because reads were already scoped;
the actual failure was lost requests. The merge concern does not apply once keys are scoped.

**Still untested** for traits: two parents requesting different traits of the same major (unification), disabling
default traits (`traits: []`) on one major, trait-guarded dependencies of a multi-major package, and different traits per
declaration in the 08 pattern (distinct explicit names). Probe 12c with the flag off is the regression check for the
default path.

**Note, not specific to the prototype: traits on a range that spans majors.** Traits do not take part in version
selection. SwiftPM picks the highest version the range allows, then validates the requested traits against that version's
manifest. So `1.0.0..<3.0.0` with `traits: ["Legacy"]` resolves to 2.x, and if 2.x does not declare `Legacy` it is an
error (or, for a package with no traits at all, a warning and the defaults), with no fallback to 1.x. The trait request
is effectively a hidden constraint the solver cannot see. It is rare in stock SwiftPM because ranges normally stay within
one major and traits are meant to be additive; it matters more once ranges span majors, as they do here. Possible
directions: a better diagnostic, or making "version does not declare the requested traits" an incompatibility, as is done
for tools versions. Per-major declarations (probe 08) avoid it today.

## Products, product aliasing and dylibs

All of this is **predicted** from the code; no probe has been run for it.

Two mechanisms share the word "aliasing":

- **Module aliasing** is compile-time: `-module-alias Shared=Shared_v2`, per module. This is what the prototype injects.
- **Product aliasing** in SwiftPM is a *lookup* rule, not a rename: when aliasing is in use, a target's product reference
  is resolved by the package-qualified ID `<declared package name>_<product>` so same-named products from different
  packages can be told apart. Output product names are unchanged.

How the prototype combines them:

- **The lookup switches to product-ID mode.** The prototype forces "aliasing used" whenever any scoped package exists, so
  graph loading looks products up by ID for every package whose tools version is 5.2 or newer.
- **Old manifests cannot take part.** A package with tools-version below 5.2 (`doesNotSupportProductAliases`) falls back to
  lookup by product name, so two same-named products from two majors give a `duplicateProduct` error (plus a warning that
  product aliasing needs 5.2 or later).
- **Product IDs are bucket-aware, the graph's lookup key is not.** Product IDs include the package identity, so scoped ones
  are distinct (`shared@1_Shared`, `shared@2_Shared`), and `ModuleAliasTracker.productID(for:consumer:)` rewrites a
  consumer's reference accordingly. The graph's lookup map builds its key from the *declared* name, which is the 03 crash.
- **User-written `moduleAliases:` on a multi-major product would conflict.** User aliases and the synthesized ones both
  go through `addAliases`, which throws `multipleModuleAliases` when one module in one origin package gets two different
  aliases. `["Shared": "MyShared"]` against the synthesized `Shared` -> `Shared_v2` should hit it. Nothing merges them.

Dylibs and other products:

- **Only modules are renamed; product names are not.** Library products use `PRODUCT_NAME = product.name` with
  `EXECUTABLE_PREFIX = lib`, so the file name follows the product name.
- **Static (default) libraries work.** They link per-module objects (`Shared_v1.o`, seen in 06), and Swift symbols are
  mangled with the module name, so the majors' symbols do not clash.
- **Explicit `.dynamic` products likely collide.** Both majors would produce `libShared.dylib` with the same install name
  in the same output directory: one overwrites the other, or both consumers load one image (dyld identifies images by
  install name) and the other major's symbols are missing.
- **`.automatic` products may also hit it.** The Swift Build backend creates a dynamic variant of ordinary library products
  (for previews and playgrounds) under the same product name. Whether a normal `swift build` builds it is unknown.
- **Binary targets / XCFrameworks cannot be module-aliased** (the module name is fixed inside the binary), so two majors
  shipping a binary target with the same module name would conflict.
- **Executable products** from two majors would collide on output name for the same reason.

Fix direction: when the flag is on, suffix the product name for scoped packages' dynamic and executable products
(`PRODUCT_NAME = product.name + "_v<major>"`), so file names, install names and `@rpath` references follow the bucket.
The tracker already has the major available; the change would sit in the PIF product builder. Binary targets would need
to be documented as unsupported.

Proposed probe (not built): a fixture `SharedD` with a `.library(type: .dynamic)` product at two majors plus two small
libraries. Expected: a collision on `libSharedD.dylib` or a missing-symbol failure.

## Switching the flag on and off

Observed: the scoped checkout layout above. The rest is **predicted** from the code (not run):

- Flipping the flag changes the identity of every scoped (versioned) dependency, so each is removed and re-checked-out.
  Removals run before adds, so the plain and scoped layouts should not collide, and resolution should not fail. It is
  every versioned dependency, not only the multi-major ones. If the repository cache is keyed by the base identity (the
  checkout lookup uses `identityWithoutMajor()`), the re-clone is local rather than from the network; not confirmed.
- `Package.resolved` gets pins under the scoped identities, which a flag-off resolution ignores and overwrites. With
  `--only-use-versions-from-resolved-file` and the flag off, the scoped pins would be missing.
- `ManagedDependencies.multipleMajorVersions` is in memory only. After a restart with the flag on it is empty, so a
  missing scoped checkout would be restored into the plain `checkouts/Name` instead of `checkouts/Name/name@N`, and the
  missing-package tolerance based on it is lost. Inferring multi-major from the identity (`id != id.withoutMajor()`)
  instead of a stored set would close this.
- The flag, not the tools version, gates the prototype; only product-ID lookup needs tools-version 5.2 or newer.

Fix direction: after resolution, collapse any package that ended up with a single bucket back to its plain identity before
the workspace sees the bindings. Single-major packages would then keep the stock layout, identity and module names (also
fixing 09's renaming), and only packages with two or more buckets would be scoped. Trait keys and some graph lookups are
keyed by scoped identity and would have to follow the same collapse.

## Where an experimental release could work

Narrow scope, opt-in behind the flag:

- Pure-Swift libraries with no C targets, no resources, no dynamic products, no re-exports, and no public API that
  mentions the multi-major dependency's types.
- Several libraries in a graph depending on different majors of an implementation detail (for example Alamofire 4 and 5
  under two wrappers), where the app only touches the libraries' own APIs.
- Packages whose trait use is simple: each parent requests traits of the major it depends on (verified for one request
  per major); unification and disabling are untested.

Before release:

1. Scope, rename and check out only packages that actually have two or more buckets (fixes 09 and the flag-flip re-clone).
2. Turn the 03 crash and the 11 spelling surprise into clear diagnostics.
3. Probe trait unification, `traits: []`, and trait-guarded dependencies across majors (trait requests are now keyed
   by scoped identity).
4. Scope product names for dynamic and executable products of scoped packages, or document them as unsupported, and make
   user-written `moduleAliases:` on a multi-major product a clear diagnostic.
5. Document as unsupported: C targets, resources, binary targets, dynamic libraries, re-exports, cross-major values.

## Running the examples

Run from `Examples/multi-major-versions/scenarios`. Create the local fixtures first with `./setup-fixtures.sh`.
Use `rm -rf .build Package.resolved` in an example when switching flags or after fixture changes.

    swift run swift-run --experimental-multiple-major-versions --package-path 01-aliased-names-probe probe
    swift run swift-run --experimental-multiple-major-versions --package-path 10-reexport-ambiguity -Xswiftc -DBOTH reexport
    swift run swift-run --experimental-multiple-major-versions --package-path 11-three-majors-diamond/root root

Examples 05, 06 and 11 have their package in a `root/` subdirectory. The flag goes before `--package-path`.
