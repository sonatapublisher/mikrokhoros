#!/usr/bin/env python3
# Copyright © 2026 mikrokhoros contributors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Run the SwiftPM-built corelibs XCTest binary with one process per case.

SwiftPM buffers the Windows suite's output until the child exits. A stalled
case used to consume the entire job without identifying even the last test.
The workflow builds the package and runs Swift Testing in the previous step.
"""

import re
import subprocess
import sys
from pathlib import Path

directory = subprocess.check_output(["swift", "build", "--show-bin-path"], text=True).strip()
runner = Path(directory) / "MikroKhorosPackageTests.xctest"
if not runner.is_file():
    sys.exit(f"Expected a built XCTest runner at {runner}")
cases = subprocess.check_output(
    ["swift", "test", "list", "--skip-build", "--disable-swift-testing"], text=True
).splitlines()
if not cases or len(set(cases)) != len(cases) or any(case.count("/") != 1 for case in cases):
    sys.exit("Invalid or empty SwiftPM XCTest discovery output")

failures = []
for index, case in enumerate(cases, 1):
    print(f"[{index}/{len(cases)}] {case}", flush=True)
    try:
        result = subprocess.run(
            [str(runner), case], timeout=90, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
        )
    except subprocess.TimeoutExpired as error:
        print((error.stdout or b"").decode("utf-8", errors="replace"))
        print(f"Timed out after 90 seconds in {case}")
        failures.append(case)
        continue
    output = result.stdout.decode("utf-8", errors="replace")
    if result.returncode or not re.search(r"Executed 1 tests?,", output):
        print(output)
        failures.append(case)
if failures:
    sys.exit(f"{len(failures)} unsuccessful XCTest cases\n" + "\n".join(failures))
print(f"All {len(cases)} discovered XCTest cases completed successfully.")
