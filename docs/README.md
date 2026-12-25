# Documentation guide

Find the document that answers a question about NativeAgent and the source
owner to start with when tracing a behavior. Git and [CHANGELOG](../CHANGELOG.md)
record changes.

## Start here

| Document | Answers |
|---|---|
| [README](../README.md) | What the app is, install, first run |
| [Project Status](../PROJECT_STATUS.md) | Where things stand: current contracts and limits |
| [Project Direction](PROJECT_DIRECTION.md) | The product's principles, each with the doc that owns it |
| [North Star](NORTHSTAR.md) | Product intent: one mind, no theater, flows like a body, the agent is the app; each clause's Reach, the line above what is built |
| [AGENTS.md](../AGENTS.md) | Rules for agents (and people) working on this repository |

## Using NativeAgent

| Document | Answers |
|---|---|
| [Getting started](GETTING_STARTED.md) | Install, connect a model, choose access, and start a conversation |
| [User and Agent Guide](USER_GUIDE.md) | Mac pages, work and memory, iPhone, and connected services |
| [Siri and notification actions](siri-notification-actions.md) | Named-agent shortcuts and Mac and phone notification actions |
| [Support](../SUPPORT.md) | Install, pairing, updates, troubleshooting |
| [Privacy](../PRIVACY.md), [Security](../SECURITY.md), [Threat model](threat-model.md) | What leaves the Mac, what is defended, what is not |
| [Data bounds](data-bounds.md) | What the app keeps, how long and how much (in the app: **Settings → This app → Show data limits**) |
| [Mobile companion](mobile_companion.md), [Pair with the Mac](ios-device-pairing.md), [Phone alerts](apns-push.md), [iOS sharing](ios-sharing.md) | Phone surfaces, signed transport, pairing, alerts, and the Share extension |
| [Settings](SETTINGS.md) | Mac and iPhone settings, model accounts, permissions, pairing, and data |
| [Where things are](WHERE_THINGS_ARE.md) | Window pages, chat controls, menus, shortcuts, and iPhone screens |

## What the agent is

| Document | Answers | Start in source |
|---|---|---|
| [The agent is the app](AGENT_IS_THE_APP.md) | What a part is and the law it lives by, the self and dreams the agent holds in mind, what the stem does, what a part can reach, and what moves the agent to think | `Parts`, `AbilityStore`, `MemoryStore` |
| [Subconscious](SUBCONSCIOUS.md) | How a happening is weighed, gathers and opens a thought; cares, moods, lived moments, what someone is counting on, and the feeling a turn opens with | `Attention`, `NativeCognitionRuntime`, `CognitiveSubstrate` |
| [Becoming](BECOMING.md) | How stances, traits and who the agent is with someone form, and how they fade | `CognitiveSubstrate` |
| [Rhythm](RHYTHM.md) | How the user's usual hours are learned, what a break from them is, and when a night is due | `NativeCognitionRuntime` |
| [Surprise](SURPRISE.md) | When an expectation may stand in for a thought, and how the agent learns from what it did not expect | `Expectation` |
| [Habits](HABITS.md) | How a handling is bound to a moment, how a lesson becomes the way an act is done, and how work that comes again meets what it took before | `Met`, `MyQueue` |
| [Organism](ORGANISM.md) | The body's state: what it feels, what it predicts, how it recovers | `OrganismKernel` |
| [Cognition wiring](COGNITION_WIRING.md) | What is read after a turn, by which call, and who writes each result | `NativeCognitionRuntime` |
| [Continuous cognitive substrate](CONTINUOUS_COGNITIVE_SUBSTRATE.md) | Which owner carries experience to the next turn, on one page | `CognitiveSubstrate` |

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
| [Experience](EXPERIENCE.md) | One experience record, domain-owned outcomes, delivery, and how a fault is read |
| [Personality evidence and controls](personality-ablation.md) | Turn evidence and the settings that change what reaches a turn |
| [Memory system map](MEMORY_SYSTEM_MAP.md), [What a good memory is](memory-quality.md) | Writing, correction, provenance and recall |
| [Canonical data paths](canonical_data_paths.md), [Runtime storage limits](runtime-storage-limits.md) | Where state lives and how it is bounded |
| [Automated systems](AUTOMATED_SYSTEMS.md) | The clock, background services and Doctor readings |
| [Subconscious](SUBCONSCIOUS.md), [Cognition wiring](COGNITION_WIRING.md), [Organism](ORGANISM.md) | Inner life, attention and checked thought words |
| [Continuous cognitive substrate](CONTINUOUS_COGNITIVE_SUBSTRATE.md) | Owner map from durable experience to the next turn |
| [Chrome surface](../Extensions/NativeAgentChrome/README.md), [Chrome protocol](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md) | Group-owned tabs, trusted text/key input, document-selected DOM/picture reads and effect/cleanup evidence |
| [Image generation](IMAGE_GENERATION.md) | Image requests, Work routing and artifact receipts |
| [Ability manifest](skill_manifest_spec.md) | Declaration, admission, execution, wakes, notebooks and faces for authored parts |
| [Approval action schema](approval-schema.md) | Signed phone requests and the Mac-owned decision and execution receipts |
| [Connector documentation pointers](example_manifests/) | Six JSON files pointing to [One Door](ONE_DOOR.md) for current action discovery |
| Document | Answers | Start in source |
|---|---|---|
| [Internal Workings](INTERNAL_WORKINGS.md) | Which owner answers for turns, context, memory, browser, providers and surfaces | `NativeAgentEngine` |
| [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) | What happens to one message from acceptance to settlement, and what the model is shown | `TurnAdmission`, `TurnRunner` |
| [Turn resilience](TURN_RESILIENCE.md) | What happens when a turn fails, a request is too large, the app quits or the turn program breaks | `TurnRunner` |
| [Stop](STOP.md) | What Stop cancels, and what settles all the same | `TurnRunner` |
| [Conversation context history](conversation-context-history.md) | What a turn carries of the conversation and of the agent's recent life, and how older words are reached | `SessionHistoryTail` |
| [Session conversations](session-conversations.md) | What kind a conversation is, who owns it, and where it is listed | `ConversationHistory` |
| [Memory system map](MEMORY_SYSTEM_MAP.md) | How a memory is made, corrected, recalled, shown to whom, and let go | `MemoryStore` |
| [What a good memory is](memory-quality.md) | What is worth keeping, and in what words | `MemoryStore` |
| [Personality evidence and controls](personality-ablation.md) | Which settings change what reaches a turn, and where a turn's evidence shows it | `MemoryStore` |
| [Experience](EXPERIENCE.md) | What the one record holds, who writes it, how something owed is delivered once, and how a fault is read | `ExperienceStore` |
| [Intentions](INTENTIONS.md) | What the agent has promised, is waiting for or pursues; when a step is ready; and the one clock | `MyQueue`, `OneClock` |
| [Desk vocabulary](DESK.md) | What a piece of work is called, its states, paging and waits | `DeskStore` |
| [Automated systems](AUTOMATED_SYSTEMS.md) | What runs unasked, on which clock or event, and what Doctor reads of it | `OneClock`, `PartWakeCoordinator` |
| [Canonical data paths](canonical_data_paths.md) | Where every kind of state lives, and what backup, restore and reset do with it | `PersistenceCore.defaultDataRoot` |
| [Runtime storage limits](runtime-storage-limits.md), [Data bounds](data-bounds.md) | What is kept how long and how large it may grow; the second is the page the app shows the user | The domain stores the pages name |
| [Architecture Blueprint](ARCHITECTURE_BLUEPRINT.md) | Which file owns what (tables generated from source, checked by `script/generate_architecture_blueprint.swift --check`) | Its tables |

## The agent's hands and doors

| Document | Answers | Start in source |
|---|---|---|
| [One door: the contract](ONE_DOOR.md) | Home, pages, items, actions, abilities and scripts, how they are found, and what a receipt proves | `AppToolExecutor`, `AppActions` |
| [Capabilities](CAPABILITIES.md) | What the agent can ask the body to do, and its limits | `NativeAgentEngine` |
| [Ability manifest](skill_manifest_spec.md) | How an ability, sense or turn program is declared, admitted, run, woken and shown | `Parts`, `OwnedProgramRunner` |
| [Senses](SENSES.md) | How a place becomes a readable page, and the helper's wire protocol | `HelperSenseRunner` |
| [Chrome surface](../Extensions/NativeAgentChrome/README.md), [Chrome protocol](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md) | How the agent reads and acts in Chrome | `ChromeControlRuntime` |
| [Agent conversations](agent-communication.md), [Grok Bot connection](grok-bot-connection.md) | How the agent talks with other agents, helpers and its own lines | `AppActions` |
| [Approval action schema](approval-schema.md) | How a tap or message becomes the Mac's decision, and which receipt proves it | `ApprovalExecution` |
| [Image generation](IMAGE_GENERATION.md) | How to ask for an image, and what comes back | `SwiftCodexImageGenerationClient` |
| [Protected credential path](JEV.md) | What guards the Jev credential | `MacControlSensitivePathFence` |
| [Face Link](../Modules/NativeAgentCore/FACE_LINK.md) | How the window and the body speak to each other | `FaceFeedSource`, `FaceActRouter`, `BodyFaceConnection` |
| [Connector documentation pointers](example_manifests/) | Nothing of their own: each points to One Door | |

`docs/designs/` holds the laws behind larger pieces: attention, always on, the body's reflexes, one
running program, the window, HUD, living views and Mac control. The public copy leaves the folder out.

## Working on a release

- [Contributing](../CONTRIBUTING.md) covers development and privacy.
- [Release setup](release_setup.md) covers Mac signing, notarization and distribution (`script/release_github.sh`).
- [App Store submission kit](app_store_submission.md) holds iPhone store material; `script/ios_release.sh` makes the archive.
- [Release notes](release-notes/) hold per-version notes, bundled into the app for "what changed".

The [public export script](../script/make_public_export.sh) excludes
`docs/HANDOFF_CURRENT.md`, `docs/designs/`, `docs/history/`, `docs/build_plans/` and other private material. It regenerates and checks
the Blueprint against the scrubbed source.

## Research and history

| Document | For |
|---|---|
| [Design research](research/): [Memory](research/MEMORY_RESEARCH.md), [Personality](research/PERSONALITY_RESEARCH.md), [Practice](research/PRACTICE_RESEARCH.md), [Noticing](research/NOTICING_RESEARCH.md), [World](research/WORLD_RESEARCH.md) | Dated design research; implementation claims defer to current source maps and code |
| History and plans (private maintainer archive) | What was planned, built and checked when; never current contracts or a work queue |

## Files the app or scripts read

Do not move or rename these without updating their readers:

- `data-bounds.md`, `IMAGE_GENERATION.md` and `release-notes/*.md` — bundled by `project.yml`
  resource declarations and `script/lib/stamp_bundle.sh` before signing; read by Settings, the
  `image.generate` guide reference and the update note.
- `Resources/prompts/*.md` — per-job policies, copied beside `Resources/abilities` by `project.yml`.
  `completionPolicy` in `LLMCompatibilityPrompt.swift` reads named `<!-- section -->` / `<!-- end -->`
  blocks and fills positional `%@` slots once; a missing file or section, or a mismatched slot, fails explicitly.
- `Resources/abilities/*.js` — bundled part seeds, installed by `NativeAgentEngine` through `AbilityStore`.
- `ARCHITECTURE_BLUEPRINT.md` — the source map's folders and policy declarations
  read by `script/generate_architecture_blueprint.swift --check`, which the public export runs; `script/check_timer_inventory.swift` reads its production roots.
- `HANDOFF_CURRENT.md`, `designs/`, `history/` and `build_plans/` — private maintainer notes, stripped by
  `script/make_public_export.sh`. `HANDOFF_CURRENT.md` is what is true now and not stated elsewhere;
  `history/` and `build_plans/` are dated records, never a work queue.
