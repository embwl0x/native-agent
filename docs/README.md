# Documentation guide

Run [`script/show`](../script/show) with a name from the last column or a topic such as `queue waiting`.
For changes across owners, see the Blueprint. For releases, see the [Changelog](../CHANGELOG.md).

## Start here

| Document | Answers | Start in source |
|---|---|---|
| [README](../README.md) | What the app is, install, first run | `NativeAgentAppMain` |
| [Project Status](../PROJECT_STATUS.md) | Supported features and live checks | `NativeAgentEngine` |
| [Project Direction](PROJECT_DIRECTION.md) | Product principles and their owners | `Parts` |
| [North Star](NORTHSTAR.md) | Principles and the next Reach for each | `TurnProgram` |
| [AGENTS.md](../AGENTS.md) | Repository rules | `Turn` |

## Using NativeAgent

| Document | Answers | Start in source |
|---|---|---|
| [Getting started](GETTING_STARTED.md) | Install, choose a model and access, start Chat | `OnboardingWizard` |
| [User and Agent Guide](USER_GUIDE.md) | Mac and phone features and services | `MainWindowContent` |
| [Siri and notification actions](siri-notification-actions.md) | Shortcuts and notification replies | `QueryMemoryIntent` |
| [Support](../SUPPORT.md) | Install, pairing, updates, troubleshooting | `PairedMacClient` |
| [Privacy](../PRIVACY.md), [Security](../SECURITY.md), [Threat model](threat-model.md) | Data sharing and defenses | `SecurityCenter` |
| [Data bounds](data-bounds.md) | Retention by store | `ExperienceStore` |
| [Mobile companion](mobile_companion.md) | Phone chat and connection help | `ChatStore` |
| [Pair with the Mac](ios-device-pairing.md), [Phone alerts](apns-push.md), [iOS sharing](ios-sharing.md) | Pairing, notifications and the Share extension | `PairedMacClient`, `MobileNotificationActions`, `SharedChatInbox` |
| [Device sync](device-sync.md), [schema](../distribution/cloudkit/README.md) | Signed records, snapshots, pickup and delivery evidence | `MacSyncEngine`, `ZoneHand`, `PhoneHand` |
| [Settings](SETTINGS.md) | Accounts, permissions, pairing and data | `SettingsPresentation` |
| [Where things are](WHERE_THINGS_ARE.md) | Pages, controls, menus and shortcuts | `MainWindowContent` |

## What the agent is

| Document | Answers | Start in source |
|---|---|---|
| [The agent is the app](AGENT_IS_THE_APP.md) | Parts, the stem and the self | `Parts`, `AbilityStore`, `MemoryStore` |
| [Subconscious](SUBCONSCIOUS.md) | How events and feelings shape thoughts | `Attention`, `NativeCognitionRuntime`, `CognitiveSubstrate` |
| [Becoming](BECOMING.md) | How traits and relationships form and fade | `CognitiveSubstrate` |
| [Rhythm](RHYTHM.md) | Usual hours, exceptions and nights | `NativeCognitionRuntime` |
| [Surprise](SURPRISE.md) | When expectations replace thought and what surprises teach | `Expectation` |
| [Habits](HABITS.md) | Learning from repeated work | `Met`, `MyQueue` |
| [Organism](ORGANISM.md) | Body state, predictions and recovery | `OrganismKernel` |
| [Cognition wiring](COGNITION_WIRING.md) | After-turn reads, writes and continuity | `NativeCognitionRuntime` |

## Following a behavior

| Document | Answers | Start in source |
|---|---|---|
| [Internal Workings](INTERNAL_WORKINGS.md) | Context, operation recovery and provider routing | `NativeContextFlowConfiguration`, `BrowserClient`, `ProviderRouter` |
| [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) | One message from admission to settlement | `TurnAdmission`, `TurnRunner` |
| [Turn resilience](TURN_RESILIENCE.md) | Failed turns, oversized requests, restart and replay | `CallBound`, `TurnCheckpointWriter` |
| [Stop](STOP.md) | Cancellation and settlement | `ChatCancelFlag` |
| [Conversation context history](conversation-context-history.md) | Held history and reaching older words | `SessionHistoryTail` |
| [Session conversations](session-conversations.md) | Kinds, owners and listings | `SessionConversation` |
| [Memory system map](MEMORY_SYSTEM_MAP.md) | Writing, correction, disclosure and recall | `MemoryStore` |
| [Personality evidence and controls](personality-ablation.md) | Settings and turn evidence | `MemoryStore` |
| [Experience](EXPERIENCE.md) | Recording, delivery and fault evidence | `ExperienceStore` |
| [Intentions](INTENTIONS.md) | Promises, pursuits and timed steps | `MyQueue`, `OneClock` |
| [Desk vocabulary](DESK.md) | Work states, paging and waits | `DeskStore` |
| [Automated systems](AUTOMATED_SYSTEMS.md) | Wakes, clocks and Doctor | `OneClock`, `PartWakeCoordinator` |
| [Canonical data paths](canonical_data_paths.md) | Storage, backup, restore and reset | `defaultDataRoot` |
| [Runtime storage limits](runtime-storage-limits.md) | Enforcement by store | `JSONLPathOwnedCapPolicy` |
| [Architecture Blueprint](ARCHITECTURE_BLUEPRINT.md#worked-routes) | Source map and worked routes | `NativeAgentEnginePorts` |

## The agent's hands and doors

| Document | Answers | Start in source |
|---|---|---|
| [One Door](ONE_DOOR.md) | Discovery, calls, scripts and receipts | `AppToolExecutor`, `AppActions` |
| [Capabilities](CAPABILITIES.md) | Available actions and limits | `NativeAgentEngine` |
| [Ability manifest](skill_manifest_spec.md) | Declaring, admitting, running and showing parts | `Parts`, `OwnedProgramRunner` |
| [Senses](SENSES.md), [authoring](../Resources/Senses/AUTHORING.md), [kit](../Resources/Senses/INTEGRATION.md) | Readable pages and the helper protocol | `HelperSenseRunner` |
| [Chrome](../Extensions/NativeAgentChrome/README.md), [protocol](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md), [host](../Extensions/NativeAgentChrome/native-host/README.md), [manual fixtures](../script/manual-fixtures/README.md) | Chrome reads and acts | `ChromeControlRuntime` |
| [Agent conversations](agent-communication.md), [Grok Bot connection](grok-bot-connection.md) | Contacts, helpers and lines | `AgentConversationSession` |
| [Approval action schema](approval-schema.md) | Decisions and execution receipts | `ApprovalExecution` |
| [Image generation](IMAGE_GENERATION.md) | Requests and artifacts | `SwiftCodexImageGenerationClient` |
| [Face Link](../Modules/NativeAgentCore/FACE_LINK.md) | Window and body communication | `FaceFeedSource`, `FaceActRouter`, `BodyFaceConnection` |
| [Core](../Modules/NativeAgentCore/README.md), [Shared](../Modules/NativeAgentShared/README.md) | Module boundaries and shared waiting primitives | `NativeAgentEngine`, `ScopedWaiter` |

## Working on a release

| Document | Answers | Start in source |
|---|---|---|
| [Contributing](../CONTRIBUTING.md) | Development and privacy | `NativeAgentAppMain` |
| [Release setup](release_setup.md) | Mac signing, notarization and distribution | [`note_failure`](../script/release_github.sh) |
| [App Store submission](app_store_submission.md), [inputs](../distribution/ios/README.md) | iPhone store material and archive | [`check_privacy_manifest`](../script/ios_release.sh) |
| [Release notes](release-notes/) | What changed in each version. Only top-level version notes ship | `ChatUpdateNote` |

## Private designs

- `NativeCognitionRuntime` and `TurnProgram` — attention, running thoughts, one program, reflexes.
- `FaceView` and `FaceActRouter` — window, settings, renderer, living views.
- `HUDController`, `TranscriptReaderCore`, `MacFourVerbs` — HUD, chat, Mac control.

## Research and history

[Memory](research/MEMORY_RESEARCH.md), [Personality](research/PERSONALITY_RESEARCH.md),
[Practice](research/PRACTICE_RESEARCH.md), [Noticing](research/NOTICING_RESEARCH.md)
and [World](research/WORLD_RESEARCH.md) record dated design research included in the public export. Check implementation
claims against the source map and code.

## Files the app or scripts read

Update the readers before moving any of these files.

- `data-bounds.md`, `IMAGE_GENERATION.md` and `release-notes/*.md` — bundled by `project.yml`
  resource declarations and `script/lib/stamp_bundle.sh` before signing; read by Settings, the
  `image.generate` guide reference and the update note.
- `Resources/prompts/*.md` — per-job policies, copied beside `Resources/abilities` by `project.yml`.
  `completionPolicy` in `LLMCompatibilityPrompt.swift` reads named `<!-- section -->` / `<!-- end -->`
  blocks and fills positional `%@` slots once; a missing file or section, or a mismatched slot, fails explicitly.
- `Resources/abilities/*.js` — bundled part seeds, installed by `NativeAgentEngine` through `AbilityStore`.
- `ARCHITECTURE_BLUEPRINT.md` — the source map's folders and policy declarations
  read by `script/generate_architecture_blueprint.swift --check`, which the public export runs; `script/check_timer_inventory.swift` reads its production roots.
- `example_manifests/` — the Blueprint policy reads the Slack, Gmail, Google Calendar and Notion pointers for retired callback addresses. Discover actions through One Door.
- `script/make_public_export.sh` fills and checks the public Blueprint. It omits the maintainer’s
  `HANDOFF_CURRENT.md`, private designs and dated records in `history/` and `build_plans/`.
