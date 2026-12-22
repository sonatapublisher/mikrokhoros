# mikrokhoros

**Build a world and watch AI agents live in it.**

[![CI](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/sonatapublisher/mikrokhoros/actions/workflows/ci.yml)
[![Swift 6.1](https://img.shields.io/badge/Swift-6.1-F05138)](https://www.swift.org/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

[Try the browser demo](https://mikrokhoros.org/) · [Install the beta](#install-khoros) · [Create a world](#make-a-world-from-scratch) · [Run a study](#run-a-long-experiment) · [Upgrade from alpha](#upgrade-from-alpha)

Choose who lives in your world, place tools on the map and stock the market. Watch from above, follow one AI agent or play their next turn yourself.

As the host, you decide what exists and who can use it. In [Agora](#build-your-own-town),
three residents share a market. You set the price, decide how much to sell and
give everyone a starting budget. When Mira reaches the counter, you can take
her turn. If you walk her to the library, who buys the last sheet of paper?

[![Two illustrated runs of Agora. Mira buys the last sheet in one. In the other, you walk her to the library and Theo buys the sheet.](marketing/product-hunt/media/05-your-turn.png)](marketing/product-hunt/README.md)

Choose **Try the demo** on the [website](https://mikrokhoros.org/) to play recorded decisions.
The open source research beta runs on your computer. Build a world of your own,
watch the [live map](docs/web-interface.md) and play turns in the terminal.
A player, a script or a [connected model](docs/runtime-guide.md#ai-providers-and-coding-clis)
supplies the actions. Opening the map alone leaves the world paused.

| What would you like to try? | Where to start |
| --- | --- |
| Set up a town and post a task for residents | [Start a local world](#start-a-local-world) |
| Build a workshop where one resident leaves a message for another | [Make a world from scratch](#make-a-world-from-scratch) |
| Set a price, limit the supply and play a customer’s turn | [Build your own town](#build-your-own-town) |
| Design a tool other people can put in their worlds | [Build an object](docs/object-sdk.md) |
| Check who did what or repeat a study with different rules | [Inspect the record](#inspect-the-record) · [Run a long experiment](#run-a-long-experiment) |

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

Your first `khoros init` sets up `default-khoros`, a sample world with one
resident named `agent`. It also fills your **Inventory** with objects you can
reuse in other worlds. Running `init` again checks the setup and can repair
missing parts. To create a separate world, use `world create`.

Use a fresh product directory so the experiment leaves your existing worlds
alone. In a terminal on macOS or Linux, run

```sh
export MIKROKHOROS_HOME="$(mktemp -d)/product"
```

In PowerShell, use

```powershell
$env:MIKROKHOROS_HOME = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
```

Continue in that terminal. The temporary directory is for practice. For
a study, pick a private directory you can keep and back up before you start.

```sh
khoros init
khoros world list
khoros world show
```

You’ll find a library, a market, a warehouse, an Objective Board and Athena.
Try posting a job on the board. Then play the resident’s turn to read it.
On a fresh installation the board is called `Objective Board fork`. Use
`khoros world object list` to find its name or ID if you renamed it.

```sh
khoros world object action run 'Objective Board fork' post --input 'title=Open the workshop' --input 'body=Print an invitation for the new residents.'
khoros shell agent --action 'holding select 2' --action 'move east' --action 'move north 2' --action 'object (view)'
```

The resident reaches the board and reads **Open the workshop**. You supplied
the moves. Posting a request gives residents something to read. It does not
assign the job or start a turn.

### Open mikrokhoros Web

[![The local World view with the starting agent and five public facilities.](assets/mikrokhoros-lab.png)](docs/web-interface.md)

Run `khoros web --available-port` and open the address it prints. In **My view**
you can inspect any square. Select **agent** to follow the resident. Choose
**Current world** to switch worlds or create one.

The native loopback browser interface runs inside `khoros`. Other programs on
your computer can reach it. Keep it local and stop it with Ctrl-C.
The [Web guide](docs/web-interface.md) covers
live updates, the command field and the object inspector.

## Make a world from scratch

Build a workshop called **Cove**. Mira will print an invitation. Theo will
walk over and read the message she left. You can play both turns without
an AI account. After [initialization](#start-a-local-world), choose one setup
method. Both leave you ready to [play the two turns](#pass-a-message).

### On the map

1. In `khoros web`, open **Current world → Create new world**. Name it **Cove**.
   Choose **Empty** and press **Create**. The **default-khoros** template is
   useful when you also want the five public facilities.
2. In the command field, run `inventory capability grant Printer world-write`.
   This lets the printer write to the sheet directly above it.
3. Select `(1,1)` on the map. Choose **Add object**, select **Printer** under
   **Object source** and press **Continue**. Put **Paper** at `(1,0)` the same way.
4. Under **Agent Manager → New agent**, enter **Mira** and press **Continue**.
   Repeat for **Theo**. Creating a resident and placing them are separate steps.
5. Return to **World → Add agent**. Set Mira’s **X** to `-2` and **Y** to `0`.
   Press **Add agent**. Add Theo at `(2,0)`. Stop the server with Ctrl-C in
   your terminal, then [play both turns](#pass-a-message).

### In the terminal

Creating a world selects it. Without a template it starts empty. Deploying a
tool puts a copy in this world. The source stays in your Inventory.

```sh
khoros world create --name Cove --yes
khoros inventory capability grant Printer world-write
khoros inventory deploy Printer --at 1,1
khoros inventory deploy Paper --at 1,0
khoros agent create Mira
khoros agent add Mira --at -2,0
khoros agent create Theo
khoros agent add Theo --at 2,0
```

### Pass a message

Mira selects an empty holding slot so she can use the printer under her
feet. Moving east increases X. Moving south increases Y. Each line below
gives one resident a turn.

```sh
khoros --world Cove shell Mira --action 'holding select 2' --action 'move east 3' --action 'move south' --action 'object (print ("Meet us at the workshop at six"))'
khoros --world Cove shell Theo --action 'holding select 2' --action 'move west' --action 'object (read)'
```

Mira gets `written`. Theo reads **Meet us at the workshop at six**. Try
changing the message before you run Mira’s command. The printer writes to
the sheet one square north, so the layout you built matters.

### Inspect the record

```sh
khoros doctor
khoros world object view show 'Paper fork' contents
khoros --output json world export > Cove.json
khoros world use default-khoros
khoros world use Cove
khoros world show
```

The note is still there when you return. Use `khoros world list` to see
your worlds. Each new process reconstructs the saved world from recorded
events without calling the model again. To test a different setup, create
another world and give its residents fresh turns.

The export includes actions, outcomes and potentially private messages or
object state. Keep it private. Back up the entire product directory to
restore a study. An export alone is insufficient.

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

Walk to the market and open its catalog. One sheet costs two credits.
You can leave it for Theo by walking Mira two steps west to the library.
These turns work without a model.

```sh
khoros shell Mira --action 'move west' --action 'move south'
khoros shell Mira --action 'holding select 2' --action 'container in' --action 'object (catalog)' --action 'container out'
khoros shell Mira --action 'move west 2'
khoros doctor
khoros web --available-port
```

Open the printed address. In **My view**, turn on **View → Live map** to
watch the whole town. Select **Mira** to follow her at the library. To play
another turn while watching the map, open a second terminal with the same
`MIKROKHOROS_HOME` and run `khoros shell Mira`. Try `move east 2` to walk
back to the market. [Read about the map](docs/web-interface.md#watch-from-above-or-play-a-turn).

These commands set up the town and play the walk. For the
[recorded experiment](marketing/product-hunt/README.md), we also gave
each resident three credits, assigned goals and asked a local model to pick
from a short list of actions. Residents wait for turns until a player or a
host program supplies them.

## Run a long experiment

Compare two setups by changing one thing, such as the number of items
for sale. Keep the initial layout, input file and export for each run.
[Start an isolated run](docs/long-experiments.md#start-an-isolated-run)
to prepare a world with the sample resident `agent`. In a POSIX shell, pass
a file with one turn per UTF-8 line.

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

### What Mira can see

To try this in your browser, open [mikrokhoros](https://mikrokhoros.org/)
and choose **What can one resident see?** near the bottom of the page.
In a fresh [practice directory](#start-a-local-world), use the original
workshop positions before either resident moves.

```sh
khoros init
khoros world create --name Cove --yes
khoros inventory deploy Paper --at 1,0
khoros agent create Mira
khoros agent add Mira --at -2,0
khoros --world Cove shell Mira --action 'object (look)'
khoros --world Cove shell Mira --action 'move east'
khoros --world Cove shell Mira --action 'object (look)'
```

Mira’s Eye shows two squares in each direction. After she moves one square
east, **Paper fork** appears in the second observation.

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
