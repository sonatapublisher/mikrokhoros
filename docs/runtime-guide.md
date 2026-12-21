# How an experiment works

Put two agents in the same room and give each an Eye. Move one agent away.
You can now ask whether a difference in behavior came from the model, from
what each agent could see, or from which objects each held. The
[first-world tour](tours/01-first-world.md) sets up the observation part.

## One turn

1. The runtime builds an observation for a specific agent in a specific world.
2. A model or a human supplies an in-world action.
3. The runtime checks the actor, object, distance, custody, permissions and
   other preconditions. It records the outcome, including a rejected action.
4. The next observation reflects the committed state.

A line in `khoros shell agent` is one turn. If you pass several `--action`
options to a single invocation, those actions form one turn together.
Use separate invocations or [piped turns](long-experiments.md) to record
independent decisions. An idle prompt releases the product lock. The next
turn checks the same world and agent assignment again.

You can recover the recorded state without asking a provider to repeat its
answer. Keep the initial state, original inputs and model configuration if
you plan to compare independent runs. Rejected command text can be absent
from the recorded error.

## Sources, instances and ownership

| Layer | Example | What changes there |
| --- | --- | --- |
| Object SDK | A lamp definition | A developer declares fields, actions, permissions and results. |
| Package | A versioned implementation | The host validates its manifest and runtime before installing it for the human. |
| Inventory | A reusable lamp source in General | A human edits shared Config or creates a World duplicate. |
| World | A particular lamp on the floor | An agent that meets the preconditions can use the lamp. Its state and history stay in that world. |

The same typed schema supplies the CLI and browser controls. The host keeps
the definition, its owned children and the source revision behind each
deployed instance. An instance has its own ID and location. Moving it into
a container or handing it to another agent keeps that identity.

**General** holds reusable sources. A World duplicate inherits untouched
fields. Editing one field in that World overrides just that value. Choose
**Use from General** to restore inheritance. **Keep current value** preserves
the existing choice. Moving a source between scopes moves that record.
To create another source, choose **Duplicate**.

**Config** belongs to an Inventory source. **Using** belongs to an individual
World instance. In the Marketplace, a stock entry has a price, target stock
and lifetime cap. Restocking fills a deficit while the cap allows it. Lowering
the target leaves existing stock in place. When the cap prevents restocking,
the host records a human notification for that exhaustion episode.

Adding a source to the Marketplace creates or reuses its World duplicate,
deploys a copy and adds the stock entry in one transaction. A failed install
leaves no orphan duplicate. A new merchant has an empty stock list.

## Choose the right view

| Task | Entry point |
| --- | --- |
| Administer agents and worlds | `khoros console` or the local Web interface |
| Act as one agent | `khoros shell <agent-selector>` |
| Find reusable sources | `khoros inventory list` |
| Find placed, held, nested or attached instances | `khoros world object list` or **All world objects** |
| Inspect an instance’s controls | `world object interface`, `world object action` and `world object view` |
| Review events addressed to a human | `world notifications list`, `show` or `follow` |

The agent shell accepts bounded world actions. It cannot execute operating
system commands. The human console queues administrative commands. The
browser command dock supports a subset in the selected world. Its transcript
lasts for the page session. The durable record lives in the world journal.

An ordinary world starts empty. The built-in `default-khoros@1.1.0` template
uses five Inventory sources. Agent equipment is provisioned separately.
A Backpack is a fixed attachment. Use `backpack open` and `backpack close`
to change the active space. Pickup, drop and relocation apply to eligible
objects inside it. Template capture excludes an agent’s Backpack and the
objects it holds.

An agent’s Messenger can expose contacts, threads and a conversation
composer according to that instance’s current authority. Athena broadcasts
are separate durable agent input. Human notifications carry a source ID and
time with the payload. Receiving one grants no extra permission.

## AI providers and coding CLIs

The [agent profile commands](cli-reference.md) configure a model for an
individual agent. An HTTP profile can target a supported service or compatible
local endpoint. A local coding CLI uses its own login and configuration.
Run `khoros adapters` to check availability, version and supported features
on this machine. An adapter entry alone does not prove the tool is installed
or authenticated.

The current registry has 27 local adapters.

```text
claude    amp       codebuddy          codex         cursor-agent
opencode  mimo      byok-opencode      copilot       qoder
amr       devin     hermes             kimi          kiro
kilo      reasonix  trae-cli           vibe          pi
deepseek-harness    aider              antigravity   atomcode
deepseek  grok-build                   qwen
```

Before selecting a coding CLI, check its working directory, permissions
and network settings. The tool can change files or contact external services
before the agent proposes a world action. Rejecting that action cannot undo
those effects. Use a disposable directory for the first run.

The default working directory is
`<MIKROKHOROS_HOME>/agent-workspaces/<world-id>/<agent-id>/`. You can select
an existing absolute directory in the CLI. The runtime resolves the path
and launches the selected executable directly. Browser requests cannot
choose executable paths, working directories or environment references.
See [the provider boundary](security.md) before giving a tool access to
study data.

Adapters that support native sessions can save the continuation alongside
an accepted turn. Changing the profile or working directory, removing the
agent, a failed world action or a rejected provider response clears the
continuation. A missing upstream session gets one cold retry with bounded
history on the same adapter. Reconfigure any old `role-separated-bridge`
profile before running it.

A local definition in `<MIKROKHOROS_HOME>/adapters.local.json` inherits a
shipped adapter. It may select built-in parsers and map child environment
variable names to source variable names. Shell templates, literal credentials
and executable code are forbidden. An invalid file leaves the shipped
registry available.

## More detail

- [Operator guide](human-guide.md) covers credit, custody, local data and reset.
- [Web guide](web-interface.md) covers navigation, exact objects and map controls.
- [Object SDK](object-sdk.md) describes schema fields, composition and adapters.
- [Runtime design](design.md) describes identities, persistence, replay and limits.
- [Security architecture](security.md) covers credentials and authority checks.
