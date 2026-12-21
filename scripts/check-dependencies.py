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

"""Compare the evaluated SwiftPM manifest with the repository's module graph."""

from __future__ import annotations

import json
import sys
from pathlib import Path


def check_graph(manifest: dict, graph: dict) -> None:
    allowed = graph["targets"]
    products = graph["products"]
    targets = {target["name"]: target for target in manifest["targets"]}
    if targets.keys() != allowed.keys():
        raise ValueError(f"targets differ: {sorted(targets.keys() ^ allowed.keys())}")
    unknown = graph["platformImports"].keys() - targets.keys()
    if unknown:
        raise ValueError(f"unregistered system imports for {sorted(unknown)}")
    for name, target in targets.items():
        observed = set()
        for dependency in target["dependencies"]:
            kind, = dependency
            values = dependency[kind]
            module = values[0]
            if kind == "product":
                if module not in products or products[module] != values[1]:
                    raise ValueError(f"{name} uses an unapproved product {module} from {values[1]}")
            elif kind not in ("byName", "target") or module not in targets:
                raise ValueError(f"{name} uses an unknown dependency {module}")
            observed.add(module)
        expected = set(allowed[name])
        if observed != expected:
            raise ValueError(
                f"{name} dependencies changed: added {sorted(observed - expected)}, "
                f"missing {sorted(expected - observed)}"
            )
        root = "Tests" if name.endswith("Tests") else "Sources"
        if target.get("path") not in (None, f"{root}/{name}"):
            raise ValueError(f"{name} uses an unchecked source path")
        expected_type = "test" if root == "Tests" else "executable" if name == "MikroKhorosCLI" else "regular"
        if target["type"] != expected_type:
            raise ValueError(f"{name} has unexpected target type {target['type']}")
    print(f"SwiftPM direct dependencies verified for {len(targets)} targets")


def main() -> int:
    graph = Path(__file__).resolve().parents[1] / "docs" / "module-dependencies.json"
    try:
        check_graph(json.load(sys.stdin), json.loads(graph.read_text(encoding="utf-8")))
    except (ValueError, TypeError, KeyError, IndexError, OSError) as error:
        print(f"Invalid module graph: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
