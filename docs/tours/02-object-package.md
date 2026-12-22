# Tour 2: install and use an object source

Give a lamp a room, grant it a capability, and deploy it twice with two
different configurations. The sample stores a test credential locally and
performs no network requests. Start in the world you made in Tour 1.

Set `MIKROKHOROS_SOURCE` to a mikrokhoros checkout containing `examples/`:

```bash
export MIKROKHOROS_SOURCE="$(git -C . rev-parse --show-toplevel)"
test -f "$MIKROKHOROS_SOURCE/examples/lamp.package.json"
```

## 1. Add and inspect the object source

```bash
khoros inventory install "$MIKROKHOROS_SOURCE/examples/lamp.package.json"
khoros inventory show 'Connected Lamp'
khoros inventory interface 'Connected Lamp'
```

The source is the configurable human-facing Inventory item. The implementation
record and its content-addressed bytes are retained for validation and replay, but
there is no package-management command or page in the normal human workflow. No lamp
exists in the World yet.

## 2. Configure the source

```bash
khoros inventory configure 'Connected Lamp' --set room=workshop
export TOUR_LAMP_KEY='tour-only-value'
khoros inventory secret set 'Connected Lamp' api_key --from-env TOUR_LAMP_KEY
unset TOUR_LAMP_KEY
khoros inventory capability grant 'Connected Lamp' network
khoros inventory show 'Connected Lamp'
```

The secret value is write-only and remains absent from output and persisted public
documents. The source should now be ready.

## 3. Use its human management interface

```bash
khoros inventory action list 'Connected Lamp'
khoros inventory action run 'Connected Lamp' record_check --input amount=1
khoros inventory view show 'Connected Lamp' dashboard
```

The mutating action changes only the Inventory source and increments its revision.

## 4. Install two lamps with different settings

Deploying from General creates a world-bound copy named `Connected Lamp fork`.
Use that name when inspecting the installed lamp.

```bash
khoros inventory deploy 'Connected Lamp' --at 4,0
khoros inventory copies list 'Connected Lamp'
khoros world object show 'Connected Lamp fork'
khoros world object interface 'Connected Lamp fork'
```

Change the source and inspect the existing copy:

```bash
khoros inventory configure 'Connected Lamp' --set room=studio
khoros inventory copies show 'Connected Lamp fork'
```

The installed copy retains the source revision captured at installation. An ordinary
second install of the same source in this World is not another variant. To create a
second independently configurable source, duplicate it explicitly, configure the
duplicate, and install that source:

```bash
khoros --world default-khoros inventory duplicate 'Connected Lamp' --name 'Studio Lamp'
khoros inventory configure 'Studio Lamp' --set room=studio
khoros inventory deploy 'Studio Lamp' --at 4,1
khoros inventory copies list 'Studio Lamp'
```

There are now two independently configured World objects. A direct name selector is
ambiguous only when names collide. Use the unique short ID shown by `copies list` for
exact inspection. The first source remains reusable from General, while the
duplicate is bound to this World and can be configured independently.

Continue with [Tour 3](03-composable-tools.md).
