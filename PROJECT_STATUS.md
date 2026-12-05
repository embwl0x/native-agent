# NativeAgent Project Status

This page answers what the checkout implements, which owners to trace, and
where behavior depends on a live service or surface.

## What the checkout does

`NativeAgentEngine` runs in the Mac app. `TurnAdmission` connects chat ingress
to `SwiftNativeChatOrchestrationClient`. The same `Turn` reaches provider
requests, `AppToolExecutor` and settlement. `Attention` commits happenings to
`ExperienceStore` for `NativeCognitionRuntime`. Scheduled work reaches the
body through `OneClock` and authored behavior runs through `OwnedProgramRunner`.
The [Architecture Blueprint](docs/ARCHITECTURE_BLUEPRINT.md#high-level-flow)
follows those connections through the Face.

| Area | Current source |
|---|---|
| Work and helpers | `SwiftNativeDeskStore` holds Desk work. Find helper admission and execution in the [Architecture Blueprint](docs/ARCHITECTURE_BLUEPRINT.md#high-level-flow). See [Desk](docs/DESK.md) and [Session conversations](docs/session-conversations.md). |
| Growth | `AbilityStore` holds installed executable parts. `InstalledSkillInventory` reads built-in guidance from the persona. See the [part contract](docs/skill_manifest_spec.md#the-one-form). |
| Web search | `WebSearchRoutes` reads the configured SearXNG service. Missing setup returns `searxng_not_configured`. See [One Door](docs/ONE_DOOR.md#extending-the-agents-reach). |
| Mac presentation | `MainWindowContent` mounts the window shell. See [Where things are](docs/WHERE_THINGS_ARE.md) and [Face Link](Modules/NativeAgentCore/FACE_LINK.md). |
| iPhone | The companion's `ContentView` presents the phone's places. `iCloudBridge` sends signed requests to the Mac. See [Mobile companion](docs/mobile_companion.md#transport-architecture). |
| Release inputs | The Mac release reads [`VERSION`](VERSION). The iPhone marketing version is defined in [its project manifest](iOS/NativeAgentMobile/project.yml). See [Release setup](docs/release_setup.md) for signing and distribution. |

## What to verify in use

- For new phone work, the Mac must be available to receive and execute the
  request. The phone can display snapshots it already has. See
  [Mobile companion](docs/mobile_companion.md).
- For a change in the world, read the effect evidence on the receipt from
  its owner. See [Authority and receipts](docs/ONE_DOOR.md#authority-and-receipts)
  for the door and [Senses](docs/SENSES.md) for Mac evidence.
- For an unavailable permission or a pending approval, follow the
  [authority and card contract](docs/ONE_DOOR.md#authority-and-receipts).
  `AppActionEnvironment` handles a returned permission remedy.
  `InlineInteractionCoordinator` files inline permission cards.
  `NativeAgentChatApprovalFiler` files ordinary pending approvals in
  `SwiftNativeApprovalInbox`.

Use the [documentation guide](docs/README.md) for other owner contracts and
[AGENTS.md](AGENTS.md) for checkout verification.
