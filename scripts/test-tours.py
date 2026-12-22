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

"""Run the documented commands against a disposable local product."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def check(binary: Path, home: Path) -> None:
    folder = home / "tour-files"
    folder.mkdir()
    note = folder / "welcome.txt"
    note.write_text("Hello from the host.\n", encoding="utf-8")
    environment = {
        "HOME": str(home),
        "USERPROFILE": str(home),
        "MIKROKHOROS_HOME": str(home / "data"),
        "PATH": os.defpath,
        "NO_COLOR": "1",
    }
    for key in ("SYSTEMROOT", "WINDIR", "TMP", "TEMP", "TMPDIR", "LOCALAPPDATA"):
        if key in os.environ:
            environment[key] = os.environ[key]

    # Run the README verbatim with the human output it shows. Read the
    # corresponding JSON export in another process, using a separate root.
    guide = (ROOT / "README.md").read_text(encoding="utf-8")
    section = guide.split("## Start a local world\n", 1)[1].split("\n## ", 1)[0]
    commands = [
        line for block in re.findall(r"```sh\n(.*?)```", section, re.S)
        for line in block.splitlines() if line.startswith("khoros ")
    ]
    example = dict(environment, MIKROKHOROS_HOME=str(home / "readme"))
    observations = []
    documents = {}
    for line in commands:
        words = shlex.split(line)[1:]
        result = subprocess.run(
            [str(binary), *words], cwd=home, env=example,
            stdin=subprocess.DEVNULL, capture_output=True, timeout=90, check=True,
        )
        text = result.stdout.decode("utf-8")
        if words[-1:] == ["object (look)"]:
            center = re.search(r'(?m)^\s+center: "([^"]+)"', text)
            names = re.findall(r'(?m)^\s+name: "([^"]+)"', text)
            if center is None or 'size: "5x5"' not in text:
                raise RuntimeError("the Eye did not return the expected field of view")
            observations.append((center[1], sorted(name for name in names if name not in ("agent", "Eye"))))
        if words[:2] == ["--output", "json"]:
            documents[" ".join(words[2:])] = json.loads(text)
    pair = ["Athena", "Objective Board fork"]
    four = sorted([*pair, "Library fork", "Marketplace fork"])
    if observations != [("(0,0)", [*four, "Warehouse fork"]), ("(-1,0)", four), ("(-1,-1)", pair)]:
        raise RuntimeError(f"the README observations changed: {observations!r}")
    world = documents["world export"]
    actions = [cmd for event in world["events"] if "actions" in event for cmd in event["actions"]["commands"]]
    if actions != ["object (look)", "move west", "object (look)", "move north", "object (look)"]:
        raise RuntimeError("the README actions did not survive replay in order")
    if (len(commands) != 10 or commands[0] != "khoros init" or commands[6] != "khoros doctor"
            or documents["status"]["world"] != world["worldID"]
            or documents["status"]["operations"] != len(world["operations"]) or len(world["operations"]) != 6
            or documents["version"]["schemas"]["world"] != world["schemaVersion"]):
        raise RuntimeError("the README commands, build or exported world disagree")
    print("README.md passed (10 commands, 5/4/2 facilities, replay verified)", flush=True)

    check_agora(binary, home, environment, guide)

    for page in sorted((ROOT / "docs/tours").glob("0[1-4]-*.md")):
        count = 0
        outputs = []
        for block in re.findall(r"```bash\n(.*?)```", page.read_text(encoding="utf-8"), re.S):
            for line in block.replace("\\\n", " ").splitlines():
                if line.startswith("export TOUR_LAMP_KEY="):
                    environment["TOUR_LAMP_KEY"] = "tour-only-value"
                if line.startswith("unset TOUR_LAMP_KEY"):
                    environment.pop("TOUR_LAMP_KEY", None)
                if not line.startswith("khoros "):
                    continue
                words = [
                    word.replace("$MIKROKHOROS_SOURCE", str(ROOT)).replace("$TOUR_FOLDER", str(folder))
                    for word in shlex.split(line)[1:]
                ]
                result = subprocess.run(
                    [str(binary), *words], cwd=home, env=environment,
                    stdin=subprocess.DEVNULL, capture_output=True, timeout=90,
                )
                text = result.stdout.decode("utf-8", "replace")
                if result.returncode:
                    raise RuntimeError(f"{page.name} {line}\n{result.stderr.decode('utf-8','replace')[:500]}")
                count += 1
                outputs.append(text)
        if not outputs:
            raise RuntimeError(f"no commands found in {page.name}")
        if page.name.startswith("01") and "Explore the workshop" not in outputs[-1]:
            raise RuntimeError("the board did not retain the objective")
        if page.name.startswith("03") and not any("Hello from mikrokhoros!" in row for row in outputs):
            raise RuntimeError("the pencil did not append to the printed page")
        if page.name.startswith("04") and note.read_text(encoding="utf-8").count("Written from the world.") != 1:
            raise RuntimeError("the projected file did not record exactly one edit")
        print(f"{page.name} passed ({count} commands)", flush=True)


def check_agora(binary: Path, home: Path, environment: dict[str, str], guide: str) -> None:
    section = guide.split("## Build your own town\n", 1)[1].split("\n## ", 1)[0]
    commands = [
        shlex.split(line)[1:] for block in re.findall(r"```sh\n(.*?)```", section, re.S)
        for line in block.splitlines() if line.startswith("khoros ")
    ]
    if len(commands) != 19 or commands.pop() != ["web", "--available-port"]:
        raise RuntimeError("unexpected README town commands")

    for x, sheets in ((-2, 1), (2, 3)):
        env = dict(environment, MIKROKHOROS_HOME=str(home / f"agora-{sheets}"))

        def run(*args: str) -> str:
            return subprocess.run(
                [str(binary), *args], cwd=home, env=env, stdin=subprocess.DEVNULL,
                capture_output=True, timeout=90, check=True,
            ).stdout.decode("utf-8")

        for args in commands:
            # Only substitute the two independent settings suggested by the tour.
            changes = {
                "-2,-1": f"{x},-1", "-2,-2": f"{x},-2",
                "target-stock=1": f"target-stock={sheets}", "total-cap=1": f"total-cap={sheets}",
            }
            output = run(*(changes.get(arg, arg) for arg in args))
            if args[-1] == "object (look)" and 'center: "(0,2)"' not in output:
                raise RuntimeError("Mira missed the market")
        world = json.loads(run("--output", "json", "world", "show"))["world"]
        positions = {a["name"]: a["position"] for a in world["agents"]}
        objects = {o["name"]: o["position"] for o in world["objects"]}
        if positions != {"Mira": "(-2,2)@world", "Theo": "(-1,1)@world", "Sol": "(0,-1)@world"}:
            raise RuntimeError("the town did not preserve its residents and their positions")
        if objects.get("Printer fork") != f"({x},-1)" or objects.get("Paper fork") != f"({x},-2)":
            raise RuntimeError("printer or paper misplaced")
        stock = json.loads(run("--output", "json", "world", "object", "view", "show",
                               "Marketplace fork", "stock"))
        if stock["saleable_count"] != sheets:
            raise RuntimeError("Mira's walk changed the stock")
    print("README.md Agora passed (18 commands in each of two towns, player turn verified)", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="khoros-tours-") as scratch:
        check(args.binary.resolve(strict=True), Path(scratch).resolve())
