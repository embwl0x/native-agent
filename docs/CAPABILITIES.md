# NativeAgent capabilities

This map answers what the agent can ask the body to do and which owner
to inspect for a capability, requirement or receipt.

## Conversation and surfaces

`NativeAgentEngine` mounts the resident body. `MacChatTurnRuntime` admits
Mac chat, and `MacSyncEngine` accepts paired phone work. The Face draws the
body's checked projections. See [Internal Workings](INTERNAL_WORKINGS.md#6-one-agent-across-every-surface)
for ownership, [session conversations](session-conversations.md) for
conversation kinds, and the [mobile companion](mobile_companion.md) for
device requirements.

`AppActions` exposes `agent.message` and `agent.read` for saved contacts.
`AgentPeerStore` owns contacts and their grants. The
[agent conversation contract](agent-communication.md) describes the
transport choices and which result to expect.

## The door and parts

Start with `app {}`, read a page or use `find` to discover the relevant
action. `AppToolExecutor` resolves calls against `AppActions` and the
selected parts. The [door contract](ONE_DOOR.md) owns arguments, previews,
batching and authority. `Parts` and `OwnedProgramRunner` load and execute
authored parts under their declared reach. The [manifest](skill_manifest_spec.md)
owns the authoring form and admission. `AbilityStore` holds the selected
versions. `AppScriptRunner` hosts a script through `OwnedProgramRunner`
with the [script contract](ONE_DOOR.md#scripts).

## Mac, files and web

| Reach | Owning path |
|---|---|
| Look at or act on the Mac | `AppActions` declares the Mac reads and acts. `SwiftToolDispatcher` routes them to platform owners, and `MacControlGate` checks control. `BodyField` owns the [body joints](SENSES.md#body-joints). |
| Read and write files | `FileSystemActions` owns file access on the host. Scope and protected paths apply to the actual path. `SenseDoor` handles a selected file-kind view. |
| Read an existing app, site or file-kind view | `SenseDoor` resolves the [sense](SENSES.md#the-native-world). Its host validates callbacks against the source and invocation. |
| Read a web page | `ActionRuntime` uses `SwiftNativeResearchClient` for HTTP reading. When the admitted Chrome read supplies richer text, the result retains the HTTP reading and identifies the Chrome text. |
| Use the built-in browser | `SwiftNativeBrowserClient` owns the [operation and settlement](INTERNAL_WORKINGS.md#built-in-browser-operation-ownership). |
| Work with Chrome | `ChromeControlRuntime` owns the connection to the [Chrome extension](../Extensions/NativeAgentChrome/README.md). |
| Generate an image | `SwiftToolDispatcher` dispatches `image.generate` through its checked Work route. See [image generation](IMAGE_GENERATION.md) for provider controls and artifact receipts. |

`SwiftToolDispatcher` resolves relative `shell.run` and `shell.bash` working
directories in `NativeAgentWorkspaceRoot`. Name the source checkout explicitly
to run a shell there. With no directory supplied, `git.*` uses the verified
source checkout when present, otherwise the workspace. Git returns its `cwd`.

`FileSystemActions` returns exact bytes as base64 for `files.read` with
`raw:true`. Text windows and excerpts require valid UTF-8 and report
`invalid_utf8` for invalid bytes. `SwiftNativeMacControl` file write, move and trash
receipts report a completed mutation as `effects:occurred` and carry the
checked `readback` separately. `FileBytes` distinguishes absence from an
unavailable observation. Readback states are `matched`, `mismatched`,
`absent` and `unavailable`, with the cause and `verified:null` for an
unavailable read. A move checks both source and destination. The
[append observation](SENSES.md#append-observation) has its own receipt.

### Connected apps

`AppActions` resolves answered verbs from the admitted part inventory.
The shipped `native-mail`, `native-notes`, `native-messages`, `music`,
`music-library` and `native-chrome-history` parts declare their verbs in
their headers. Read the Connectors page for the connection and `find` the
action for the current arguments.

`MacIntegrationPermissionStore` bootstraps fresh-install grants only on a
missing store confirmed by `lstat` returning `ENOENT`. Symlinks, unreadable
entries and invalid saved state leave grants unavailable.

## Memory, knowledge, and learning

`SwiftNativeMemoryV2` owns kept facts, its recall service and review.
`SwiftNativeKnowledgeGraphIndexer` derives graph evidence from the record.
`NativeContextFlowRuntime` and `SwiftNativeTurnEngine` bring eligible
evidence into the turn. See the [memory map](MEMORY_SYSTEM_MAP.md).

`AdaptiveMemoryPromoter` and `MindMemoryJudgment` carry the settled exchange
into [one interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation).
`CognitiveSubstrate` and `OrganismKernel` supply the checked inner reading.
`MakeStudio` owns [versioned pieces](DESK.md#table-and-pieces) that can be
opened from the work they serve.

## Work, providers and Trust

`SwiftNativeDeskStore` holds [Desk work](DESK.md). `MyQueue` holds carried
intentions and `OneClock` delivers [scheduled work](AUTOMATED_SYSTEMS.md).
`SwiftNativeProviderRouting` owns the [checked routes](INTERNAL_WORKINGS.md#provider-routing)
for Chat, Work, and Memory and mind. `SwiftNativeTrustCenter` and
`SwiftNativeSecurityCenter` own the [authority checks](ONE_DOOR.md#authority-and-receipts).
An action's domain owner establishes what landed. Read its result together
with the [experience](EXPERIENCE.md) when work has an outstanding effect,
delivery or repair.
