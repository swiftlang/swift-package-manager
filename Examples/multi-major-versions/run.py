#!/usr/bin/env python3
##===----------------------------------------------------------------------===##
##
## This source file is part of the Swift open source project
##
## Copyright (c) 2026 Apple Inc. and the Swift project authors
## Licensed under Apache License v2.0 with Runtime Library Exception
##
## See http://swift.org/LICENSE.txt for license information
## See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
##
##===----------------------------------------------------------------------===##

"""Local "mini ecosystem" for exercising multiple-major-version resolution.

Everything lives in a mirror directory of git repos (default
/tmp/multi-major-corpus/mirror). Root packages use realistic https URLs; a
generated .swiftpm/configuration/mirrors.json redirects those URLs to the local
repos, so manifests never mention local paths. "Publishing" a version is just
committing a tree into a mirror repo and tagging it.

  run.py init                      rebuild the baseline mirror from the
                                   synthetic universe
  run.py list                      show repos, tags, and URL mappings
  run.py publish SPEC...           publish into the BASE mirror (persistent),
                                   e.g.
                                        run.py publish mini-nio 4.0.0
                                        run.py publish mini-grpc 2.1.0 \\
                                            --dep mini-nio=3.0.0..\\<5.0.0
                                        run.py publish grpc-swift 2.0.0 \\
                                            --from ~/src/grpc-v2 \\
                                            --url <original-git-url>
  run.py run [SCENARIO...]         run scenarios (scenarios/*.txt) against a
                                   fresh COPY of the mirror
  run.py permute SCENARIO POOL...  run a scenario under every subset of extra
                                   publishes (see README)

Environment: MULTIMAJOR_MIRROR, MULTIMAJOR_WORK, SWIFT_BUILD (defaults to
<repo>/.build/debug/swift-build).
"""
import argparse
import itertools
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from string import Template

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
MIRROR = Path(
    os.environ.get("MULTIMAJOR_MIRROR", "/tmp/multi-major-corpus/mirror"))
WORK = Path(os.environ.get("MULTIMAJOR_WORK", "/tmp/multi-major-corpus/work"))
SWIFT_BUILD = os.environ.get(
    "SWIFT_BUILD", str(REPO / ".build/debug/swift-build"))
FLAG = "--experimental-multiple-major-versions"
SCENARIOS = HERE / "scenarios"
# Lets scenario `publish:` lines say `--from $CORPUS/...`.
os.environ.setdefault("CORPUS", str(HERE))


def url(name):
    return f"https://example.test/mini/{name}.git"


# --- the synthetic universe ---------------------------------------------------
# Each package is one Swift module (`module`) exposing `<module>Info.report()`,
# which prints its own version and, recursively, the versions of the
# dependencies it actually linked. That is how a scenario observes who got what.
PKGS = {
    # stands in for swift-nio (has a C target)
    "mini-nio": {"module": "NIOCore", "c": True},
    # stands in for swift-collections
    "mini-collections": {"module": "MiniCollections"},
    # stands in for grpc-swift (1.x and 2.x)
    "mini-grpc": {"module": "GRPC"},
    # a service framework on NIO 2
    "mini-vapor": {"module": "Vapor"},
    # libCAS analogue: declares a range that spans grpc majors
    "mini-libcas": {"module": "LibCAS"},
    # pinned to grpc 1.x
    "mini-cas-legacy": {"module": "CASLegacy"},
}

# (package, major) -> {dep: (lo, hi)}. A version whose major has no row
# inherits the nearest lower major's row.
DEPS = {
    ("mini-grpc", 1): {"mini-nio": ("2.0.0", "3.0.0")},
    ("mini-grpc", 2): {"mini-nio": ("3.0.0", "4.0.0")},
    ("mini-vapor", 4): {
        "mini-nio": ("2.0.0", "3.0.0"),
        "mini-collections": ("1.0.0", "2.0.0"),
    },
    ("mini-libcas", 1): {"mini-grpc": ("1.0.0", "3.0.0")},
    ("mini-cas-legacy", 1): {"mini-grpc": ("1.0.0", "2.0.0")},
}

BASELINE = [
    ("mini-nio", "2.0.0"), ("mini-nio", "2.1.0"), ("mini-nio", "3.0.0"),
    ("mini-collections", "1.0.0"), ("mini-collections", "2.0.0"),
    ("mini-grpc", "1.0.0"), ("mini-grpc", "2.0.0"),
    ("mini-vapor", "4.0.0"),
    ("mini-libcas", "1.0.0"), ("mini-cas-legacy", "1.0.0"),
]


def deps_for(name, major, overrides):
    rows = {m: d for (n, m), d in DEPS.items() if n == name and m <= major}
    deps = dict(rows[max(rows)]) if rows else {}
    deps.update(overrides)
    return deps


SWIFT = Template("""$imports
public enum ${mod}Info {
    public static let major = $major
    public static let version = "$version"
    public static func report() -> String {
        var s = "$mod v\\(version)"$extra
        let deps: [String] = [$depreports]
        if !deps.isEmpty { s += " (" + deps.joined(separator: ", ") + ")" }
        return s
    }
}
""")


def render(name, version, dest, c_prefix=None, overrides=None):
    """Write a synthetic package tree for `name` at `version` into `dest`."""
    spec, mod = PKGS[name], PKGS[name]["module"]
    major = int(version.split(".")[0])
    deps = deps_for(name, major, overrides or {})
    pkg_deps = ",\n".join(
        f'        .package(url: "{url(d)}", "{lo}"..<"{hi}")'
        for d, (lo, hi) in deps.items())
    tdeps = [
        f'.product(name: "{PKGS[d]["module"]}", package: "{d}")'
        for d in deps]
    targets, extra = [], ""
    if spec.get("c"):
        # Real-world fix for C collisions is symbol prefixing; majors >= 3 are
        # prefixed unless told otherwise.
        prefixed = (major >= 3) if c_prefix is None else c_prefix
        sym = f"nio{major}_atomic_version" if prefixed else "nio_atomic_version"
        tdeps.append('"CNIOAtomics"')
        targets.append('        .target(name: "CNIOAtomics"),')
        (dest / "Sources/CNIOAtomics/include").mkdir(parents=True)
        (dest / "Sources/CNIOAtomics/include/CNIOAtomics.h").write_text(
            f"int {sym}(void);\n")
        (dest / "Sources/CNIOAtomics/atomics.c").write_text(
            '#include "CNIOAtomics.h"\n'
            f"int {sym}(void) {{ return {major}; }}\n")
        extra = f'\n        s += " c=\\({sym}())"'
    (dest / f"Sources/{mod}").mkdir(parents=True)
    (dest / "Package.swift").write_text(
        "// swift-tools-version: 5.9\nimport PackageDescription\n\n"
        f'let package = Package(\n    name: "{name}",\n'
        f'    products: [.library(name: "{mod}", targets: ["{mod}"])],\n'
        f"    dependencies: [\n{pkg_deps}\n    ],\n"
        "    targets: [\n"
        f'        .target(name: "{mod}", dependencies: [{", ".join(tdeps)}]),\n'
        + "\n".join(targets) + "\n    ]\n)\n"
    )
    imports = "\n".join(
        [f"import {PKGS[d]['module']}" for d in deps]
        + (["import CNIOAtomics"] if spec.get("c") else []))
    reports = ", ".join(f"{PKGS[d]['module']}Info.report()" for d in deps)
    (dest / f"Sources/{mod}/{mod}.swift").write_text(SWIFT.substitute(
        imports=imports, mod=mod, major=major, version=version, extra=extra,
        depreports=reports))


# --- mirror operations --------------------------------------------------------
def git(cwd, *args):
    subprocess.run(
        ["git", "-c", "user.name=fixture", "-c",
         "user.email=fixture@example.com", *args],
        cwd=cwd, check=True,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def mappings(mirror):
    p = mirror / "mappings.json"
    return json.loads(p.read_text()) if p.exists() else {}


def publish_tree(mirror, name, version, src, original_url=None):
    repo = mirror / name
    if not (repo / ".git").exists():
        repo.mkdir(parents=True, exist_ok=True)
        git(repo, "init", "-q")
    for child in repo.iterdir():
        if child.name != ".git":
            shutil.rmtree(child) if child.is_dir() else child.unlink()
    shutil.copytree(
        src, repo, dirs_exist_ok=True,
        ignore=shutil.ignore_patterns(".git", ".build"))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "--allow-empty", "-m", f"release {version}")
    git(repo, "tag", version)
    m = mappings(mirror)
    m[name] = original_url or m.get(name) or url(name)
    (mirror / "mappings.json").write_text(json.dumps(m, indent=2))


def publish(mirror, spec):
    """spec: 'NAME VERSION [--c-prefix|--c-unprefixed] [--dep PKG=LO..<HI]...
    [--from DIR] [--url URL]'"""
    ap = argparse.ArgumentParser(prog="publish", add_help=False)
    ap.add_argument("name")
    ap.add_argument("version")
    ap.add_argument(
        "--c-prefix", dest="c_prefix", action="store_true", default=None)
    ap.add_argument("--c-unprefixed", dest="c_prefix", action="store_false")
    ap.add_argument("--dep", action="append", default=[])
    ap.add_argument("--from", dest="src")
    ap.add_argument("--url")
    a = ap.parse_args(shlex.split(spec) if isinstance(spec, str) else spec)
    if a.src:
        publish_tree(
            mirror, a.name, a.version,
            Path(os.path.expandvars(a.src)).expanduser(), a.url)
        return
    overrides = {}
    for d in a.dep:
        pkg, rng = d.split("=", 1)
        lo, hi = rng.split("..<")
        overrides[pkg] = (lo, hi)
    with tempfile.TemporaryDirectory() as tmp:
        render(a.name, a.version, Path(tmp), a.c_prefix, overrides)
        publish_tree(mirror, a.name, a.version, tmp, a.url)


def cmd_init(_):
    shutil.rmtree(MIRROR, ignore_errors=True)
    MIRROR.mkdir(parents=True)
    for name, version in BASELINE:
        publish(MIRROR, [name, version])
    print(f"baseline mirror at {MIRROR}")


def cmd_list(_):
    for name, original in sorted(mappings(MIRROR).items()):
        tags = subprocess.run(
            ["git", "tag", "--sort=v:refname"],
            cwd=MIRROR / name, capture_output=True, text=True).stdout.split()
        print(f"{name:18} {' '.join(tags):40} {original}")


# --- scenarios ----------------------------------------------------------------
def parse_scenario(path):
    s = {
        "dep": [], "publish": [], "contains": [], "not-contains": [],
        "build": "ok", "flag": "on", "doc": [],
    }
    for line in path.read_text().splitlines():
        if line.startswith("#"):
            s["doc"].append(line.lstrip("# "))
        elif ":" in line:
            k, v = line.split(":", 1)
            if isinstance(s.get(k.strip()), list):
                s[k.strip()] = s[k.strip()] + [v.strip()]
            else:
                s[k.strip()] = v.strip()
    return s


def root_package(pkgdir, deps):
    """deps: 'NAME LO..<HI [url=URL] [product=P]'. Synthetic packages print
    their report(); others are just imported."""
    entries, products, body, imports = [], [], [], []
    for d in deps:
        parts = d.split()
        name, rng = parts[0], parts[1]
        opts = dict(p.split("=", 1) for p in parts[2:])
        lo, hi = rng.split("..<")
        entries.append(
            f'        .package(url: "{opts.get("url", url(name))}", '
            f'"{lo}"..<"{hi}")')
        product = opts.get("product") or PKGS[name]["module"]
        products.append(
            f'.product(name: "{product}", '
            f'package: "{opts.get("package", name)}")')
        imports.append(f"import {product}")
        if name in PKGS:
            body.append(f'print({product}Info.report())')
    (pkgdir / "Sources/root").mkdir(parents=True)
    (pkgdir / "Package.swift").write_text(
        "// swift-tools-version: 5.9\nimport PackageDescription\n\n"
        'let package = Package(\n    name: "root",\n    dependencies: [\n'
        + ",\n".join(entries) + "\n    ],\n"
        '    targets: [.executableTarget(name: "root", dependencies: ['
        + ", ".join(products) + "])]\n)\n")
    (pkgdir / "Sources/root/main.swift").write_text(
        "\n".join(imports + body) + "\n")


def execute(name, scn, extra_publishes=()):
    """Builds and runs one scenario in an isolated copy of the mirror.
    Returns (rc_of_build, combined_output)."""
    work = WORK / name
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    mirror = work / "mirror"
    shutil.copytree(MIRROR, mirror, symlinks=True)
    for spec in list(scn["publish"]) + list(extra_publishes):
        publish(mirror, spec)
    pkg = work / "pkg"
    if scn.get("root"):
        # Hand-written root package (a directory under scenarios/), for graphs
        # `dep:` lines can't express.
        shutil.copytree(SCENARIOS / scn["root"], pkg)
    else:
        root_package(pkg, scn["dep"])
    cfg = pkg / ".swiftpm/configuration"
    cfg.mkdir(parents=True, exist_ok=True)
    (cfg / "mirrors.json").write_text(json.dumps({"version": 1, "object": [
        {"original": original, "mirror": f"file://{mirror / n}"}
        for n, original in mappings(mirror).items()]}, indent=2))
    # Scenario mirrors are recreated every run, so versions published inside a
    # scenario get new commit hashes. Use a per-run security dir so SwiftPM's
    # global fingerprint store (~/.swiftpm/security) can't flag them as changed.
    cmd = [SWIFT_BUILD, "--package-path", str(pkg),
           "--cache-path", str(work / "cache"),
           "--security-path", str(work / "security")
           ] + ([FLAG] if scn["flag"] == "on" else [])
    build = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    out = build.stdout + build.stderr
    if build.returncode == 0:
        run = subprocess.run(
            [str(pkg / ".build/debug/root")],
            capture_output=True, text=True, timeout=120)
        out += "\n--- run ---\n" + run.stdout + run.stderr
    (work / "output.log").write_text(out)
    return build.returncode, out


def check(scn, rc, out):
    problems = []
    if (rc == 0) != (scn["build"] == "ok"):
        problems.append(f"expected build {scn['build']}, got exit {rc}")
    problems += [f"missing: {c}" for c in scn["contains"] if c not in out]
    problems += [
        f"unexpected: {c}" for c in scn["not-contains"] if c in out]
    return problems


def cmd_run(args):
    if args.names:
        paths = [SCENARIOS / f"{n}.txt" for n in args.names]
    else:
        paths = sorted(SCENARIOS.glob("*.txt"))
    failed = 0
    for p in paths:
        scn = parse_scenario(p)
        missing = [
            v for v in scn.get("requires-env", "").split()
            if v not in os.environ]
        if missing:
            print(f"SKIP  {p.stem}  (set {', '.join(missing)})")
            continue
        rc, out = execute(p.stem, scn)
        problems = check(scn, rc, out)
        failed += bool(problems)
        print(f"{'PASS' if not problems else 'FAIL'}  {p.stem}")
        for prob in problems:
            log = WORK / p.stem / "output.log"
            print(f"        {prob}   (log: {log})")
    sys.exit(1 if failed else 0)


def cmd_permute(args):
    scn = parse_scenario(SCENARIOS / f"{args.scenario}.txt")
    for k in range(args.max + 1):
        for subset in itertools.combinations(args.pool, k):
            rc, out = execute(f"{args.scenario}-permute", scn, subset)
            label = " + ".join(subset) or "(none)"
            err = next((ln for ln in out.splitlines() if "error:" in ln), "")
            if rc == 0:
                reports = [
                    ln for ln in out.split("--- run ---")[-1].splitlines()
                    if " v" in ln]
            else:
                reports = []
            print(f"{'ok  ' if rc == 0 else 'FAIL'} {label}\n       {err}")
            for r in reports:
                print(f"       {r}")


def main():
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("init").set_defaults(fn=cmd_init)
    sub.add_parser("list").set_defaults(fn=cmd_list)
    p = sub.add_parser("publish")
    p.add_argument("spec", nargs=argparse.REMAINDER)
    p.set_defaults(fn=lambda a: publish(MIRROR, a.spec))
    p = sub.add_parser("run")
    p.add_argument("names", nargs="*")
    p.set_defaults(fn=cmd_run)
    p = sub.add_parser("permute")
    p.add_argument("scenario")
    p.add_argument("pool", nargs="+")
    p.add_argument("--max", type=int, default=2)
    p.set_defaults(fn=cmd_permute)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
