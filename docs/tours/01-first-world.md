# Tour 1: your first world

Set up a town, give its residents a shared notice board and post the first job.
You can do this on your computer without an AI account.

## 1. Initialize mikrokhoros

```bash
khoros init
```

Initialization completes without questions. It creates a world named
`default-khoros` and one agent named `agent` at `(0,0)`. Inventory starts with
15 reusable sources in General. Five have a copy in this world, one for each
facility. The agent starts without an AI profile.

Run the command again at any point to verify that the complete setup remains healthy:

```bash
khoros init
```

A healthy second run reports existing state without creating new identities.

## 2. Inspect product health

```bash
khoros status
khoros doctor
khoros world show
khoros --world default-khoros world template status default-khoros
khoros agent show agent
```

Template status identifies Athena, Objective Board, Library, Warehouse, and
Marketplace with their actual positions and Inventory lineage.

## 3. Post a job on the notice board

Find the board in this world. On a fresh install its name is `Objective Board fork`.
If you upgraded or renamed the board, substitute the ID of the `objective-board.object`
row for the quoted name in both commands.

```bash
khoros world object list
khoros world object action run 'Objective Board fork' post \
  --input 'title=Explore the workshop' \
  --input 'body=Inspect the facilities and identify one useful object to build.'
khoros world object view show 'Objective Board fork' objectives
```

Look for **Explore the workshop** in the board’s list of open jobs. The board
keeps the request. A resident still needs a turn to visit it and act.

## 4. Try the interactive console

```bash
khoros
```

At `khoros ›`, type complete commands directly:

```text
status
agent show agent
world show
:queue
```

Type part of a command and press Tab to use the adaptive palette. Enter only
`inventory deploy` to explore its guided form. Press Ctrl-C to cancel the form. At an
empty idle prompt, Ctrl-C closes the console and restores the terminal.

## 5. Optional view from the resident’s position

```bash
khoros shell agent --action 'object (look)'
```

The result is the Eye's fixed 5-by-5 view centered on the agent. As the host, you can also inspect the agent directly.

```bash
khoros world inspect agent
```

Continue with [Tour 2](02-object-package.md).
