# Tour 2: install and use an object source

This tour follows the Object SDK lifecycle using the repository's declarative lamp:
add an object source, configure it, provide a write-only credential, grant a
capability, run a management action, install it into a World, and create a deliberate
independent duplicate. The implementation record is retained internally; it is not a
human-facing Packages surface.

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

## 4. Install one lamp, then make a deliberate variant

```bash
khoros inventory deploy 'Connected Lamp' --at 4,0
khoros inventory copies list 'Connected Lamp'
khoros world object show 'Connected Lamp'
khoros world object interface 'Connected Lamp'
```

Change the source and inspect the existing copy:

```bash
khoros inventory configure 'Connected Lamp' --set room=studio
khoros inventory copies show 'Connected Lamp'
```

The installed copy retains the source revision captured at installation. An ordinary
second install of the same source in this World is not another variant. To create a
second independently configurable source, duplicate it explicitly, configure the
duplicate, and install that source:

```bash
khoros inventory duplicate 'Connected Lamp' --name 'Studio Lamp'
khoros inventory configure 'Studio Lamp' --set room=studio
khoros inventory deploy 'Studio Lamp' --at 4,1
khoros inventory copies list 'Studio Lamp'
```

There are now two independently configured World objects. A direct name selector is
ambiguous only when names collide; use the unique short ID shown by `copies list` for
exact inspection. The first source remains reusable from General, while the
duplicate is bound to this World and can be configured independently.

Continue with [Tour 3](03-composable-tools.md).
