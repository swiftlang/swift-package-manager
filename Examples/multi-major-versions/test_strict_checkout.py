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
"""Clean strict replay must build and run s03 with the original pinned revisions."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class StrictCheckoutTests(unittest.TestCase):
    def test_two_nio_majors(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            env = dict(os.environ, MULTIMAJOR_MIRROR=str(work / "mirror"),
                       MULTIMAJOR_WORK=str(work / "work"))
            repo = Path(__file__).resolve().parents[2]
            env.setdefault("SWIFT_BUILD", str(repo / ".build/debug/swift-build"))
            runner = [sys.executable, str(Path(__file__).with_name("run.py"))]
            scenario = "s03-two-nio-majors"
            for args in [["init"], ["run", scenario]]:
                subprocess.run(runner + args, env=env, check=True)
            case = work / "work" / scenario
            pkg = case / "pkg"
            lock = pkg / "Package.resolved"
            original = lock.read_bytes()
            pins = {
                p["identity"]: p["state"]["revision"]
                for p in json.loads(original)["pins"]
            }
            self.assertNotEqual(pins["mini-nio@2"], pins["mini-nio@3"])
            build = pkg / ".build"
            shutil.rmtree(build)
            result = subprocess.run([
                env["SWIFT_BUILD"], "-j", "1", "--package-path", str(pkg),
                "--cache-path", str(case / "cache"),
                "--security-path", str(case / "security"),
                "--experimental-multiple-major-versions",
                "--only-use-versions-from-resolved-file",
            ], env=env, capture_output=True, text=True, timeout=900)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn(
                "an out-of-date resolved file was detected",
                result.stdout + result.stderr
            )
            self.assertEqual(lock.read_bytes(), original)
            for identity, revision in pins.items():
                checkout = build / "checkouts"
                if identity in ("mini-nio@2", "mini-nio@3"):
                    checkout /= "mini-nio"
                checkout /= identity
                self.assertTrue((checkout / ".git").is_dir(), str(checkout))
                head = subprocess.check_output(
                    ["git", "rev-parse", "HEAD"], cwd=checkout, text=True
                )
                self.assertEqual(head.strip(), revision)
                print(f"{identity}: {head.strip()} at {checkout.relative_to(build)}")
            output = subprocess.check_output([build / "debug/root"], text=True)
            print(output)
            self.assertIn("Vapor v4.0.0 (NIOCore v2.1.0", output)
            self.assertIn("GRPC v2.0.0 (NIOCore v3.0.0", output)


if __name__ == "__main__":
    unittest.main()
