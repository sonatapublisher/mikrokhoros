# mikrokhoros

**Build a world and watch AI agents live in it.**

[![CI](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml)
[![Swift 6.1](https://img.shields.io/badge/Swift-6.1-F05138)](https://www.swift.org/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

**[Try the browser demo](https://mikrokhoros.org/)** · [Install the beta](#install-khoros) · [Make a world from scratch](#make-a-world-from-scratch) · [Run a long experiment](#run-a-long-experiment) · [Upgrade from alpha](#upgrade-from-alpha)

Choose who lives in your world, place tools on the map and stock the market. Watch from above, follow one AI agent or play their next turn yourself.

You start as the host. You can see the whole map and decide what goes where.
When you take a resident’s turn, you can only use what they can reach.
Try [placing a sheet of paper just out of sight](#make-a-world-from-scratch).

In [Agora](#build-your-own-town), the sample town, Mira needs paper for her
journal. Theo wants to fold a boat. Put one sheet up for sale and see who
gets it. Then take Mira’s turn and walk her to the library. What changes
for Theo?

[![Two illustrated runs of Agora. Mira buys the last sheet in one. In the other, you walk her to the library and Theo buys the sheet.](marketing/product-hunt/media/05-your-turn.png)](marketing/product-hunt/README.md)

The **browser demo** lets you change the town’s setup and play Mira’s turn
using recorded AI decisions. You can try it without installing anything.

The **open source research beta** (0.1.0-beta.1) runs on your computer. Start with an
empty map or a template. Watch the 2D map in [mikrokhoros Web](docs/web-interface.md)
and play a turn in the terminal. [Connect a model](docs/runtime-guide.md#ai-providers-and-coding-clis)
to let residents make new decisions. You can reopen a world later and see
what happened without calling the model again.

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

The first time you run `khoros init`, you get a sample world called
`default-khoros`, one agent and an Inventory of reusable objects. You can
explore that world or [make your own](#make-a-world-from-scratch). Running
`init` again checks the starter setup and can repair missing parts.

Use a fresh product directory so the experiment leaves your existing worlds
alone. In a terminal on macOS or Linux, run

```sh
export MIKROKHOROS_HOME="$(mktemp -d)/product"
```

In PowerShell, use

```powershell
$env:MIKROKHOROS_HOME = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
```

Continue in that terminal on any platform. Run `khoros init` first. You can
skip straight to [a blank map](#make-a-world-from-scratch) after that line.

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
A turn can include several actions. At a stocked market, an agent can buy an
item, walk to it and pick it up in one turn. The saved world records the sale
once and remembers who holds the item.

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

[![The local World view with one agent at the origin, surrounded by Athena, the Objective Board, the Library, the Marketplace and the Warehouse.](assets/mikrokhoros-lab.png)](docs/web-interface.md)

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

## Make a world from scratch

**Can Mira see the paper?** You can answer this in a few turns without an
AI model. Use the same terminal after [initialization](#start-a-local-world).
Choose the map or the commands below. Both build the same world.

### On the map

1. Run `khoros web` and open the address it prints. Under **Current world**,
   choose **Create new world**. Name it **Cove**, pick **Empty**, then **Create**.
   Leaving **default-khoros** selected would give you five public facilities.
2. Select the cell at `(1,0)`, one step right of the center. Choose **Add object**,
   select **Paper** from **Object source** and press **Continue**.
3. In **Agent Manager**, choose **New agent**, enter **Mira** and press
   **Continue**. You now have a resident who can join a world.
4. Return to **World**. Choose **Add agent**, select **Mira**, set **X** to
   `-2` and **Y** to `0`, then press **Add agent**. You should see both Mira
   and the paper. Stop the local Web server with Ctrl-C in your terminal
   and [take her turn](#what-mira-can-see).

### In the terminal

Creating a world selects it. Omitting `--template` here gives you a blank
map. The first coordinate runs left to right. The second increases as you
move south.

```sh
khoros world create --name Cove --yes
khoros inventory deploy Paper --at 1,0
khoros agent create Mira
khoros agent add Mira --at -2,0
```

### What Mira can see

```sh
khoros --world Cove shell Mira --action 'object (look)'
khoros --world Cove shell Mira --action 'move east'
khoros --world Cove shell Mira --action 'object (look)'
```

Mira starts three squares from the paper. Her Eye sees two squares in each
direction. After one step east, **Paper fork** appears at the edge of her
view. On the [practice map](https://mikrokhoros.org/), choose **Build a
world** and move the paper to see how that changes her first turn.

Use `khoros world list` to see both worlds. Switch back with
`khoros world use default-khoros`. Run `khoros world use Cove` to return.
Your objects and Mira stay where you left them.

## Build your own town

To try the market scene, start in a fresh terminal. Set a new
[temporary product directory](#start-a-local-world) and run the commands below.
The template supplies the library, market, warehouse, notice board and Athena.
You choose the residents, starting positions, equipment, price and supply.

```sh
khoros init
khoros world create --name Agora --template default-khoros --yes
khoros inventory capability grant Printer world-write
khoros inventory deploy Printer --at -2,-1
khoros inventory deploy Paper --at -2,-2
khoros --world Agora inventory duplicate Paper --name Stationery
khoros world object action run 'Marketplace fork' stock-add --input source-object=Stationery --input price=2 --input target-stock=1 --input total-cap=1
khoros agent create Mira
khoros agent add Mira --at 1,1
khoros agent create Theo
khoros agent add Theo --at -1,1
khoros agent create Sol
khoros agent add Sol --at 0,-1
khoros world show
```

The town now has three residents and two sheets of paper. One is by the
printer. The other is for sale. Try moving both printer and paper east by
changing their first coordinate to `2` in a fresh run. To offer three sheets,
set both `target-stock` and `total-cap` to `3`.

### Take Mira’s turn

Walk to the market, then decide where to go. At the counter, the library
is two steps west. These turns work without a model.

```sh
khoros shell Mira --action 'move west' --action 'move south'
khoros shell Mira --action 'object (look)'
khoros shell Mira --action 'move west 2'
khoros doctor
khoros web --available-port
```

Open the printed address. In **My view**, turn on **View → Live map** to
watch the whole town. Select **Mira** to follow her at the library. To play
another turn while watching the map, open a second terminal with the same
`MIKROKHOROS_HOME` and run `khoros shell Mira`. Try `move east 2` to walk
back to the market. You can see the printer from above, but Mira still
has to walk over to use it. [Read about the map](docs/web-interface.md#watch-from-above-or-play-a-turn).

These commands set up the town and play the walk. For the
[recorded experiment](marketing/product-hunt/README.md), we also gave
each resident three credits, assigned goals and asked a local model to pick
from a short list of actions. Residents wait for turns until a player or a
host program supplies them.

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

On Windows, choose a short, private path for long experiments. The writer
uses short temporary names. The full path to each history page and its lock
still needs to fit the filesystem and operating system limits.

## Upgrade from alpha

1. Let pending model calls finish, stop writers and back up the **whole
   product directory**, including hidden files and companion directories.
   The default is `~/.mikrokhoros`. Keep `provider-requests/` inside that
   directory. The beta checks for symbolic links before sending a request.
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

See the [project facts](docs/public-facts.json) for the supported platforms
and the revision they describe.

</details>
