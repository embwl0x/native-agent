# Documentation guide

Find the document that answers a question about NativeAgent and the source
owner to start with when tracing a behavior. Git and [CHANGELOG](../CHANGELOG.md)
record changes.

## Start here

| Document | Answers |
|---|---|
| [README](../README.md) | What the app is, install, first run |
| [Project Status](../PROJECT_STATUS.md) | Current source contracts and limits |
| [North Star](NORTHSTAR.md) | Product intent: one mind, no theater, flows like a body, the agent is the app; each clause's Reach, the line above what is built |
| [The agent is the app](AGENT_IS_THE_APP.md) | The current part, turn-program, wake and Face owners |
| [AGENTS.md](../AGENTS.md) | Rules for agents (and people) working on this repository |
| [README](../README.md) and [Getting started](GETTING_STARTED.md) | What to install, how to connect a model and how to start a conversation |
| [Project Status](../PROJECT_STATUS.md) | What the checkout implements and what depends on a live service or surface |
| [North Star](NORTHSTAR.md) and [The agent is the app](AGENT_IS_THE_APP.md) | The product's design and its laws |
| [AGENTS.md](../AGENTS.md) | How to work on the checkout and verify a change |
| [Architecture Blueprint](ARCHITECTURE_BLUEPRINT.md) | The path from a behavior to its owner, with source-owned tables |

## Using NativeAgent

| Document | Answers |
|---|---|
| [Getting started](GETTING_STARTED.md) | Install, connect a model, choose access, and start a conversation |
| [User and Agent Guide](USER_GUIDE.md) | Mac pages, work and memory, iPhone, and connected services |
| [Desk vocabulary](DESK.md) | Work handles, paging, waits on people and dependencies, and summaries |
| [Siri and notification actions](siri-notification-actions.md) | Named-agent shortcuts and Mac and phone notification actions |
| [Support](../SUPPORT.md) | Install, pairing, updates, troubleshooting |
| [Privacy](../PRIVACY.md), [Security](../SECURITY.md), [Threat model](threat-model.md) | What leaves the Mac, what is defended, what is not |
| [Data bounds](data-bounds.md) | Caps and retention (bundled in the app: **Settings → Show data limits**) |
| [Mobile companion](mobile_companion.md), [Pair with the Mac](ios-device-pairing.md), [Phone alerts](apns-push.md), [iOS sharing](ios-sharing.md) | Phone surfaces, signed transport, pairing, alerts, and the Share extension |
| [Agent conversations](agent-communication.md), [Grok Bot connection](grok-bot-connection.md) | Talking to other agents and peers |
| [Settings](SETTINGS.md) | Mac and iPhone settings, model accounts, permissions, pairing, and data |
| [Where things are](WHERE_THINGS_ARE.md) | Window pages, chat controls, menus, shortcuts, and iPhone screens |
| [User and Agent Guide](USER_GUIDE.md), [Settings](SETTINGS.md) and [Where things are](WHERE_THINGS_ARE.md) | How to use the app, configure it and find its controls |
| [Desk](DESK.md) | What a work item means and how it waits, moves and settles |
| [Siri and notification actions](siri-notification-actions.md) | How to reach the named agent and answer a system notification |
| [Support](../SUPPORT.md) | How to install, pair, update and troubleshoot |
| [Privacy](../PRIVACY.md), [Security](../SECURITY.md) and [Threat model](threat-model.md) | What data and authority cross a boundary |
| [Data bounds](data-bounds.md) | What state the app retains and for how long |
| [Mobile companion](mobile_companion.md), [iPhone approval pairing](ios-device-pairing.md), [APNs push](apns-push.md) and [iOS sharing](ios-sharing.md) | How the phone pairs, exchanges signed work and receives or shares content |
| [Agent conversations](agent-communication.md) and [Grok Bot connection](grok-bot-connection.md) | How to reach another agent and connect a peer |

## Following a behavior

| Document | For |
|---|---|
| [Internal Workings](INTERNAL_WORKINGS.md) | Turn, context, memory, browser, provider and surface ownership |
| [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) | One message from acceptance to settlement; optional CPU hearing cuts generation, arrivals withdraw unstarted proposals, running calls retain receipts |
| [Session conversations](session-conversations.md) | The row's declared kind, helper ownership and the shared user/peer/own-work questions |
| [Conversation context history](conversation-context-history.md) | Context sent once; conversation held to the input budget; older words reached |
| [Capabilities](CAPABILITIES.md) | What is implemented, with honest limits |
| [Architecture Blueprint](ARCHITECTURE_BLUEPRINT.md) | Source-owner map (checked by `script/generate_architecture_blueprint.swift --check`) |
| [Project Direction](PROJECT_DIRECTION.md) | Product principles and links to owning contracts |
| [One door: the contract](ONE_DOOR.md) | Home, pages, items, actions, abilities, scripts, and how to find pages and action results in plain words |
| [Turn resilience](TURN_RESILIENCE.md) | Turn failures, shared request measurement, input-budget fitting and retained result pointers |
| [Stop](STOP.md) | The Stop law: Stop cancels the work, never its settlement |
| [Senses](SENSES.md) | Native-world sense contract, helper wire protocol and source boundaries |
| [Experience](EXPERIENCE.md) | One experience record, domain-owned outcomes, delivery and repair obligations |
| [Personality evidence and controls](personality-ablation.md) | Turn evidence and the settings that change what reaches a turn |
| [Memory system map](MEMORY_SYSTEM_MAP.md), [What a good memory is](memory-quality.md) | Writing, correction, provenance and recall |
| [Canonical data paths](canonical_data_paths.md), [Runtime storage limits](runtime-storage-limits.md) | Where state lives and how it is bounded |
| [Automated systems](AUTOMATED_SYSTEMS.md) | The clock, background services and Doctor readings |
| [Subconscious](SUBCONSCIOUS.md), [Cognition wiring](COGNITION_WIRING.md), [Organism](ORGANISM.md) | Inner life, attention and checked thought words |
| [Continuous cognitive substrate](CONTINUOUS_COGNITIVE_SUBSTRATE.md) | Owner map from durable experience to the next turn |
| [Jev (retired)](JEV.md) | Retirement and legacy-data guidance |
| [Continuous cognitive substrate](CONTINUOUS_COGNITIVE_SUBSTRATE.md) | The substrate engineering boundaries |
| [Protected credential path](JEV.md) | The file-access owners for the Jev credential path |
| [Chrome surface](../Extensions/NativeAgentChrome/README.md), [Chrome protocol](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md) | Group-owned tabs, trusted text/key input, document-selected DOM/picture reads and effect/cleanup evidence |
| [Image generation](IMAGE_GENERATION.md) | Image requests, Work routing and artifact receipts |
| [Skill manifest spec](skill_manifest_spec.md), [example manifests](example_manifests/), [Approval schema](approval-schema.md) | Formats |
| [Image generation](IMAGE_GENERATION.md) | Specific integrations |
| [Ability manifest](skill_manifest_spec.md) | Declaration, admission, execution, wakes, notebooks and faces for authored parts |
| [Approval action schema](approval-schema.md) | Signed phone requests and the Mac-owned decision and execution receipts |
| [Connector documentation pointers](example_manifests/) | Six JSON files pointing to [One Door](ONE_DOOR.md) for current action discovery |
| Document | Start in source |
|---|---|
| [Internal Workings](INTERNAL_WORKINGS.md) and [Capabilities](CAPABILITIES.md) | `NativeAgentEngine` for composition. Use the blueprint for the type behind each capability. |
| [Anatomy of a Turn](ANATOMY_OF_A_TURN.md), [Turn resilience](TURN_RESILIENCE.md) and [Stop](STOP.md) | `TurnAdmission` for ingress and arrivals, `SwiftNativeChatOrchestrationClient` for execution and settlement |
| [Session conversations](session-conversations.md) and [Conversation context history](conversation-context-history.md) | `ConversationHistory` for exchange history and `SessionHistoryTail` for model replay |
| [One Door](ONE_DOOR.md) and [Approval schema](approval-schema.md) | `AppToolExecutor` and `AppActions` for the door, `ApprovalExecution` for approval effects |
| [Part manifest](skill_manifest_spec.md) and [Example manifests](example_manifests/) | `AbilityStore` for part storage, `Parts` for authored operations and `OwnedProgramRunner` for execution |
| [Senses](SENSES.md), [Chrome surface](../Extensions/NativeAgentChrome/README.md) and [Chrome protocol](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md) | `HelperSenseRunner` for registered senses and `ChromeControlRuntime` for Chrome control |
| [Experience](EXPERIENCE.md) and [Subconscious](SUBCONSCIOUS.md) | `ExperienceStore` for the record, `Attention` for happening intake and `NativeCognitionRuntime` for attention |
| [Organism](ORGANISM.md), [Cognition wiring](COGNITION_WIRING.md) and [Continuous cognitive substrate](CONTINUOUS_COGNITIVE_SUBSTRATE.md) | `OrganismKernel` for the body's state and `CognitiveSubstrate` for substrate state |
| [Intentions](INTENTIONS.md), [Habits](HABITS.md), [Rhythm](RHYTHM.md) and [Automated Systems](AUTOMATED_SYSTEMS.md) | `MyQueue` for intentions, `OneClock` for declared times and `EnginePartWake` for watched signals |
| [Face Link](../Modules/NativeAgentCore/FACE_LINK.md) | `FaceFeedSource`, `EngineFaceActs` and `BodyFaceConnection` for the Mac body and window boundary |
| [Memory system map](MEMORY_SYSTEM_MAP.md), [Memory quality](memory-quality.md) and [Personality ablation](personality-ablation.md) | `SwiftNativeMemoryV2` for durable memory and `SwiftNativePersonaEngine` for persona assembly |
| [Canonical data paths](canonical_data_paths.md) and [Runtime storage limits](runtime-storage-limits.md) | `PersistenceCore.defaultDataRoot` for data-root resolution and the named domain stores for retention |
| [Image generation](IMAGE_GENERATION.md) | `SwiftCodexImageGenerationClient` for the Codex image route |
| [Project Direction](PROJECT_DIRECTION.md) | Links from product principles to their owning contracts |

## Working on a release

- [Contributing](../CONTRIBUTING.md) covers development and privacy.
- [Release setup](release_setup.md) covers Mac signing, notarization and distribution.
- [App Store submission kit](app_store_submission.md) holds iPhone store material.

The [public export script](../script/make_public_export.sh) excludes
`docs/HANDOFF_CURRENT.md` and other private material. It regenerates and checks
the Blueprint against the scrubbed source.

## Files with app or script readers

Keep paths stable with their readers.

| Path | Reader |
|---|---|
| [Contributing](../CONTRIBUTING.md) | Development and privacy workflow |
| [Where to report work](agent_inbox/REPORTING.md) | Repository reporting rules and app receipt owners |
| [Release setup](release_setup.md), [Release migration](release-migration.md) | Signing, notarization, GitHub Releases, Sparkle |
| [Release setup](release_setup.md) | Signing, notarization, GitHub Releases, Sparkle |
| [Release notes](release-notes/) | Per-version notes (bundled into the app for "what changed") |
| [App Store submission kit](app_store_submission.md) | iPhone metadata drafts and review notes |

## Research and history

| Document | For |
|---|---|
| [Design research](research/): [Memory](research/MEMORY_RESEARCH.md), [Personality](research/PERSONALITY_RESEARCH.md), [Practice](research/PRACTICE_RESEARCH.md), [Noticing](research/NOTICING_RESEARCH.md), [World](research/WORLD_RESEARCH.md) | Dated design research; implementation claims defer to current source maps and code |
| History (private maintainer archive) | Dated plans, build records and lane handoffs; historical evidence, never current contracts or a work queue |
| Maintainer receipts and dated plans (private archive) | Archived source checks, compile/snapshot/editorial receipts and plans; never current owner maps or a work queue |

## Files the app or scripts read

Do not move or rename these without updating their readers:

- `data-bounds.md`, `IMAGE_GENERATION.md` and `release-notes/*.md` — bundled by `project.yml`
  resource declarations and its stamp phase before signing; read by Settings, the
  `image.generate` guide reference and the update note.
- `Resources/prompts/*.md` — per-job policies, including authored schema and image disclosure,
  copied beside `Resources/abilities` by `project.yml`. Existing completion
  owners supply typed evidence and retain their routes, budgets and settlement.
  `completionPolicy` in `LLMCompatibilityPrompt.swift` reads named
  `<!-- section -->` / `<!-- end -->` blocks and substitutes positional `%@`
  slots once; missing files, sections or mismatched slots fail explicitly.
  Serializers and the connection probe stay with their callers; courier
  and morning-brief parts retain their policies.
- `ARCHITECTURE_BLUEPRINT.md` — generated source coverage and policy declarations
  read by `script/generate_architecture_blueprint.swift --check`, which the public export runs.
- `HANDOFF_CURRENT.md`, `history/` and `build_plans/` — private maintainer notes, stripped by
  `script/make_public_export.sh`. `HANDOFF_CURRENT.md` is the current state (what is true
  now and not stated elsewhere, standing rulings); `history/` holds dated logs,
  archived execution handoffs and maintainer receipts.
  Remaining `build_plans/` files are dated plans and receipts, never a work queue.
| `docs/data-bounds.md` | `SettingsPresentation` opens the reference from the window bundle. `project.yml` packages it. |
| `docs/IMAGE_GENERATION.md` | `CodexImageGenerationHelp` names the guide and the Mac stamp phase packages it. |
| `docs/release-notes/*.md` | `ChatUpdateNote` reads bundled notes by version. `script/release.sh` uses the matching file for the release when present. |
| `Resources/prompts/*.md` | `completionPolicy` reads sections delimited by `<!-- section -->` (using the section name) and `<!-- end -->`. It substitutes positional `%@` slots once and throws for unreadable files, missing or repeated sections, mismatched slot counts or any other use of `%` in the template. `project.yml` copies the prompts with the app. |
| `Resources/abilities/*.js` | `NativeAgentEngine` installs bundled part seeds through `AbilityStore`. |
| `docs/ARCHITECTURE_BLUEPRINT.md` | `script/generate_architecture_blueprint.swift` reads the source map and its policy. `script/check_timer_inventory.swift` reads its production roots. |
