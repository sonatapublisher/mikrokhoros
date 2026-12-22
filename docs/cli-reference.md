# mikrokhoros CLI reference

> Generated from the canonical command catalog by `scripts/generate-cli-reference.sh`. Do not edit command entries by hand.

```text
Show command help.
mikrokhoros
Build a world and watch AI agents live in it.
Follow a resident on the map or play their next turn in the terminal.
Usage:
khoros [--config <file>] [--world <world-selector>]
[--output <auto|human|yaml|json>] [--color <auto|always|never>] <command>
khoros [global-options] console
Command groups:
help [<topic>]... [--all]
Show command help.
version
Show the mikrokhoros version and storage schemas.
web [--port <port>] [--available-port]
Start mikrokhoros Web.
init
Set up a starter world, one agent and an Inventory of reusable objects.
status
Show selected product status.
doctor
Validate product state.
config show
Show effective configuration.
config path
Print the configuration path.
config keys
List configuration keys.
config get <key>
Read one configuration value.
config set <key> <value>
Set one configuration value.
config reset [<key>]
Reset one key or all configuration.
config validate
Validate configuration.
data reset [--delete-data] [--confirm-delete-data]
Delete all mikrokhoros data and continue with an empty first-run state.
adapters
List available AI adapters.
agent create <name> [--max-actions <max-actions>]
Create an agent. Use agent add to place it in a world.
agent list
List user-owned agents.
agent show <agent-id>
Show one agent.
agent configure <agent-id> --max-actions <max-actions>
Configure one agent.
agent add <agent-id> [--at <at>] [--auto-adapt]
Place an existing agent at a starting position in the selected world.
agent remove <agent-id>
Remove an agent from the selected world.
agent profile set <agent-id> --adapter <adapter> [--model <model>] [--name <name>] [--working-directory <working-directory>] [--endpoint <endpoint>] [--credential-env <credential-env>] [--temperature <temperature>] [--max-output-tokens <max-output-tokens>] [--reasoning <reasoning>] [--service-tier <service-tier>]
Attach or replace an AI profile.
agent profile clear <agent-id>
Detach an AI profile.
agent retry <agent-id>
Retry an unread agent notification.
shell <agent-id> [--action <action>]... [--batch-size <batch-size>] [--expect-operations <expect-operations>]
Drive one agent through its in-world action shell.
inventory install <source>
Add an object source to Inventory.
inventory move <inventory-id> --to <to> [--confirm-first] [--confirm-second]
Move an Inventory object between General and a World.
inventory duplicate <inventory-id> [--name <name>]
Duplicate a General object for the selected world.
inventory list [--all]
List object sources in General and World scopes.
inventory show <inventory-id>
Show an Inventory object.
inventory interface <inventory-id>
Show an object's management interface.
inventory configure <inventory-id> [--set <set>]... [--unset <unset>]...
Configure an Inventory object.
inventory delete <inventory-id> [--yes]
Delete one Inventory object.
inventory secret set <inventory-id> <field> [--stdin] [--from-env <from-env>]
Set an Inventory credential.
inventory secret clear <inventory-id> <field>
Clear an Inventory credential reference.
inventory capability list <inventory-id>
List requested and granted capabilities.
inventory capability grant <inventory-id> [<capability>]...
Grant capabilities.
inventory capability revoke <inventory-id> [<capability>]...
Revoke capabilities.
inventory action list <inventory-id>
List human management actions.
inventory action run <inventory-id> <action> [--input <input>]...
Run a human management action.
inventory view list <inventory-id>
List human management views.
inventory view show <inventory-id> <view> [--object <object>]
Show a human management view.
inventory deploy <inventory-id> [--at <at>] [--to <to>] [--auto-adapt]
Place a copy of an Inventory object in the selected world.
inventory copies list <inventory-id> [--deployment <deployment>] [--listened]
List concrete descendants.
inventory copies show <world-object-id>
Show one concrete world object.
inventory copies delete <inventory-id> [--object <object>]... [--deployment <deployment>]... [--all] [--recursive] [--dry-run] [--yes] [--confirm-first] [--confirm-second]
Delete selected concrete copies.
inventory listen enable <world-object-id>
Enable a human object listener.
inventory listen disable <world-object-id>
Disable a human object listener.
inventory listen list [--inventory <inventory>]
List active human listeners.
world notifications list [--inventory <inventory>] [--object <object>] [--type <type>] [--limit <limit>]
List human notifications in the selected world.
world notifications show <notification-id>
Show one human notification.
world notifications follow [--inventory <inventory>] [--object <object>] [--type <type>] [--limit <limit>]
Follow new human notifications.
world list [--all]
List worlds in this mikrokhoros application.
world use <world>
Switch to a saved world by name or ID.
world create [--name <name>] [--template <template>] [--yes]
Create and select a world. Start empty or choose a template.
world rename <world> <name>
Rename one world without changing its identity.
world delete <world> [--yes]
Delete one concrete world.
world template list
List built-in world templates.
world template show <template-id>
Show one built-in world template.
world template create <template-id> --name <name> [--summary <summary>] [--yes]
Create an immutable template from the selected World.
world template status [<template-id>]
Show exact template component health in the selected world.
world template apply <template-id> [--auto-adapt] [--dry-run] [--yes]
Apply or repair a built-in template in the selected world.
world show [<world>]
Show the selected or supplied world.
world inspect [<agent-or-object-id>]
Inspect complete human-only world state.
world export
Export the world journal.
world object list [--container <container>] [--type <type>] [--inventory <inventory>] [--deployment <deployment>]
List exact concrete objects in the selected world.
world object show <world-object-id>
Show one exact world object.
world object interface <world-object-id>
Show exact-instance management controls.
world object action list <world-object-id>
List actions for one exact world object.
world object action run <world-object-id> <action> [--input <input>]...
Run a human action on one exact world object.
world object view list <world-object-id>
List views for one exact world object.
world object view show <world-object-id> <view> [--input <input>]...
Show a view for one exact world object.
world object move <world-object-id> --to <to> [--at <at>] [--auto-adapt]
Move one ordinary concrete world object.
Global options:
--config <file>      Select configuration.
--world <selector>   Select a world by ID, unique prefix, or unique name.
--output <mode>      auto, human, yaml, or json.
--color <mode>       auto, always, or never.
Per-user files live under ~/.mikrokhoros.
```
