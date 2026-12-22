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

"""Compare one or more khoros builds against the same disposable histories.

Run with local release executables you trust as positional arguments. The first executable
creates every fixture. Outputs JSON lines. No provider, GUI or live product is used.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


def binary_path(value: Path) -> Path:
    try:
        path = value.resolve(strict=True)
    except (OSError, RuntimeError, ValueError) as error:
        raise argparse.ArgumentTypeError("cannot resolve the khoros executable") from error
    expected = "khoros.exe" if os.name == "nt" else "khoros"
    if path.name != expected or not path.is_file() or not os.access(path, os.X_OK):
        raise argparse.ArgumentTypeError(f"expected a built {expected} executable")
    return path


def world_id(value: object) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{32}", value):
        raise ValueError("unexpected ID for the initialized world")
    return value


def environment(root: Path) -> dict[str, str]:
    env = {"HOME": str(root.parent), "MIKROKHOROS_HOME": str(root), "PATH": os.defpath, "NO_COLOR": "1"}
    if os.name == "nt":
        env.update(SystemRoot=os.environ["SystemRoot"], USERPROFILE=str(root.parent))
    return env


def history(binary: Path, root: Path, document: bytes) -> list[dict]:
    head = json.loads(document)
    if "journalVersion" not in head:
        return head["operations"]
    result = subprocess.run(
        [str(binary), "--output", "json", "world", "export"], stdin=subprocess.DEVNULL,
        capture_output=True, check=True, env=environment(root), cwd=root.parent,
    )
    exported = json.loads(result.stdout)
    if exported["worldID"] != head["index"]["worldID"]:
        raise RuntimeError("fixture selection changed during validation")
    return exported["operations"]


def storage_bytes(path: Path) -> int:
    return path.stat().st_size + sum(p.stat().st_size for p in path.with_suffix(".journal").glob("*.json"))


def invoke(binary: Path, root: Path, args: list[str]) -> tuple[float, int | None]:
    env = environment(root)
    peak = None
    with tempfile.TemporaryFile() as error:
        start = time.perf_counter()
        with subprocess.Popen(
            [str(binary), *args], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=error, env=env, cwd=root.parent,
        ) as child:
            if hasattr(os, "wait4"):
                _, status, usage = os.wait4(child.pid, 0)
                child.returncode = os.waitstatus_to_exitcode(status)
                peak = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
            else:
                child.wait()
            elapsed = (time.perf_counter() - start) * 1000
            if child.returncode:
                error.seek(0)
                raise RuntimeError(f"{binary.name} {args[:2]} failed: {error.read(1024)!r}")
    return elapsed, peak


def successful_move(record: dict, selected: str) -> bool:
    activity = record.get("activity", [])
    return (
        record.get("worldID") == selected and record.get("actor") == "agent"
        and len(activity) == 1 and activity[0].get("operation") == "move"
        and activity[0].get("success") is True
    )


def measure(binaries: list[Path], fixture: Path, label: str, args: list[str], repeats: int,
            worlds: int, actions: int, selected: str) -> None:
    relative = Path("worlds", f"{selected}.json")
    before = (fixture / relative).read_bytes()
    entries = history(binaries[0], fixture, before)
    before_bytes = storage_bytes(fixture / relative)
    rows: list[list[tuple[float, int | None, int]]] = [[] for _ in binaries]
    # Interleave builds, rotate their order, and exclude copy/validation from
    # elapsed time. Each process starts from exactly the same product bytes.
    for attempt in range(repeats + 1):
        for step in range(len(binaries)):
            index = (attempt + step) % len(binaries)
            with tempfile.TemporaryDirectory(dir=fixture.parent) as temp:
                product = Path(temp) / "product"
                shutil.copytree(fixture, product)
                elapsed, peak = invoke(binaries[index], product, args)
                result = (product / relative).read_bytes()
                if label == "turn":
                    operations = history(binaries[index], product, result)
                    if (len(operations) != len(entries) + 1 or operations[:-1] != entries
                            or not successful_move(operations[-1], selected)):
                        raise RuntimeError("a measured turn did not append one successful move")
                elif result != before or storage_bytes(product / relative) != before_bytes:
                    raise RuntimeError("the measured read changed the selected World")
                if attempt:
                    rows[index].append((elapsed, peak, storage_bytes(product / relative)))
    for binary, samples in zip(binaries, rows):
        peaks = [row[1] for row in samples if row[1] is not None]
        print(json.dumps({
            "build": str(binary), "worlds": worlds, "prior_turns": actions, "operation": label,
            "samples": repeats, "before_bytes": before_bytes, "after_bytes": samples[-1][2],
            "median_ms": round(statistics.median(row[0] for row in samples), 2),
            "median_peak_rss_bytes": statistics.median(peaks) if peaks else None,
        }), flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binaries", type=Path, nargs="+")
    parser.add_argument("--repeats", type=int, default=5)
    parser.add_argument("--worlds", type=int, nargs="+", default=[1, 8, 24])
    parser.add_argument("--turns", type=int, nargs="+", default=[0, 64, 256])
    options = parser.parse_args()
    if options.repeats < 1 or min(options.worlds) < 1 or min(options.turns) < 0:
        parser.error("counts must be positive, except for a zero-turn history")
    # Resolve all selections before running any of them. A disposable data
    # directory isolates world state, but does not sandbox a program.
    try:
        binaries = [binary_path(value) for value in options.binaries]
    except argparse.ArgumentTypeError as error:
        parser.error(str(error))
    first = binaries[0]
    with tempfile.TemporaryDirectory(prefix="khoros-benchmark-") as temp:
        seed = Path(temp).resolve() / "seed"
        seed.mkdir()
        invoke(first, seed, ["init"])
        current = world_id(json.loads((seed / "worlds/index.json").read_bytes())["currentWorldID"])
        selected_path = Path("worlds", f"{current}.json")
        initial = len(history(first, seed, (seed / selected_path).read_bytes()))
        turns = 0
        for target in sorted(set(options.turns)):
            # Multiple --action flags describe one response. One invocation
            # per turn keeps both the journal and the stated history exact.
            while turns < target:
                direction = "move west" if turns % 2 else "move east"
                invoke(first, seed, ["shell", "agent", "--action", direction])
                turns += 1
            expected = (seed / selected_path).read_bytes()
            operations = history(first, seed, expected)
            if len(operations) != initial + target or not all(
                successful_move(record, current) for record in operations[initial:]
            ):
                raise RuntimeError("fixture history does not match the requested number of moves")
            with tempfile.TemporaryDirectory(dir=seed.parent) as directory:
                fixture = Path(directory) / "product"
                shutil.copytree(seed, fixture)
                count = 1
                for worlds in sorted(set(options.worlds)):
                    while count < worlds:
                        invoke(first, fixture, ["world", "create", "--name", f"Replica {count}",
                                                "--template", "default-khoros", "--yes"])
                        count += 1
                    invoke(first, fixture, ["world", "use", current])
                    catalog = json.loads((fixture / "worlds/index.json").read_bytes())
                    if len(catalog["worlds"]) != worlds or catalog["currentWorldID"] != current:
                        raise RuntimeError("fixture catalog does not match the requested selection")
                    if (fixture / selected_path).read_bytes() != expected:
                        raise RuntimeError("adding sibling worlds changed the selected journal")
                    for label, args in [
                        ("list", ["inventory", "list"]),
                        ("turn", ["shell", "agent", "--action", "move west" if turns % 2 else "move east"]),
                    ]:
                        measure(binaries, fixture, label, args, options.repeats, worlds, target, current)


if __name__ == "__main__":
    main()
