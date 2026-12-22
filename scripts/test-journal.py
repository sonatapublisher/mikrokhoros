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

"""Offline checks for durable turn groups, interrupted writers and slow readers.

The optional --interrupt run kills a disposable POSIX writer on both sides
of the commit decision, including a commit whose receipt cannot be delivered.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import queue
import signal
import subprocess
import tempfile
import threading
import time


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def read_one(read):
    result = queue.Queue(maxsize=1)
    threading.Thread(target=lambda: result.put(read()), daemon=True).start()
    try:
        value = result.get(timeout=20)
    except queue.Empty as exc:
        raise RuntimeError("no output while the input pipe was still open") from exc
    require(value, "unexpected EOF from experiment")
    return value


@contextmanager
def blocked_output():
    """Hold back every receipt without relying on a scheduler race."""
    read_fd, write_fd = os.pipe()
    with os.fdopen(read_fd, "rb", buffering=0) as reader:
        with os.fdopen(write_fd, "wb", buffering=0) as writer:
            os.set_blocking(write_fd, False)
            filled = 0
            for size in (8192, 1024, 64, 1):
                try:
                    while True:
                        filled += os.write(write_fd, b"x" * size)
                except BlockingIOError:
                    pass
            os.set_blocking(write_fd, True)
            yield writer
        require(reader.read() == b"x" * filled, "unexpected receipt in a blocked output pipe")


def test(cli: Path, home: Path, interrupt: bool):
    root = home / "data"
    env = {"HOME": str(home), "MIKROKHOROS_HOME": str(root), "PATH": os.defpath, "NO_COLOR": "1"}
    if os.name == "nt":
        env.update(SystemRoot=os.environ["SystemRoot"], USERPROFILE=str(home))

    def command(*args):
        return [str(cli), "--output", "json", *args]

    def check(*args, data=b"", success=True):
        process = subprocess.run(
            command(*args), input=data, capture_output=True, env=env, cwd=home, timeout=30,
        )
        require((process.returncode == 0) == success, f"{args[:2]} failed: {process.stderr[:240]!r}")
        return json.loads(process.stdout) if success else process

    @contextmanager
    def open_command(*args, stdout=subprocess.PIPE):
        with subprocess.Popen(
            command(*args), env=env, cwd=home, stdin=subprocess.PIPE,
            stdout=stdout, stderr=subprocess.PIPE,
        ) as process:
            try:
                yield process
            finally:
                if process.poll() is None:
                    process.kill()
                process.wait(timeout=10)

    def submit(process):
        process.stdin.write(block)
        process.stdin.flush()
        return json.loads(read_one(process.stdout.readline))

    check("init")
    before = check("status")
    initial = before["operations"]
    head = Path(before["world_file"])
    shell = ("shell", "agent")
    batch = (*shell, "--batch-size", "512", "--expect-operations")
    block = b"move east\n" * 512
    with open_command(*batch, str(initial)) as process:
        saved = submit(process)
        require(saved["committed"] == 512 and saved["operations"] == initial + 512, "first receipt")
        process.stdin.write(block[:1000])
        process.stdin.flush()
        require(check("status")["operations"] == saved["operations"], "waiting writer kept the lock")
        # Kill the process without EOF so the partial group cannot be committed.
    require(check("status")["operations"] == saved["operations"], "partial group survived a kill")
    stale = check(*batch, str(initial), data=block, success=False)
    require(b"experiment.cursor_mismatch" in stale.stderr and not stale.stdout, "stale resume accepted")
    with open_command(*batch, str(saved["operations"])) as process:
        receipt = submit(process)
        check(*shell, "--action", "move west")
        output, error = process.communicate(block, timeout=30)
        require(process.returncode != 0 and not output and b"experiment.state_changed" in error,
                "the experiment silently merged another writer's turn")
    cursor = check("status")["operations"]
    require(cursor == receipt["operations"] + 1, "incorrect turn count after interleaving")
    for invalid in (b"\xff\n", b" \r\n", b"x" * 65537, b"move east\xe2\x80\xa8move west\n"):
        failure = check(*batch, str(cursor), data=b"move east\n" + invalid, success=False)
        require(not failure.stdout and check("status")["operations"] == cursor,
                "a malformed line published an incomplete group")
    check(*shell, "--action", "move north", "--batch-size", "1", success=False, data=block)
    short = check(*batch, str(cursor), data=b"move east\r\nmove sideways\r\nmove west")
    require(short["committed"] == 3 and short["rejected"] == 1, "last unterminated line was lost")

    # The export is larger than a pipe buffer. Stop reading while another writer
    # commits. Draining it must yield the exact state selected before the write.
    with open_command("world", "export") as reader:
        first = read_one(lambda: os.read(reader.stdout.fileno(), 1))
        check(*shell, "--action", "move south")
        rest, error = reader.communicate(timeout=30)
        require(reader.returncode == 0 and not error, "interrupted export")
        snapshot = json.loads(first + rest)
        require(len(snapshot["operations"]) == short["operations"]
                and len(snapshot["events"]) == short["events"], "mixed two snapshots in one export")
    require(check("status")["operations"] == short["operations"] + 1, "concurrent append was lost")
    require(check("doctor")["status"] == "ok", "integrity check failed")
    if interrupt:
        def state():
            directory = head.with_suffix(".journal")
            return head.read_bytes(), {
                path.name: hashlib.sha256(path.read_bytes()).digest() for path in directory.glob("*.json")
            }

        for _ in range(10):
            cursor = check("status")["operations"]
            with open_command(*batch, str(cursor)) as process:
                receipt = submit(process)
                prior = state()
                inode = head.stat().st_ino
                process.stdin.write(block)
                process.stdin.flush()
                deadline = time.monotonic() + 15
                while time.monotonic() < deadline and head.stat().st_ino == inode:
                    pass
                os.kill(process.pid, signal.SIGSTOP)
                os.waitpid(process.pid, os.WUNTRACED)
                require(head.read_bytes() != prior[0], "writer never published the head")
                manifests = list((root / "transactions").glob("*/manifest.json"))
                prepared = bool(manifests and json.loads(manifests[0].read_bytes())["state"] == "prepared")
            visible = check("status")["operations"]
            require(visible == receipt["operations"] + (0 if prepared else 512), "wrong recovery decision")
            require(check("doctor")["status"] == "ok", "recovery left an invalid state")
            if prepared:
                require(state() == prior, "recovery did not restore the exact committed prefix")
                break
        else:
            raise RuntimeError("missed the prepared window in all attempts")
        resumed = check(*batch, str(visible), data=b"move north\n" * 17)
        require(resumed["operations"] == visible + 17 and check("doctor")["status"] == "ok",
                "resume after interrupted publication failed")
        print("Interrupted publication restored the exact prior head and pages")

        cursor = resumed["operations"]
        inode = head.stat().st_ino
        with blocked_output() as output:
            with open_command(*batch, str(cursor), stdout=output) as process:
                process.stdin.write(block)
                process.stdin.flush()
                deadline = time.monotonic() + 15
                while head.stat().st_ino == inode and time.monotonic() < deadline:
                    time.sleep(0.01)
                # This independent reader waits for the product lock. Seeing
                # the new count proves the decision is durable before the kill.
                require(check("status")["operations"] == cursor + 512,
                        "the writer did not commit while its output was blocked")
                require(process.poll() is None, "writer exited before interruption")
        require(check("status")["operations"] == cursor + 512, "lost the unacknowledged group")
        repeat = check(*batch, str(cursor), data=block, success=False)
        require(b"experiment.cursor_mismatch" in repeat.stderr and not repeat.stdout,
                "an old cursor allowed the unacknowledged group to run twice")
        resumed = check(*batch, str(cursor + 512), data=b"move west\n")
        require(resumed["operations"] == cursor + 513 and check("doctor")["status"] == "ok",
                "resume after a lost receipt failed")
        print("A committed group survived a lost receipt and the stale cursor was rejected")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--interrupt", action="store_true")
    options = parser.parse_args()
    if options.interrupt and (os.name != "posix" or not hasattr(os, "WUNTRACED")):
        parser.error("--interrupt requires a POSIX host with process stop support")
    with tempfile.TemporaryDirectory(prefix="khoros-journal-test-") as directory:
        test(options.executable.resolve(strict=True), Path(directory).resolve(), options.interrupt)
    print("CLI journal recovery and streaming tests passed")


if __name__ == "__main__":
    main()
