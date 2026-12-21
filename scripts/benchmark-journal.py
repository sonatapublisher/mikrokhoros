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

"""Exercise the installed world journal with disposable, offline CLI experiments.

For example, run scripts/benchmark-journal.py .build/release/khoros --turns 300000
--verify-export. Measurements include CLI startup and exclude fixture generation.
No environment credentials, user data, providers or user-installed packages are used.
"""

from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


# One cycle returns to the origin. The ninth command of each ten is rejected.
CYCLE = (
    "move north 5", "move west 3", "holding select 2", "move south",
    "move east 2", "holding select 1", "move south 4", "move east",
    "move sideways", "holding select 3",
)
DELTAS = ((0, -5), (-3, 0), (0, 0), (0, 1), (2, 0), (0, 0), (0, 4), (1, 0), (0, 0), (0, 0))


# The mixed cycle moves an Eye into a cell and back, inspects it, enters
# a backpack, handles the Wallet within its owner's custody and returns.
# Paired moves vary deterministically in direction and distance.
OBJECTS = (
    "move south 1000", "drop", "pickup", "inspect held", "backpack open",
    "holding select 2", "move east 4", "pickup", "drop", "backpack close",
    "holding select 1", "move north 1000", "move sideways", "holding select 1",
)
PAIRS = (("east", "west"), ("south", "north"), ("northwest", "southeast"), ("southwest", "northeast"))


# Leave the Eye in the backpack and bring out the private Scratchpad.
# Every following pair overwrites it with a unique value and reads it back.
SCRATCHPAD = ("backpack open", "drop", "move east", "pickup", "backpack close")


def note(index: int) -> str:
    return f"experiment sample {(index - len(SCRATCHPAD)) // 2 + 1}"


def command(index: int, workload: str) -> str:
    if workload == "movement":
        return CYCLE[index % len(CYCLE)]
    if workload == "scratchpad":
        if index < len(SCRATCHPAD):
            return SCRATCHPAD[index]
        return f'object (write ("{note(index)}"))' if (index - len(SCRATCHPAD)) % 2 == 0 else "object (read)"
    offset = index % 100
    if offset < len(OBJECTS):
        return OBJECTS[offset]
    pair = index // 2
    direction = PAIRS[pair % len(PAIRS)][index % 2]
    return f"move {direction} {1 + (pair * 48271) % 1000003}"


def rejected(count: int, workload: str) -> int:
    if workload == "scratchpad":
        return 0
    return (count + 1) // 10 if workload == "movement" else (count + 87) // 100


def require(condition: bool, reason: str) -> None:
    if not condition:
        raise RuntimeError(reason)


def fields(stream):
    """Decode a schema-9 export one event or operation at a time with the standard library."""
    decoder = json.JSONDecoder()
    text = ""
    cursor = 0

    def fill():
        nonlocal text, cursor
        chunk = stream.read(128 * 1024)
        text = text[cursor:] + chunk
        cursor = 0
        return bool(chunk)

    def peek():
        nonlocal cursor
        while True:
            if cursor == len(text) and not fill():
                return None
            if text[cursor] not in " \n\r\t":
                return text[cursor]
            cursor += 1

    def take(char):
        nonlocal cursor
        require(peek() == char, f"expected {char!r} in export")
        cursor += 1

    def value():
        nonlocal cursor
        require(peek() is not None, "unexpected end of export")
        while True:
            try:
                item, end = decoder.raw_decode(text, cursor)
            except json.JSONDecodeError:
                if not fill():
                    raise
                continue
            if end == len(text) and fill():
                continue
            cursor = end
            return item

    take("{")
    seen = set()
    while peek() != "}":
        if seen:
            take(",")
        key = value()
        require(isinstance(key, str) and key not in seen, "duplicate export field")
        seen.add(key)
        take(":")
        if key in ("events", "operations"):
            take("[")
            first = True
            while peek() != "]":
                if not first:
                    take(",")
                yield key, value()
                first = False
            take("]")
        else:
            yield key, value()
    take("}")
    require(peek() is None, "trailing content after export")


def verify_export(stream, base: dict, agent: str, turns: int, extra: tuple[str, ...] = (),
                  workload: str = "movement") -> dict:
    """Compare all operation bodies, identities, command order and the entropy tape."""
    events = operations = rows = 0
    pending = None
    identities = set()
    invocations = set()
    event_digest, index_digest = hashlib.sha256(), hashlib.sha256()
    encoder = json.JSONEncoder(sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    world = schema = None
    for key, item in fields(stream):
        if key == "worldID":
            world = item
        elif key == "schemaVersion":
            schema = item
        elif key == "operations":
            index_digest.update(encoder.encode(item).encode())
            operations += 1
        elif key == "events":
            events += 1
            if "operationEnvelope" in item:
                event_digest.update(encoder.encode(item["operationEnvelope"]["_0"]).encode())
            if events <= base["events"]:
                continue
            require(rows < turns + len(extra), "unexpected extra event")
            expected = command(rows, workload) if rows < turns else extra[rows - turns]
            success = expected != "move sideways"
            if "actions" in item:
                action = item["actions"]
                tape = action["generatedIDs"]
                if expected.startswith("object "):
                    require(len(tape) == 2 and tape[0] != tape[1] and len(tape[1]) == 32
                            and tape[1] not in invocations and tape[1] not in identities,
                            f"missing or repeated invocation at {rows + 1}")
                    invocations.add(tape[1])
                else:
                    require(len(tape) == 1, f"unexpected entropy at {rows + 1}")
                require(pending is None and success and action["commands"] == [expected]
                        and action["agentID"] == agent and action["actionIndexes"] == [0]
                        and tape[0] == action["operationID"]
                        and not action["generatedDates"], f"action mismatch at {rows + 1}")
                pending = action["operationID"]
                continue
            operation = item["operationEnvelope"]["_0"]
            identity = operation["operationID"]
            require(identity not in identities and identity not in invocations
                    and (identity if success else None) == pending,
                    f"duplicate or missing action identity at {rows + 1}")
            identities.add(identity)
            pending = None
            activity, = operation["activity"]
            require(operation["worldID"] == base["world"] and operation["actor"] == "agent"
                    and operation["actionIndex"] == 0 and activity["agentID"] == agent
                    and activity["id"] == f"{identity}-activity-1"
                    and activity["success"] is success and activity["timestamp"] == operation["timestamp"]
                    and activity["operation"] == (expected.split()[0] if success else "action")
                    and activity.get("code") == (None if success else "move.direction_unknown"),
                    f"outcome mismatch at {rows + 1}")
            datetime.fromisoformat(activity["timestamp"].replace("Z", "+00:00"))
            rows += 1
    require(world == base["world"] and schema == 9 and pending is None, "invalid export boundary")
    require(rows == turns + len(extra) and operations == base["operations"] + rows,
            "unexpected number of turns or operations")
    require(events == base["events"] + 2 * rows - rejected(turns, workload), "event count mismatch")
    require(event_digest.digest() == index_digest.digest(), "operation index differs from journal")
    return {"events": events, "operations": operations, "verified_turns": rows,
            "verified_invocations": len(invocations),
            "index_sha256": index_digest.hexdigest()}


def run(cli, directory, args, source=subprocess.DEVNULL, destination=None):
    env = {"HOME": str(directory), "MIKROKHOROS_HOME": str(directory / "data"),
           "PATH": os.defpath, "NO_COLOR": "1"}
    if os.name == "nt":
        env.update(SystemRoot=os.environ["SystemRoot"], USERPROFILE=str(directory))
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as error:
        started = time.perf_counter()
        with subprocess.Popen(
            [str(cli), "--output", "json", *args], cwd=directory, env=env, stdin=source,
            stdout=output if destination is None else destination, stderr=error,
        ) as process:
            peak = None
            if hasattr(os, "wait4"):
                _, status, usage = os.wait4(process.pid, 0)
                process.returncode = os.waitstatus_to_exitcode(status)
                peak = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
            else:
                process.wait()
            elapsed = time.perf_counter() - started
        error.seek(0)
        require(process.returncode == 0, f"{args[:2]} failed: {error.read(512)!r}")
        output.seek(0)
        return output.read(), {"seconds": round(elapsed, 4), "peak_rss_bytes": peak}


def measure(cli, directory, turns, batch_size, check_export, profile):
    run(cli, directory, ["init"])
    base = json.loads(run(cli, directory, ["status"])[0])
    progress = {}
    with tempfile.TemporaryFile() as script, tempfile.TemporaryFile(mode="w+", encoding="utf-8") as receipts:
        for index in range(turns):
            script.write((command(index, profile) + "\n").encode())
        script.seek(0)
        _, workload = run(cli, directory, [
            "shell", "agent", "--batch-size", str(batch_size), "--expect-operations",
            str(base["operations"]),
        ], script, receipts)
        receipts.seek(0)
        groups = 0
        for row in receipts:
            progress = json.loads(row)
            groups += 1
            accepted = min(groups * batch_size, turns)
            require(progress["committed"] == accepted and progress["worldID"] == base["world"]
                    and progress["rejected"] == rejected(accepted, profile)
                    and progress["operations"] == base["operations"] + accepted
                    and progress["events"] == base["events"] + 2 * accepted - progress["rejected"],
                    f"incorrect progress at group {groups}")
    require(groups == (turns + batch_size - 1) // batch_size, "missing commit acknowledgements")
    raw, reopen = run(cli, directory, ["world", "show"])
    world = json.loads(raw)["world"]
    x = sum(x for x, _ in DELTAS[:turns % len(CYCLE)]) if profile == "movement" else 0
    y = sum(y for _, y in DELTAS[:turns % len(CYCLE)]) if profile == "movement" else 0
    require(world["id"] == base["world"] and world["operations"] == progress["operations"]
            and world["events"] == progress["events"] and world["agents"][0]["id"] == progress["agentID"]
            and world["agents"][0]["occupied_holdings"] == 1
            and world["agents"][0]["position"] == f"({x},{y})@world", "reopened state differs")
    raw, doctor = run(cli, directory, ["doctor"])
    require(json.loads(raw)["status"] == "ok", "doctor did not approve the experiment")
    head = Path(base["world_file"])
    files = [head, *head.with_suffix(".journal").glob("*.json")]
    sizes = [p.stat().st_size for p in files]
    result = {
        "scenario": profile, "turns": turns, "batch_size": batch_size, "groups": groups, "rejected": progress["rejected"],
        "events": progress["events"], "operations": progress["operations"], "workload": workload,
        "reopen": reopen, "doctor": doctor, "world_bytes": sum(sizes), "head_bytes": sizes[0],
        "largest_file_bytes": max(sizes), "pages": len(files) - 1,
    }
    if check_export:
        with tempfile.TemporaryFile(mode="w+", encoding="utf-8") as export:
            _, metrics = run(cli, directory, ["world", "export"], destination=export)
            metrics["bytes"] = export.tell()
            export.seek(0)
            metrics.update(verify_export(export, base, progress["agentID"], turns, workload=profile))
            result["export"] = metrics
    action = "object (read)" if profile == "scratchpad" else "move east"
    output, result["append_after_reopen"] = run(cli, directory, ["shell", "agent", "--action", action])
    if profile == "scratchpad":
        value = json.loads(output)["events"][0]
        require(value["status"] == "success" and value["output"] == note(turns - 1),
                "reopened Scratchpad lost the last write")
        result["reopened_value"] = value["output"]
    after = json.loads(run(cli, directory, ["status"])[0])
    require(after["operations"] == progress["operations"] + 1
            and after["events"] == progress["events"] + 2, "new turn was not durable")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--turns", type=int, default=300_000)
    parser.add_argument("--batch-size", type=int, default=512)
    parser.add_argument("--verify-export", action="store_true")
    parser.add_argument("--scenario", choices=("movement", "mixed", "scratchpad"), default="movement")
    options = parser.parse_args()
    cli = options.executable.resolve(strict=True)
    if options.turns <= 0 or not 1 <= options.batch_size <= 512 or not cli.is_file():
        parser.error("expected a CLI executable, a positive turn count and batch size 1...512")
    if options.scenario == "scratchpad" and options.turns <= len(SCRATCHPAD):
        parser.error("the scratchpad scenario needs at least one write after setup")
    if options.scenario == "mixed" and options.turns % 100:
        parser.error("the mixed scenario requires whole 100-turn cycles")
    with tempfile.TemporaryDirectory(prefix="khoros-journal-") as temp:
        result = measure(
            cli, Path(temp).resolve(), options.turns, options.batch_size, options.verify_export,
            options.scenario,
        )
        print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
