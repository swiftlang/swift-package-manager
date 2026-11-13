# swift package audit

@Metadata {
    @PageImage(purpose: icon, source: command-icon)
}

Check dependencies for known security vulnerabilities.

```
package audit [--package-path=<package-path>]
  [--severity-threshold=<low|moderate|high|critical>]
  [--format=<text|json>]
  [--ignore=<id>...]
  [--primary-id=<osv|cve>]
  [--fail-on-unchecked]
  [--advisory-database=<url>]
  [--no-advisory-database]
  [--no-registry-advisories]
  [--verbose]
```

## Overview

`swift package audit` reads the resolved dependency graph of the package (the pins in `Package.resolved`), looks up
advisories for each resolved package version, and reports the findings. If the dependencies have not been resolved
yet, the command resolves them first. It does not build anything.

Traits are handled as in other commands: dependencies are resolved with the package's default traits, unless
`--traits`, `--enable-all-traits`, or `--disable-default-traits` is passed, and dependencies that are only used with
traits that are not enabled are not audited. To audit every trait configuration, for example in CI, pass
`--enable-all-traits`, which resolves and pins the dependencies of all traits first, as
`swift package resolve --enable-all-traits` does. Trait options must come before the options of `audit`. Platform
conditions are not evaluated, so dependencies that are only used on another platform are audited too.

If a dependency mirror is configured, packages are looked up by their original location, since advisories describe
the original package.

Advisories come from two sources, and findings from both are merged:

- An OSV-compatible database, queried with the `SwiftURL` ecosystem for source control dependencies and for the
  repository URLs of registry dependencies. The default database is `https://api.osv.dev`. Records that name a
  package by its bare repository name (such as `swift-nio-http2`) are also found, and are reported only when they
  reference the dependency's repository.
- The package registry that provided a registry dependency, if it publishes advisories.

Branch- and revision-based dependencies can only be checked by a database that supports commit queries, and local
(path) dependencies are never checked; such packages are reported as *unchecked*. Pass `--verbose` to list them with
the reason.

Before sending anything, the command prints each source it queries.

For each finding, the text output shows the severity, the advisory ID and aliases, the summary, the package and its
resolved version, every dependency path to it, the patched versions, how it can be fixed, and a link to the advisory:

```
High      GHSA-xxxx-xxxx-xxxx (CVE-2026-12345)
          Regular expression denial of service in RegEx
Package   https://github.com/example/RegEx 1.4.2
Path      MyApp > PatternMatcher > RegEx
Fixed in  1.4.3
Fix       Run `swift package audit fix` (within current requirements)
More info https://osv.dev/vulnerability/GHSA-xxxx-xxxx-xxxx

Found 1 vulnerability (1 high) in 14 scanned packages.
```

With `--format json`, the command writes a single JSON object to standard output instead. Each finding contains the
OSV record of the advisory unchanged, and an `id`. With `--primary-id cve`, the `id`, and the ID shown first in the
text output, is a CVE alias of the advisory (the lowest one if there are several), or the OSV ID if the advisory has
no CVE alias.

### Exit status

| Status | Meaning |
| --- | --- |
| 0 | No findings at or above the threshold, and (with `--fail-on-unchecked`) every package was checked |
| 1 | The command failed, for example because of a network error, an invalid configuration, or missing consent to use the default database (SwiftPM's usual failure status) |
| 2 | Findings at or above the threshold, or unchecked packages with `--fail-on-unchecked` |
| 64 | Invalid arguments, for example passing both `--no-advisory-database` and `--no-registry-advisories` (the usage error status of Swift Argument Parser) |

Advisories with an unknown severity meet any threshold, so that a missing severity never hides a finding. Ignored
advisories never affect the exit status.

### Configuring the advisory database

The advisory database is the first of:

1. the `--advisory-database` option;
2. the package's setting, stored in `.swiftpm/configuration/audit.json`;
3. the user's setting, stored in the shared SwiftPM configuration directory;
4. `https://api.osv.dev`.

The default database is a third-party service, and auditing sends it the names and versions of the dependencies. When
neither an option nor a setting chooses a database, the command asks whether to use it, and saves the answer as the
package's setting, so that consenting for one package never sends the dependencies of another. If the command cannot ask, for example in CI, it fails with status 1 instead; pass
`--advisory-database` or configure a database to use one without being asked.

Manage the settings with `swift package config`:

```
swift package config set-advisory-database <url> [--global]
swift package config unset-advisory-database [--global]
swift package config get-advisory-database [--global]
```

With `--global`, `set-advisory-database` and `unset-advisory-database` change the user's setting instead of the
package's. `get-advisory-database` prints the database that `swift package audit` uses when no
`--advisory-database` option is passed; with `--global`, the package's setting is not considered.

### Fixing vulnerabilities

`swift package audit fix` audits the package, then upgrades the vulnerable dependencies it can:

```
package audit fix [--dry-run]
  [--allow-manifest-changes]
  [--allow-major-upgrades]
  [--verify]
  [<options of swift package audit>]
  [<package>...]
```

Each package with findings at or above the severity threshold is handled according to its fix classification. If
packages are given by identity, only their findings are handled; naming a package that is not a dependency is an
error.

- Packages that can be fixed within the current requirements are updated, with the same semantics as
  `swift package update <package>`, including the trait options. Only `Package.resolved` changes.
- With `--allow-manifest-changes`, a requirement in the root `Package.swift` that excludes every patched version has
  its lower bound raised to the lowest patched version, keeping the kind of requirement (`from:`,
  `.upToNextMinor(from:)`, `exact:`, or a range). If the change crosses a major version, `--allow-major-upgrades` is
  also required. A requirement that cannot be edited safely, for example because it is a branch or revision
  requirement or is not written as a string literal, is reported and left unchanged.
- Packages whose patched versions are excluded by another dependency, or that have no patched version, are reported
  and left unchanged.

The command prints the changes it made and the findings it could not fix. It exits with status 0 once the planned
changes are applied, even if some findings could not be fixed, so that a CI job that fixes one package is not failed
by the others. If updating the dependencies fails, `Package.swift` and `Package.resolved` are restored to their
previous contents and the command fails with status 1.

With `--verify`, the command then audits the package again, prints the remaining findings, and sets its exit status
from them, as `swift package audit` does.

With `--dry-run`, `Package.swift` and `Package.resolved` are not changed, not even a `Package.resolved` that resolving
the dependencies to audit them would otherwise create or update; repository checkouts and caches may still be fetched.
The command prints the planned changes and sets its exit status from the current findings.

```
$ swift package audit fix --dry-run
Would update https://github.com/example/RegEx 1.4.2 -> 1.4.3 (Package.resolved)
Cannot fix mona.NetKit 2.8.0: the patched version 3.0.0 is outside the requirement in Package.swift; re-run with --allow-manifest-changes --allow-major-upgrades to update it.
```

A newer version of a package can depend on packages that the pinned version did not, or no longer depend on some,
even within the current requirements. The packages added to or removed from `Package.resolved` this way are listed as
well (`Would add ...`, `Would remove ...`), and those added are audited with `--verify` or by the next
`swift package audit`.

With `--format json`, the planned and applied changes are written to standard error, so that standard output holds
only a JSON report: of the remaining findings with `--verify`, and otherwise of the findings the changes were planned
from.

## Options

| Option | Description |
| --- | --- |
| `--severity-threshold <low\|moderate\|high\|critical>` | Lowest severity that causes a failing exit status (default: `low`). |
| `--format <text\|json>` | Output format (default: `text`). |
| `--ignore <id>` | Ignore an advisory by ID or alias. Can be repeated. |
| `--primary-id <osv\|cve>` | Which identifier to show first for each finding (default: `osv`). |
| `--fail-on-unchecked` | Fail if any package could not be checked. |
| `--advisory-database <url>` | OSV-compatible database to query: an `https://` URL of a server implementing the OSV API, or a `file://` URL of a local directory or ZIP archive of OSV records. |
| `--no-advisory-database` | Do not query an OSV-compatible database. |
| `--no-registry-advisories` | Do not query package registries for advisories. |

`--no-advisory-database` and `--no-registry-advisories` cannot be used together.

### Options of `swift package audit fix`

`swift package audit fix` accepts all the options above, and:

| Option | Description |
| --- | --- |
| `--dry-run` | Show the planned changes without applying them. |
| `--allow-manifest-changes` | Allow changing dependency requirements in the root `Package.swift`. |
| `--allow-major-upgrades` | With `--allow-manifest-changes`, allow requirement changes that cross a major version. |
| `--verify` | Audit the package again after applying the changes, and exit according to the remaining findings. |
