# Long experiments

A command file can drive hundreds of thousands of independent agent turns in
one local process. The world remains available to other clients between
commits. An interrupted run can continue from the durable prefix.

## Start an isolated run

Use an empty product root reserved for this experiment. Keep the input,
configuration and initial world identity with the results. The following
POSIX example uses the built-in agent and makes no provider calls.

```sh
umask 077
run=$(mktemp -d)
export MIKROKHOROS_HOME="$run/product"
khoros --output json version > "$run/version.json"
khoros init
khoros --output json status > "$run/start.json"
python3 -c 'print("move east\nmove west\n" * 150000, end="")' > "$run/turns.txt"
start=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["operations"])' "$run/start.json")
khoros shell agent --batch-size 512 --expect-operations "$start" \
  < "$run/turns.txt" > "$run/progress.ndjson"
khoros --output json status > "$run/end.json"
khoros doctor
```

Archive builds can include a revision in `version.json`. If it says
`unrecorded`, save the source commit and any local changes separately.

Keep the directory named by `$run`. Temporary locations may be purged by
the system, so use a dedicated persistent directory for real studies.
On Windows, set `MIKROKHOROS_HOME` to a private directory and pass the input
file as standard input to the executable. The
[benchmark runner](../scripts/benchmark-journal.py) shows the same protocol
using Python's `subprocess` library.

### Interpret the results

One nonblank UTF-8 line submits one turn. The reader accepts LF, CRLF and a
final line without a newline. A group contains 1 to 512 lines. A clean EOF
commits any remaining complete input. Invalid UTF-8, blank lines, extra line
separators, a line above 64 KiB or a group above 8 MiB abort the pending group.
The ordinary action, object and permission limits still apply.

The CLI emits one JSON object per committed group, including when the default
presentation is human or YAML. For each receipt, `worldID` and `agentID`
identify the selection. Interpret the four counters as follows.

| Field | Meaning |
| --- | --- |
| `committed` | Input lines committed since this invocation started, including rejections |
| `rejected` | Committed lines that returned an in-world action error in this invocation |
| `operations` | Absolute number of operation envelopes in the world, including initialization and earlier clients |
| `events` | Absolute number of world events, including structural events, actions, receipts and envelopes |

A rejected turn counts as a measured outcome. Rejected command text is
not retained in an ordinary error envelope. Keep the input file if the
text matters to your analysis. The batch reader runs the normal interpreter
and prepares live observations, omitting per-turn display output. It does
not request a model response. Use the interactive shell for step-by-step
feedback. Repeated `--action` options in one invocation continue to mean
multiple actions in a single turn. They cannot accompany `--batch-size`.

## Continue after interruption

First run `khoros doctor` and inspect `khoros --output json status`. Opening
the product recovers a prepared transaction or verifies a committed one.
A receipt proves the group committed. A missing receipt is inconclusive
because a process can die after commit and before writing to stdout.

For the isolated movement example above, **each line creates exactly one
operation**. With the same input, unchanged root and no other writers, the
difference from the initial operation count identifies the committed input
prefix. The following restart also handles a run that already finished.

```sh
khoros doctor
khoros --output json status > "$run/current.json"
python3 - "$run" <<'PY'
import json
import pathlib
import shutil
import subprocess
import sys

directory = pathlib.Path(sys.argv[1])
start = json.loads((directory / "start.json").read_bytes())
current = json.loads((directory / "current.json").read_bytes())
done = current["operations"] - start["operations"]
if current["world"] != start["world"] or not 0 <= done <= 300000:
    raise SystemExit("World or progress does not match this experiment")
if current["events"] - start["events"] != 2 * done:
    raise SystemExit("The recorded events differ from the movement workload")
with (directory / "turns.txt").open("rb") as source:
    for line_number in range(done):
        if not source.readline():
            raise SystemExit("The original input is incomplete")
    with (directory / "remaining.txt").open("wb") as pending:
        shutil.copyfileobj(source, pending)
with (directory / "remaining.txt").open("rb") as pending, \
        (directory / "resume.ndjson").open("wb") as progress:
    subprocess.run(
        ["khoros", "shell", "agent", "--batch-size", "512",
         "--expect-operations", str(current["operations"])],
        stdin=pending, stdout=progress, check=True,
    )
PY
khoros doctor
```

`--expect-operations` guards the initial count. It does not authenticate the
input sequence or identify another writer with the same count. During the
run, a change to the selected world or shared prerequisites stops the next
group. If the root was modified independently or the workload can emit
multiple operations per line, reconcile the exported history against the
original input before deciding what to resubmit.

For experiments with external effects, choose a small group or one turn per
commit and keep an independent record of those effects. Rolling back the
product cannot undo a previously completed external write. A smaller batch
reduces the amount of pending work at the cost of more commits.

## Inspect, export and back up

`status` and `world show` report the complete counts. They do not expand a
million operations to print a count. `doctor` loads and verifies the world.
For a private, portable data file use the local CLI.

```sh
khoros --output json world export > "$run/world.json"
```

Check the process exit status before consuming the output. A closed pipe or
full output volume can leave an incomplete export. The browser retains its
bounded transfer limit. The CLI streams a validated snapshot after releasing
the product lock. A later write cannot change a partially delivered export.
The schema-9 export includes events, the ordered operation index, signed
credit history, object state and private histories. Protect it as private
research data. Store credentials and the treasury signing key stay outside
the export.

For recovery of an installed product, stop writers and copy the **whole
product root**, including companion `.journal` directories, retained
implementations, Inventory and protected credentials. A world export alone
cannot restore those dependencies. Preserve a pre-upgrade backup before
opening long runs with this build. Older executables cannot read segmented
worlds. Keep the export outside the product root.

## How the journal works

A short world uses one ordinary JSON document. On a qualifying write the
runtime creates immutable, content-addressed JSON pages and atomically
replaces the original file with a version-1 head. The head holds the page
order, logical counts, current scalar fields and a short recent tail.
A product transaction protects that head together with the other affected
documents. A replacement that fails before publication leaves the last
committed head in use. A page list can be reused unchanged across many
writes. Report retention can require resealing old pages.

On cold open the reader checks the complete chain, then replays the original
chronology through the action interpreter. A compact command retains its
own identity, time, arguments, optional invocation identity, broadcast flag
and outcome. Repeated commands share a pattern only if the command bytes
match. Canonically equivalent Unicode spellings can produce different
private object bytes and remain distinct. All richer records keep their
full encoding. Signed custody and credit history are verified. Counts and
a recent-activity ring are derived views. Replay never trusts a cached
position or an independently editable balance.

A running experiment reuses its already reconstructed graph. It checks
the product revision and active package data under the lock between
groups. File metadata detects a change to previously verified pages by
cooperating writers. The next cold open verifies their content digests.
See [the security boundary](security.md#persistence-and-diagnostics) and
[the storage contract](design.md#3-installed-product-state).

### Design choices

- The event history remains authoritative. The
  [Azure event sourcing guidance](https://learn.microsoft.com/en-us/azure/architecture/patterns/event-sourcing)
  describes snapshots as accelerators for replay. Here a cold start still
  verifies and executes the history. Reusing a validated live graph gives
  fast grouped appends without accepting a second authority for signed
  custody, permissions or balances.
- The [RocksDB MANIFEST design](https://github.com/facebook/rocksdb/wiki/MANIFEST)
  separates the current file set from the individual data files. The journal
  uses a smaller variant in which one protected head publishes an ordered
  list of immutable pages. [SQLite WAL](https://sqlite.org/wal.html) provides
  a useful model for reader boundaries, and its
  [file format](https://www.sqlite.org/fileformat.html) illustrates validation
  of ordered frames. Adding a database solely for world pages would still
  require coordination with the existing cross-file product transaction.
  The implementation reuses SwiftPM dependencies and the existing writer.
- [Flink's recovery model](https://nightlies.apache.org/flink/flink-docs-stable/docs/learn-flink/fault_tolerance/)
  ties a durable state to a source position. Here the producer owns the
  immutable input and uses receipts plus a verified world count. There is
  no transactional acknowledgement shared with an arbitrary stdin producer.
- [SQLite's atomic commit discussion](https://www.sqlite.org/atomiccommit.html)
  and [Pillai et al., OSDI 2014](https://www.usenix.org/conference/osdi14/technical-sessions/presentation/pillai)
  explain why storage assumptions matter. The interruption exercise kills
  a real process at publication. It does not simulate failing media, torn
  hardware writes or a power cut.

## Capacity and costs

| Boundary | Value |
| --- | ---: |
| Normal switch to pages | 1,024 logical events |
| Earliest switch when an ordinary file exceeds its budget | 64 logical events |
| Maximum logical events per page | 1,024 |
| Maximum number of immutable pages | 16,384 |
| Maximum total bytes of referenced pages | 512 MiB |
| File size limit for the head, each page or an ordinary world | `maximumWorldBytes`, 64 MiB by default |
| Maximum logical events | 4,000,000 |
| Maximum events outside compact runs | 1,000,000 |
| Visible recent activities | 10,000 |

These limits apply together. They do not specify a guaranteed turn count.
Long messages, retained reports, object state, financial operations, large
commands and external receipts can reach a limit earlier than simple moves.
The page list and identity indexes grow with the history. Each group checks
the page metadata and updates the head. A fresh CLI process still pays for
full replay. JSON export repeats the logical indexes and can be much larger
than the installed journal. Budget separately for backups, transaction
files, exports, the original inputs and any other product state.

A writer that reaches an aggregate limit reports `world.journal_limit`.
The diagnostic gives `limit`, `requested` and `maximum`. It distinguishes
the total event count (`events`), events outside compact runs
(`residentEvents`), pages (`pages`) and referenced bytes (`pageBytes`).
The previous commit stays readable. Check `status` and `doctor`, preserve
the input offset and export the history. A separate world can start a new
experiment. Raising the per-file budget does not lift the aggregate limits.

## Measurements

Use a release executable. Each invocation below creates and removes its
own temporary product. The optional interruption probe requires POSIX
process control. It kills a writer before the transaction commits, then
blocks the next writer's output and kills it after a separate reader sees
the committed group. It also tests that reusing the old operation count
fails. The standard CLI lifecycle checks run without that option.

```sh
make release
python3 scripts/test-journal.py .build/release/khoros --interrupt
python3 scripts/benchmark-journal.py .build/release/khoros --scenario mixed --turns 1000000 --verify-export
python3 scripts/benchmark-journal.py .build/release/khoros --scenario scratchpad --turns 300000 --verify-export
python3 scripts/benchmark-journal.py .build/release/khoros --scenario movement --turns 300000 --verify-export
```

The [runner](../scripts/benchmark-journal.py) checks every progress receipt,
opens the world in a new process, validates the resulting state, runs
`doctor` and appends another durable turn. With `--verify-export` it also
parses every exported event and operation, checks commands, identity tapes,
timestamps, outcomes and ordering, then compares the ordered envelope
contents with the operation index. The timer excludes input generation
and the separate Python verifier.

- **Mixed** cycles through varied movements, holding changes, inspection,
  dropping and retrieving the Eye, opening the backpack and moving the
  Wallet within a single bearer's custody. One command per 100 is rejected.
- **Scratchpad** retrieves the private Scratchpad, then alternates unique
  writes and reads. The final check reads the last stored text in a new
  process.
- **Movement** follows a ten-command loop with one rejection per cycle.

### Reference runs

These are individual local measurements on an Apple M3 Pro with macOS 27.0
and Swift 6.4, using a release build and groups of 512 turns. Each row
starts with a fresh default world. Times include launching the CLI. An
independent process opened the world for each subsequent command. Reopen
means `world show`, including validation and replay. The operating system
may still have cached the files. Disk totals include the head and all
referenced world pages. RSS is the peak resident memory of the writer.
The last column is the time to emit a complete JSON export to a local file.

| Scenario | Turns | Events | Rejected | Write | Reopen | Doctor | Disk | Peak RSS | Export |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Mixed, beta.1 | 1,000,000 | 1,990,004 | 10,000 | 174.40 s | 12.64 s | 14.25 s | 125.78 MiB | 320.41 MiB | 44.06 s |
| Mixed, earlier run | 1,000,000 | 1,990,004 | 10,000 | 150.11 s | 10.55 s | 10.48 s | 125.78 MiB | 303.00 MiB | 41.38 s |
| Scratchpad | 300,000 | 600,004 | 0 | 58.86 s | 17.23 s | 18.99 s | 41.16 MiB | 137.77 MiB | 30.86 s |
| Movement | 300,000 | 570,004 | 30,000 | 31.98 s | 1.15 s | 1.14 s | 14.43 MiB | 111.41 MiB | 10.71 s |

Each mixed run produced 1,954 commit receipts, 1,953 sealed pages and a
235,120-byte head. The verifier read 1,227,324,703 exported bytes and
matched 1,000,001 operations, including initialization. The Scratchpad
run verified 299,995 distinct invocation records and recovered
`experiment sample 149998` after reopening. A fresh append and a new
status check succeeded in all three runs.

Other verification jobs, including a Linux VM, were active during part of
these runs. For context, a separate run before the final identity checks
recorded 121.35 s to write and 9.34 s to reopen the same million-turn
workload. The writer peaked at 414.05 MiB in that run. Timing and resident
memory depend on machine load. Allow headroom for both the writer and a
fresh reader. The latter peaked at 318.67 MiB in the beta.1 run and
349.88 MiB in the earlier mixed run.

The installed Linux executable also processed a separate 300,000-turn
mixed experiment inside a 4-vCPU, 5 GiB virtual machine. It wrote 597,004
events in 28.92 s, reopened in 4.79 s and passed full export verification.
The head and 586 pages used 37.75 MiB. Smaller-group probes on macOS
covered 2,053 individual commits and a 5,129-turn Scratchpad run in groups
of 93, including the final partial group.

A separate test on a copy of the million-turn world repeated `init` and
compared the catalog, head and each page byte for byte. All 1,955 files
were unchanged. Another process appended 1,037 turns in three groups,
creating two new pages. Replaying the resulting 1,992,078 events recovered
the expected position `(1011,0)@world`. The old pages were unchanged.

In a separate interruption test starting from a million turns, a process
was killed after replacing the head while the transaction was prepared.
Recovery restored 1,000,513 operations, the exact previous head and all
1,954 pages. A second process committed 512 more turns but was killed
before delivering any receipt bytes. A new reader found 1,001,025 operations.
Trying to submit the same group with the old count failed. After resuming
at the recovered count, the CLI replayed 1,994,126 events, restored
`(0,-13)@world` and passed `doctor`. The original 1,953 pages were unchanged.

Another copy was opened on Ubuntu 24.04 ARM64 with Swift 6.1.3. A fresh
export there matched the complete macOS export byte for byte. The Python
verifier checked all 1,000,000 turns again on Linux. After 257 additional
eastward moves, the product moved back to macOS. Replay restored position
`(257,0)@world`. Another 257 westward moves, a fresh open and `doctor`
confirmed the origin and 1,991,032 events. This used an isolated test
root with only disposable local objects and credentials.

These runs use the built-in agent, local objects and controlled inputs.
They do not measure the cost of a model, external network calls, continuous
signed transfers or an unbounded number of distinct entities. For a study,
run the verifier with representative inputs and record the source revision,
platform, input file, starting state and group size alongside the results.
