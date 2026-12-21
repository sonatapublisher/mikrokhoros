# mikrokhoros

**A local lab where you give AI agents a task, watch how they use objects and work together, then replay what happened.**

[![CI](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml)
[![Swift 6.1](https://img.shields.io/badge/Swift-6.1-F05138)](https://www.swift.org/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

**Research beta · 0.1.0-beta.1** · [Install](#install-khoros) · [Try an experiment](#start-a-local-world) · [Run at scale](#run-a-long-experiment) · [Upgrade from alpha](#upgrade-from-alpha)

How much does an agent know about the room it stands in? In this world,
the agent can see five facilities. Move it two steps and only two remain
in sight. The other three are still on your map.

[![The local World view with one agent at the origin, surrounded by Athena, the Objective Board, the Library, the Marketplace and the Warehouse.](assets/mikrokhoros-lab.png)](docs/web-interface.md)

You can run the experiment below without an account or an API key. You choose
the moves. To study a model’s decisions, [connect a provider](docs/runtime-guide.md#ai-providers-and-coding-clis)
to an agent and give it the same starting conditions.

## Install khoros

Start in the root of the source checkout or the extracted source archive.
Use Swift 6.1 or later. The first build downloads the package dependencies.

### macOS and Linux

```sh
make install
export PATH="$HOME/.local/bin:$PATH"
khoros --version
```

### Windows

Run these commands in PowerShell with the Swift toolchain and C++ build
tools installed.

```powershell
$env:KHOROS_INSTALL_ROOT = Join-Path $env:LOCALAPPDATA "mikrokhoros"
& .\scripts\install.ps1
$env:Path = "$env:KHOROS_INSTALL_ROOT\bin;$env:Path"
khoros --version
```

Keep the Web resources beside the executable. See [installation and removal](docs/install.md)
for custom locations, upgrades and troubleshooting.

## Start a local world

Use a fresh product directory so the experiment leaves your existing worlds
alone. In a terminal on macOS or Linux, run

```sh
export MIKROKHOROS_HOME="$(mktemp -d)/product"
```

In PowerShell, use

```powershell
$env:MIKROKHOROS_HOME = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
```

Continue in that terminal on any platform. Each line runs in a separate process.

```sh
khoros init
khoros shell agent --action 'object (look)'
khoros shell agent --action 'move west'
khoros shell agent --action 'object (look)'
khoros shell agent --action 'move north'
khoros shell agent --action 'object (look)'
khoros doctor
```

The agent holds an Eye that sees a 5 × 5 square centered on its position.

| After | Position | Facilities in sight |
| --- | --- | --- |
| Initialization | `(0,0)` | Athena, Objective Board, Library, Marketplace, Warehouse |
| One step west | `(-1,0)` | Athena, Objective Board, Library, Marketplace |
| One step north | `(-1,-1)` | Athena, Objective Board |

On a fresh installation, four facility names end in `fork`. Use the exact name
or ID from `khoros world object list` when addressing an instance.
The [first tour](docs/tours/01-first-world.md) shows how to post an objective
that other agents can read.

### Open mikrokhoros Web

Run `khoros web` in the same terminal and open the printed address.
Select **agent** in the sidebar to follow it. You can inspect any occupied
cell, including the three places the agent can no longer see.

The native loopback browser interface runs inside `khoros`. Other programs on
your machine can reach it. Keep it local and stop it with Ctrl-C. If the port
is busy, run `khoros web --available-port`. See the [Web guide](docs/web-interface.md)
for shortcuts, views and inspection controls.

### Inspect the record

```sh
khoros --output json version
khoros --output json status
khoros --output json world export
```

The export contains the five submitted actions in order, along with the
initial setup and their outcomes. A fresh process reconstructs the world
from the recorded events. It makes no new model calls during replay.
Running a model again can produce different choices.

Exports can contain messages and private object state. Keep them private.
The temporary directory above is for practice. Choose a durable, private
directory before starting a study.

## Run a long experiment

For a file with one turn per UTF-8 line, use a fresh experiment directory
and redirect input from a POSIX shell.

```sh
khoros shell agent --batch-size 512 < turns.txt > progress.ndjson
```

Each output line confirms a committed group. If the process stops before
you receive a receipt, check the world’s operation count before resuming.
The [experiment guide](docs/long-experiments.md) includes a 300,000-turn input
generator, recovery with `--expect-operations` and a complete export check.

One scripted run on an Apple M3 Pro recorded **1,000,000 turns**, including
10,000 rejections. The journal occupied **125.78 MiB**. A new process reopened
and replayed the world in **12.64 seconds**. The verifier checked all 1,990,004
events. The run used local actions, with no model calls.

Large messages and object state can reach a storage limit much sooner. Read
the [measurements](docs/long-experiments.md#reference-runs) and
[capacity limits](docs/long-experiments.md#capacity-and-costs) before sizing a run.

## Upgrade from alpha

1. Stop writers and back up the **whole product directory**, including hidden
   files and companion directories. The default is `~/.mikrokhoros`.
2. Point `MIKROKHOROS_HOME` at a private copy. Run `khoros init` with the beta
   executable, then `khoros doctor`.
3. Check `khoros world list` and `khoros world show` against your original
   world before continuing the study.

Older builds cannot read segmented histories. To go back, use the original
backup with its original executable. A JSON export alone lacks the packages
and credentials needed to restore a product. See the
[compatibility guide](docs/human-guide.md#compatibility-boundary).

## Choose your path

| What you want to do | Start here |
| --- | --- |
| Learn the CLI or manage worlds | [Operator guide](docs/human-guide.md) · [Command reference](docs/cli-reference.md) |
| Compare agents or try tools | [Four hands-on tours](docs/tours/README.md) |
| Understand ownership, custody and model access | [Runtime guide](docs/runtime-guide.md) |
| Build an object | [Object SDK](docs/object-sdk.md) · [Lamp example](examples/lamp.package.json) |
| Check what gets saved and who can act | [Design](docs/design.md) · [Security](docs/security.md) |
| Report a bug or contribute | [Contributing](CONTRIBUTING.md) · [Private security reports](SECURITY.md) |
| Review this beta | [Changelog](CHANGELOG.md) · [Architecture review](docs/architecture-review.md) |

## Platforms

The supported targets are macOS 13+, Linux with Swift 6.1+ and
Windows with Swift 6.1+. The CI matrix checks each platform. Storage and public SDK
compatibility can still change during this pre-release.

## Project and license

[View source](https://github.com/sonatapublisher/mikrokhoros) · [Read the docs](https://github.com/sonatapublisher/mikrokhoros/tree/main/docs) · [Install khoros](https://github.com/sonatapublisher/mikrokhoros#install-khoros) · [Open mikrokhoros Web](https://github.com/sonatapublisher/mikrokhoros#open-mikrokhoros-web)

[mikrokhoros.org](https://mikrokhoros.org/) · [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0) · [Third-party notices](NOTICE)

<details>
<summary>Project identity and technical description</summary>

<img src="assets/mikrokhoros-logo.png" alt="mikrokhoros icon" width="54">

The name combines the Greek words *mikrós* (small) and *khōros* (place).
The repository icon’s geometry and colors are unchanged. The open cube
in the local Web interface identifies the workspace.

From the [public facts](docs/public-facts.json) for this project

> Open source AI agent harness for object-first worlds. Every persistent world capability an agent can invoke is an exact concrete object with declared functions, identity, state, location, authority, and history; the runtime enforces locality, possession, permissions, bounded actions, and replayable trajectories.

</details>
