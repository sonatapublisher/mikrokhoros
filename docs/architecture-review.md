# Architecture review and repairs · 21 December 2026

The original review covered the local working tree based on `d164bb6`,
including earlier uncommitted changes. The working tree now contains repairs
for all 18 findings. The [original observations](#original-findings) and
[intermediate failures](#intermediate-verification-before-the-runtime-repairs)
remain below for comparison. Local verification used macOS arm64 with
Swift 6.4 and an isolated Ubuntu 24.04 ARM64 container with Swift 6.1.3.
No personal product data or live model account was used.

## What changed

| ID | Current behavior | Regression evidence |
| --- | --- | --- |
| 1 | [Each interactive turn](../Sources/MikroKhorosServices/PersistentWorldActions.swift) commits before the result is printed. | [A PTY child is killed after two acknowledgements](../scripts/test-terminal.py). Both moves survive reopening. |
| 2 | Waiting at the [agent prompt](../Sources/MikroKhorosCLIKit/InteractiveAgentShell.swift) releases the product lock. Each new line resolves the bound IDs against current state. | [Interleaved reads and writes](../Tests/MikroKhorosTests/CommandLifetimeTests.swift) and a separate HTTP read during the prompt. |
| 3 | [Reads](../Sources/MikroKhorosServices/ProductReadContext.swift) validate shared prerequisites and only the requested world. A migration that needs the whole graph still fails if it cannot validate a sibling. | [Missing, truncated, old and mismatched siblings](../Tests/MikroKhorosTests/ReadIsolationTests.swift) and [selection of an old world](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift). |
| 4 | A [committed marker](../Sources/MikroKhoros/ProductTransactions.swift) fixes the decision. Cleanup can be retried. Recovery verifies committed targets and restores prepared ones. | [On-disk fault tests](../Tests/MikroKhorosTests/ProductRecoveryDecisionTests.swift) cover interrupted preparation, committed integrity and a macOS backup removal failure. |
| 5 | The [agent list](../Sources/MikroKhorosServices/WebProjections.swift) omits profile values. A separate editor fetch is bound to one ID. Host directories and credential environment names stay off Web. | [Profile isolation](../Tests/MikroKhorosTests/WebProfileIsolationTests.swift) and [editor field tests](../Tests/MikroKhorosTests/WebCurrentValueTests.swift). |
| 6 | [Services](design.md#2-canonical-object-layers) owns production transaction scopes. [Loaded transactions](../Sources/MikroKhorosServices/LoadedProductTransaction.swift) validate paths and restore caller state. Creation uses one path for Empty, built-in and user templates. | [Catalog operations](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift), [creation](../Tests/MikroKhorosTests/WorldCreationServiceTests.swift) and [same-runtime placement retry](../Tests/MikroKhorosTests/WorldAgentPresenceServiceTests.swift). |
| 7 | The installed journal and modular envelope have independent decoders and documented use cases. | [Production replay and custody](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift) and [modular replay](../Tests/MikroKhorosArchitectureTests/WorldReplayPersistenceTests.swift). |
| 8 | The modular coordinator tracks phases. Each embedding host supplies its durable implementation. CLI and Web use the [product journal](../Sources/MikroKhoros/ProductTransactions.swift). | [On-disk recovery](../Tests/MikroKhorosTests/ProductRecoveryDecisionTests.swift) and [template transactions](../Tests/MikroKhorosTests/WorldTemplateTransactionTests.swift). |
| 9 | [Catalog reads](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) bypass seeding and authority creation. Notification polling releases the lock during each wait. | [Empty-root reads](../Tests/MikroKhorosTests/CommandLifetimeTests.swift) and [inert legacy reads](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift). |
| 10 | [Package acquisition](../Sources/MikroKhorosServices/ApplicationComposition.swift) and [pending model calls](../Sources/MikroKhorosServices/PendingAgentTurns.swift) wait outside the product lock. Publication revalidates the current state. | [Install, reset and budget changes](../Tests/MikroKhorosTests/PackageWaitTests.swift) and [duplicate, failed and stale replies](../Tests/MikroKhorosTests/ProviderWaitTests.swift). |
| 11 | Store snapshots returned by a [read context](../Sources/MikroKhorosServices/ProductReadContext.swift) retain their read-only restriction even under a new lock. | [Stale stores cannot persist](../Tests/MikroKhorosTests/ReadIsolationTests.swift). The [mutation boundary](../Tests/MikroKhorosTests/ProductionWorldContractTests.swift) rejects read snapshots and foreign product roots. |
| 12 | [Catalogs](../Sources/MikroKhorosServices/WebCatalogPaging.swift) carry bounded windows, totals, search and exact focus. Components have their own pages. Map placement menus can continue past 256 entries. | [Agent 257, template 65 and placement 129](../Tests/MikroKhorosTests/WebCatalogPagingTests.swift) plus [over 512 sources](../Tests/MikroKhorosTests/WebWorldCellMutationTests.swift), including the actual placed copy's lineage. |
| 13 | The [listener](../Sources/MikroKhorosWeb/WebServer.swift) retries the exact released port within the [platform policy](security.md#loopback-browser-boundary). An occupied port remains an error. | [Ten consecutive immediate restarts, collisions and port modes](../Tests/MikroKhorosTests/WebProcessIntegrationTests.swift). |
| 14 | [World persistence](../Sources/MikroKhoros/WorldJournalStore.swift) seals bounded immutable pages. Indexed replay and a [piped agent session](../Sources/MikroKhorosServices/WorldExperiment.swift) support long experiments. | [History integrity](../Tests/MikroKhorosTests/LongWorldJournalTests.swift), [interruption](../scripts/test-journal.py), [long experiments](long-experiments.md) and [the original short runs below](#local-cost-measurements). |
| 15 | The [direct dependency graph](module-dependencies.json) covers all 14 product and two test targets. | [SwiftPM manifest check](../scripts/check-dependencies.py) in preflight and [recursive import checks](../Tests/MikroKhorosArchitectureTests/DependencyArchitectureTests.swift). |
| 16 | Browser tests follow current affordances, keyboard behavior, scrolling and responsive layout. | [Map and navigation](../Tests/WebBrowser/lab-interface.spec.mjs), [detail surfaces](../Tests/WebBrowser/web-refinement.spec.mjs) and [host contracts](../Tests/MikroKhorosTests/WebBackendTests.swift). |
| 17 | [Catalog decoding and request ownership](../Sources/MikroKhorosWeb/Resources/catalog.js) are separate from rendering. Requests are scoped to the current view, page or editor. | [Delayed responses, closing and reopening, page selection and focus](../Tests/WebBrowser/catalog.spec.mjs) and [offline behavior](../Tests/WebBrowser/web-reliability.spec.mjs). |
| 18 | [The CLI lifecycle script](../scripts/test-cli.sh) uses current source, duplicate, placement and exact-object commands. | The release script checks the resulting identities, lineage and command outcomes against the [current catalog](cli-reference.md). |

## Local cost measurements

Each pair reads **before → after**. [The runner](../scripts/benchmark-worlds.py)
used the pre-repair and repaired release executables on the same Mac. For each
history, the first build prepared a freshly initialized world and alternating
successful east and west turns. Other worlds were separate instances of
`default-khoros`. Each invocation received a fresh copy of the same starting
bytes. Builds alternated order. Medians exclude one warm-up per build and
include five measured launches per cell, 180 measured launches in total.

Time includes process startup, command execution and exit. Copying the
fixture and checking the result are outside the interval. The read command
was `inventory list`. A turn was one `shell agent --action` movement. Peak RSS
is the median of individual process maxima measured by `wait4` in MiB. File
size is the selected World JSON after the last measured move, in bytes.

| Worlds | Prior turns | Read ms | Turn ms | Read MiB | Turn MiB | World bytes after turn |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0 | 183.14 → 22.87 | 204.69 → 142.62 | 23.78 → 15.23 | 24.28 → 23.97 | 113,581 → 51,464 |
| 1 | 64 | 207.09 → 23.02 | 230.54 → 155.88 | 24.61 → 15.22 | 26.14 → 24.92 | 245,869 → 129,544 |
| 1 | 256 | 279.69 → 24.30 | 315.22 → 207.62 | 27.73 → 15.22 | 31.80 → 28.47 | 642,733 → 363,784 |
| 8 | 0 | 291.31 → 25.30 | 316.66 → 145.37 | 24.98 → 15.47 | 25.66 → 24.08 | 113,581 → 51,464 |
| 8 | 64 | 314.32 → 25.38 | 339.84 → 160.58 | 25.75 → 15.47 | 27.11 → 25.02 | 245,869 → 129,544 |
| 8 | 256 | 384.03 → 25.20 | 418.66 → 204.74 | 28.73 → 15.45 | 32.89 → 28.53 | 642,733 → 363,784 |
| 24 | 0 | 551.95 → 29.95 | 576.59 → 150.16 | 27.66 → 15.80 | 29.11 → 24.16 | 113,581 → 51,464 |
| 24 | 64 | 574.04 → 29.85 | 604.67 → 166.12 | 28.36 → 15.81 | 30.03 → 25.05 | 245,869 → 129,544 |
| 24 | 256 | 645.46 → 30.20 | 691.00 → 210.08 | 31.30 → 15.73 | 35.53 → 28.59 | 642,733 → 363,784 |

This first benchmark measured short-lived processes before journal
segmentation. At those sizes the writer still replaces one complete JSON
file. The subsequent [long-run measurements](long-experiments.md#measurements)
cover segmentation, reopening, verification, export and a new durable turn.
Both sets use local workloads without provider latency.

To repeat the comparison, supply two built release executables in baseline
and candidate order. Supplying one binary also works for an isolated run.

```sh
python3 scripts/benchmark-worlds.py /path/to/before/khoros /path/to/after/khoros
```

## Local verification after repairs

| Check | Local result |
| --- | --- |
| `make test` on macOS | 655 main XCTest cases, 42 architecture cases and two Swift Testing cases passed. `MIKROKHOROS_TEST_BINARY` selected the release build for all three real-process cases. |
| Linux ARM64 | 694 XCTest cases passed with a release CLI. The isolated installation also passed the CLI lifecycle, PTY, journal interruption and Web resource checks. |
| [Long runs](long-experiments.md#reference-runs) | A million mixed turns on macOS, 300,000 Scratchpad turns, 300,000 movement turns and a separate 300,000 mixed turns on Linux passed full export verification. A shared million-turn fixture produced byte-identical exports on both platforms. |
| `make test-web-process` | All three passed against the release executable, including ten immediate restarts on the original port. |
| Playwright | 47 scenarios on Chromium and WebKit, 94 passed. The fixture host tests browser behavior. Manual checks used the release host at 320, 390, 1280 and 1440 CSS pixels. |
| Release CLI and terminal | `make test-cli` and `make test-terminal` passed with `-c release`. The terminal test includes an abrupt stop after two acknowledged actions. |
| Separate release probes | Two empty Inventory listings produced zero files. Both acknowledged moves survived interruption. Reads returned HTTP 200 during an idle shell, a delayed local install and a truncated sibling. Agent lists contained no profile values. |
| Repository checks | `make preflight`, `make release`, `make test-install` and `git diff --check` passed. The graph check covered 16 targets. |

The release replay control moved one exact Eye between agents, rejected an
invalid pickup, reopened the world and confirmed that only the second agent
held that Eye. The rejected action added one journal event and one operation,
with zero object mutations. A schema 8 selection also reopened as schema 9 and
allowed the normal notification list.

### Beta compatibility follow-up

Both a fresh and an active 0.1.0-alpha.2 product passed an upgrade on
macOS and Linux ARM64. Each kept five original facility artifacts and
its prior operations. Each then committed and replayed another 2,000
turns. The beta also passed all four command tours and a new
[million-turn export check](long-experiments.md#reference-runs) on macOS.
These are local results.

The CI matrix remains authoritative for supported platforms. Windows was not run locally. Network waits were exercised
with a local package server and injected provider clients. Live providers,
machine power loss, physical-device accessibility and arbitrary interruption
points have not been verified.

## Original findings

The paragraphs below record behavior in the original checkout. Links identify the files that were reviewed. The current files include the repairs above.

The review followed the executable from [main.swift](../Sources/MikroKhorosCLI/main.swift) through command dispatch, Web projections, Inventory, agent turns, template materialization, product transactions and recovery. It compared all 14 production targets with [the intended dependency graph](design.md#2-canonical-object-layers), the browser and terminal tests, and the security contract. A separate temporary product root was used for each fault probe. No personal world, model account or external provider was used.

**Reproduced** means an observed result using the local build. **Code** means a reachable implementation or a contract discrepancy. **Fixture** means a deliberately injected error or use of an API outside its documented convention. These priorities reflect the effect on experiments. They are not a security rating or a certification of correctness.

| Priority | Findings | Decision to make first |
| --- | --- | --- |
| P1 | 1–5 | Define when a turn is durable, what recovery can undo and which records each client may read. |
| P2 | 6–13 | Identify the authoritative application paths and the limits of a read or lock. |
| P3 | 14–18 | Establish cost baselines, enforce the module graph and align integration tests with the product. |

## P1 · Protect experiment results and availability

1. **A successful interactive turn can disappear after process interruption. Reproduced.** [The runner](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) wraps the entire interactive shell in one `worldRuntime` mutation. [The shell](../Sources/MikroKhorosCLIKit/InteractiveAgentShell.swift) saves each turn and prints the result inside that transaction. After a successful `move east`, the disposable world document grew from 111,514 to 113,581 bytes. Terminating that shell before normal exit and opening Inventory recovered the exact pre-session document. The same action through `--action` remained after normal completion. A second probe on the release build received success for both `move east` and `move north`. The recorded file reached 115,649 bytes. After interrupting the shell, the next read restored the original 111,514 bytes byte-for-byte. Retain this two-turn case as a regression test. Distinguish journal replay from repeating external effects.

2. **An idle agent shell excludes unrelated work. Reproduced.** [Startup](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) takes a product-wide lock which survives the shell input loop. With the prompt idle, the local Inventory request went from HTTP 200 in 31 ms to HTTP 503 `product_busy` after 2.007 s. After closing the test process it returned 200 again. [Web reads](../Sources/MikroKhorosServices/ProductReadContext.swift) have a two-second deadline. Verify that an idle prompt permits a second client to read and that the next action checks fresh world state.

3. **One malformed world can hide other worlds and Inventory. Reproduced.** Every [read context](../Sources/MikroKhorosServices/ProductReadContext.swift) calls [requireCurrent](../Sources/MikroKhorosServices/ProductMigration.swift). It loads the catalog and checks schema envelopes for every existing world. A missing file is skipped. An unreadable schema aborts the entire request. In a disposable two-world product, interrupting the JSON of B made Inventory and a direct request for A both return 503 `projection_unavailable`. Restoring B immediately returned both to 200. Test missing, corrupt and migration-required siblings separately. Keep writes fail-closed where they depend on the affected world.

4. **Cleanup errors can leave restored files marked as committed. Fixture.** [commit](../Sources/MikroKhoros/ProductTransactions.swift) writes a committed manifest, removes the transaction directory, then sets `finished`. If cleanup fails, a caller such as [runLegacy](../Sources/MikroKhorosServices/ApplicationComposition.swift) can enter rollback even though recovery treats that marker as committed. A macOS fixture held the product lock and changed two test files through that boundary. The control committed both. Temporarily preventing removal of the test backups caused rollback to restore both old values. The marker remained committed. Also denying the second target's directory a write during rollback left one old and one new value. After restoring permissions, `recoverPending` rejected both cases with `a committed product transaction failed integrity validation`. Test both sides of the marker and retain a recoverable decision through cleanup.

5. **The Web profile disclosure contract is inconsistent. Reproduced.** [Security](security.md#loopback-browser-boundary) and [design](design.md#20-mikrokhoros-web) describe exclusions for paths, profiles and environment references. [The agent projection](../Sources/MikroKhorosServices/WebProjections.swift) deliberately returns a bounded working directory, credential environment variable **name** and validated endpoint for form reopening. [The existing test](../Tests/MikroKhorosTests/WebCurrentValueTests.swift) requires this. A release process with two unassigned synthetic agents returned all three fields across the two rows of `GET /api/v1/agents` before either editor was opened. The environment name was invented and unset, and the endpoint was a placeholder. No credential value was used or observed. Decide which fields should appear in the list versus the selected editor and test that JSON boundary.

## P2 · Establish one authoritative execution path

6. **The documented module boundary does not describe the executable. Code.** The [design](design.md#2-canonical-object-layers) assigns cross-store writes to Application. In practice [CLIKit](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) constructs stores and writes world and Inventory records. [WorldRuntime](../Sources/MikroKhoros/WorldPersistence.swift) also coordinates Inventory, WorldStore and commits. Many paths do use transactions. The problem is that target selection and rollback responsibilities have several owners. Trace create, delete, move and assignment operations separately before moving logic.

7. **There are two distinct event and persistence models. Code.** The executable uses [WorldDocument, WorldRuntime and WorldEvent](../Sources/MikroKhoros/WorldPersistence.swift). The modular path uses [WorldAggregate and WorldReducer](../Sources/MikroKhorosWorld/World.swift) and [WorldEnvelopeRepository](../Sources/MikroKhorosPersistence/Persistence.swift). The [modular replay test](../Tests/MikroKhorosArchitectureTests/WorldReplayPersistenceTests.swift) exercises the latter. Passing it alone says nothing about compatibility with an exported CLI journal. Add a cross-path fixture for materialization, movement, custody and replay, or explicitly separate the supported formats.

8. **The two transaction APIs provide different guarantees. Code.** The [modular coordinator](../Sources/MikroKhorosPersistence/Persistence.swift) updates an in-memory state enum and delegates durability to the embedding host, as [its migration API](../Sources/MikroKhorosPersistence/SchemaMigration.swift) acknowledges. The [runtime transaction](../Sources/MikroKhoros/ProductTransactions.swift) backs up files and recovers interrupted operations. A test of a state transition cannot establish durable rollback. Require an on-disk recovery test for each host that promises atomicity.

9. **A listing can initialize product authority. Reproduced.** With a fresh isolated root, `khoros inventory list` exited successfully and created 18 files, comprising Inventory, 15 package artifacts, the treasury authority and a treasury credential file. Repeating the command left the file count at 18. [The command startup sequence](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) invokes [bootstrap](../Sources/MikroKhorosServices/ProductBootstrap.swift) and resolves authority before dispatch. Initial seeding is deliberate. Its scope is surprising for a read or a reproducibility check. Specify which commands may initialize each resource and compare before/after file sets on empty and current products.

10. **A package download can block unrelated reads. Reproduced.** [Source installation](../Sources/MikroKhorosServices/ApplicationComposition.swift) awaits acquisition after taking the lock. The runner also awaits [library fetches](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) and [pending model work](../Sources/MikroKhorosCLIKit/KhorosCommandRunner.swift) on locked paths. A local fixture held the response for the repository’s lamp example. While `inventory install` waited, an unrelated `GET /api/v1/agents` went from 200 in 43 ms to 503 `product_busy` in 2.007 s. Releasing the response let installation finish successfully. The next read returned 200 in 27 ms. Library and model waits were inspected in code only. Verify an eventual commit against fresh state and authority.

11. **A store returned by a read can overwrite a later update. Fixture.** [PersistentProductApplicationSession](../Sources/MikroKhorosServices/PersistentProductApplicationSession.swift) returns stores and a runtime after its read context releases the lock. [InventoryStore](../Sources/MikroKhoros/Inventory.swift) and [AgentStore](../Sources/MikroKhoros/AgentStore.swift) are mutable reference types marked `@unchecked Sendable`. Comments constrain use but the type system does not enforce snapshot-only access. A deliberately incorrect library client retained two reads of an empty agent store, created Alpha in one and Beta in the other, then saved them under successive valid product locks and transactions. The second save replaced Alpha with Beta. This demonstrates a stale-write hazard in the library API. It does not show that a supported CLI or Web flow makes that mistake.

12. **Bounded first pages are easy to mistake for complete catalogs. Reproduced.** [Web projections](../Sources/MikroKhorosServices/WebProjections.swift) default to 256 agents, 512 sources, 64 templates and 128 components. Agents and sources carry totals, while [user template selection](../Sources/MikroKhorosServices/WebProjections.swift) takes a prefix and reports the returned row count. With 257 agents, the default agent projection returned `count = 257`, 256 rows and availability `ready`. Client search operates on returned records. Only the agent limit was exercised. Test the first item beyond every cap, including an exact target that exists outside the visible subset. Keep finite limits and expose completeness or continuation explicitly.

13. **Immediate listener restart can fail on this host. Reproduced.** The unmodified full suite and an isolated rerun both failed [the keep-alive restart test](../Tests/MikroKhorosTests/WebBackendTests.swift) with `portReleasing`. [The bind policy](../Sources/MikroKhorosWeb/WebServer.swift) bounds retries to two seconds. On a separate isolated rerun after the interface change, the listener's exact local port appeared in `TIME_WAIT` immediately and at five and eighteen seconds after failure. It had disappeared at 36 seconds. The [release process test](../Tests/MikroKhorosTests/WebProcessIntegrationTests.swift) independently failed cycle 2 after SIGINT with `web.port_releasing`. The two other process cases passed. Separate process shutdown, client close, OS port release and the promised restart window in a platform matrix. This observation does not establish the cause or justify changing the address reuse policy.

## P3 · Cost and test coverage

14. **The cost of a turn and of startup grows with retained history. Code.** [WorldStore.save](../Sources/MikroKhoros/WorldPersistence.swift) encodes the entire document before checking its byte budget. [The transaction](../Sources/MikroKhoros/ProductTransactions.swift) backs up prior target bytes and reads targets again on commit. [Product migration](../Sources/MikroKhorosServices/ProductMigration.swift) retains validated world documents even when they are all current. Measure time, bytes and peak memory against both world count and journal length. No scaling benchmark is claimed.

15. **Dependency guardrails exclude the main integration points. Code.** [DependencyArchitectureTests](../Tests/MikroKhorosArchitectureTests/DependencyArchitectureTests.swift) covers nine targets, only immediate Swift files and simple import lines. It omits the facade, CLI, CLIKit, Web and Services. For example, [Services](../Sources/MikroKhorosServices/UserTemplateProductIntegration.swift) imports Domain and ObjectSDK transitively through other [package targets](../Package.swift). The local Swift build accepts this. Check the resolved target graph as well as recursive source imports before treating the diagram as enforced.

16. **Web behavior and its tests were out of sync. Reproduced.** Before redesign, 18 of 50 browser cases failed across the two engines. Nine scenarios failed twice. Long labels displaced actions, leaving a cell lost its detail before tab selection, and protocol errors lacked consistent headings. Other assertions expected a single action where several were valid, checked Overview text under Using, or matched obsolete empty-state copy. Swift tests also pinned exact CSS literals. The December interface and browser regression changes address these observed cases. Keep behavioral browser tests alongside host-side checks for routing, disclosure and controls.

17. **The browser has one shared change surface for many lifecycles. Code.** The starting client had 12,531 lines of JavaScript and 6,246 lines of CSS. [The browser client](../Sources/MikroKhorosWeb/Resources/app.js) owns navigation, refresh generation, command completion, bounded forms, destructive confirmation state, map navigation and object workspaces together. Size alone is not a defect. The risk is a stale response or visual change crossing a view boundary. Test direct entry, rapid view changes, offline recovery and cancelling a pending action independently.

18. **The CLI integration script requires removed commands. Reproduced.** `make test-cli` stops at [inventory package available](../scripts/test-cli.sh) with `command.removed` on the release executable. The script later uses `inventory folder create` and `inventory fork`. [CommandModel](../Sources/MikroKhorosCLIKit/CommandModel.swift) rejects the package and folder prefixes, and [the reference](cli-reference.md) now lists General and World source operations such as `inventory duplicate`. The [aggregate check](../Makefile) includes this script. Review the remaining steps against the catalog, then test equivalent outcomes with the current source, scope and exact-object interfaces. Later steps did not run.

## What to preserve

Keep the single command catalog, exact world and object IDs, the separation of General sources from concrete instances, the bounded object interface, explicit destructive confirmations, loopback-only serving and verification on replay.

**A small research control passed on the release executable.** Two unprofiled agents started at (0,0) and (2,0). The first dropped its Eye at (1,0). The second put its own Eye at (3,0), picked up the first Eye and moved north. When the first agent returned to (1,0), `pickup` correctly returned `pickup.empty`. The failed action added one event and one operation with no object mutation. After `doctor` and another process start, the original Eye ID still appeared exactly once, held by the second agent. This used explicit actions through `shell --action`. It verifies one recorded sequence and custody outcome. Repeating a model call can produce different decisions.

## Intermediate verification before the runtime repairs

| Local check | Outcome on macOS arm64 |
| --- | --- |
| `make preflight`, `make release`, release `make test-terminal` and `git diff --check` | Passed. The long Swift assertion was wrapped during the Web test update. |
| `make test` | 597 passed, three real-process cases skipped and one exact-port failure in the main XCTest target. All 41 architecture tests and two Swift Testing cases passed. |
| `make test-web-process` | Two cases passed. One exact-port case failed with multiple assertions after the second launch failed. See finding 13. |
| `make test-cli` | Stopped at the removed command in finding 18. |
| Playwright | 70 passed across Chromium and WebKit, including 20 executions of the ten new scenarios. The baseline was 32 of 50. Changes included corrections to obsolete assertions as well as UI fixes. |

## Baseline limits before repairs

The probes used macOS arm64 and Swift 6.4. The release build succeeded. The first preflight stopped at the existing long assertion in WebBackendTests. The original CLI and Web tests used synthetic or freshly initialized data. Linux, Windows, live provider behavior, large-scale runs and arbitrary crash points were not verified.
