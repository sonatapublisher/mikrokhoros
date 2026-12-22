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

"""Verify a real alpha installation, an in-place upgrade and replay in disposable homes."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(cli, root, *args, lines=None, fails=False):
    env = {key: os.environ[key] for key in ("TMP", "TEMP", "TMPDIR", "WINDIR", "SYSTEMROOT")
           if key in os.environ}
    env.update(HOME=str(root), USERPROFILE=str(root), PATH=os.defpath, NO_COLOR="1",
               MIKROKHOROS_HOME=str(root / "product"))
    result = subprocess.run([str(cli), "--output", "json", *args], cwd=root,
                            env=env, input=lines or b"", capture_output=True, timeout=180)
    if fails:
        require(result.returncode == 1, f"expected a controlled failure from {args}")
        return json.loads(result.stderr)["error"]
    require(result.returncode == 0, f"{args} {result.stderr[:400]!r}")
    if lines is not None:
        return [json.loads(line) for line in result.stdout.splitlines()]
    return json.loads(result.stdout)


def preserved(old, new, path="product"):
    """Allow newly populated fields but keep every previous field and every list position."""
    if isinstance(old, dict):
        require(isinstance(new, dict), f"{path} lost record")
        for key, value in old.items():
            require(key in new, f"{path} lost {key}")
            preserved(value, new[key], f"{path}.{key}")
    elif isinstance(old, list):
        require(isinstance(new, list) and len(new) == len(old), f"{path} changed length")
        for index, item in enumerate(old):
            preserved(item, new[index], f"{path}[{index}]")
    else:
        require(new == old, f"{path} changed")


def hashes(home):
    return {path.relative_to(home): hashlib.sha256(path.read_bytes()).digest()
            for path in home.rglob("*") if path.is_file()}


def damaged(cli, home, mode):
    copy = home.parent / mode
    shutil.copytree(home, copy)
    product = copy / "product"
    inventory = product / "inventory.json"
    data = json.loads(inventory.read_bytes())
    entry = next(row for row in data["packages"]
                 if row["manifest"]["id"] == "org.mikrokhoros.athena")
    original = entry["contentHash"]
    source = product / "packages" / (original + ".json")
    if mode == "missing":
        source.unlink()
    elif mode == "modified":
        source.write_bytes(source.read_bytes() + b" ")
    else:
        # Try a byte-level re-encoding and a modified contract with a matching
        # self-computed hash. Neither can acquire trusted facility authority.
        if mode == "forged":
            entry["manifest"]["display_name"] = "Other"
        blob = json.dumps(entry["manifest"]).encode("utf-8")
        replacement = hashlib.sha256(blob).hexdigest()
        source.with_name(replacement + ".json").write_bytes(blob)
        inventory.write_text(json.dumps(data).replace(original, replacement), encoding="utf-8")
    before = hashes(product)
    run(cli, copy, "init", fails=True)
    require(hashes(product) == before, f"failed upgrade wrote data for {mode}")


def check(alpha, beta, home, active):
    home.mkdir()
    product = home / "product"
    old = lambda *args: run(alpha, home, *args)
    new = lambda *args, **kwargs: run(beta, home, *args, **kwargs)
    old("init")
    if active:
        for action in ("object (look)", "move east", "move south", "move east"):
            old("shell", "agent", "--action", action)
        old("world", "object", "action", "run", "Objective Board", "post",
            "--input", "title=Track the signal", "--input", "body=Record the route.")
        for mode in ("missing", "modified", "reencoded", "forged"):
            damaged(beta, home, mode)
    require(old("doctor")["status"] == "ok", "the alpha fixture failed health checks")
    world = next((product / "worlds").glob("?" * 32 + ".json"))
    history = json.loads(world.read_bytes())
    agents = json.loads((product / "agents.json").read_bytes())
    inventory = json.loads((product / "inventory.json").read_bytes())
    packages = hashes(product / "packages")
    require(history["schemaVersion"] == 7 and inventory["schemaVersion"] == 4,
            "expected an unmodified 0.1.0 alpha installation")
    before = hashes(product)
    for args in (("status",), ("world", "show")):
        error = new(*args, fails=True)
        require(error["code"] == "product.migration_required" and "khoros init" in str(error),
                "a read must explain how to upgrade")
        require(hashes(product) == before, "a read modified the alpha installation")

    new("init")
    require(new("doctor")["status"] == "ok", "upgrade failed health checks")
    new("status")
    new("world", "show")
    upgraded = new("world", "export")
    require(upgraded["schemaVersion"] == 9, "world did not migrate")
    preserved({k: v for k, v in history.items() if k != "schemaVersion"}, upgraded)
    preserved(agents, json.loads((product / "agents.json").read_bytes()), "agents")
    current = json.loads((product / "inventory.json").read_bytes())
    require(current["schemaVersion"] == 5, "Inventory did not migrate")
    retained = {o["id"]: o for o in current["objects"]}
    for record in inventory["objects"]:
        preserved(record, retained[record["id"]], "source")
    for file, digest in packages.items():
        require(hashes(product / "packages").get(file) == digest, "retained artifact changed")
    new("init")
    require(new("world", "export") == upgraded, "second init changed world history")
    require(json.loads((product / "inventory.json").read_bytes()) == current,
            "second init changed Inventory")

    count = len(history["operations"])
    rows = new("shell", "agent", "--batch-size", "128", "--expect-operations", str(count),
               lines=b"move north\nmove south\n" * 1000)
    require(rows and rows[-1]["committed"] == 2000 and all(r["rejected"] == 0 for r in rows),
            "unexpected committed or rejected turns")
    result = new("world", "export")
    require(result["operations"][:count] == history["operations"]
            and len(result["operations"]) == count + 2000, "lost or repeated operations")
    require(new("agent", "show", "agent")["agent"]["position"]
            == ("(2,1)@world" if active else "(0,0)@world"), "agent did not return")
    if active:
        goals = new("world", "object", "view", "show", "Objective Board", "objectives")
        require(len(goals) == 1 and goals[0]["title"] == "Track the signal", "lost objective")
    new("world", "create", "--name", "Later", "--template", "default-khoros", "--yes")
    require(new("doctor")["status"] == "ok", "second template failed health checks")
    require(new("--world", history["worldID"], "world", "export") == result, "replay drifted")
    print(f"{home.name} passed, {len(packages)} artifacts and {count} prior operations retained,"
          " 2,000 more committed and replayed", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("alpha", type=Path)
    parser.add_argument("beta", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="khoros-alpha-") as scratch:
        for scenario in ("bare", "active"):
            check(args.alpha.resolve(strict=True), args.beta.resolve(strict=True),
                  Path(scratch).resolve() / scenario, scenario == "active")
