# NativeAgentCore

Swift package for NativeAgent's core runtime owners. `Sources/NativeAgentApp` holds Mac app composition and platform adapters. `Sources/NativeAgentFace` owns the Mac window. Shared transport and the iOS app have separate targets.

Architecture doc: [`../../docs/ARCHITECTURE_BLUEPRINT.md`](../../docs/ARCHITECTURE_BLUEPRINT.md).

## Runtime ownership

NativeAgentCore runs inside `NativeAgent.app`, alongside app-owned composition and platform adapters.

## Modules

`Package.swift` declares nine libraries: NativeAgentCore, NativeAgentChromeRelayCore, PersistenceCore, SenseCore, DeskCore, MacNerves, ProviderRouting, MindCore and BodyRuntime. Their sources live under `Sources/`.

## Runtime status

NativeAgentCore is the live Swift runtime for `NativeAgent.app`. There is no
general-purpose agent daemon or runtime-selection attachment in the app
lifecycle. The app's authenticated loopback bridge is a live adapter for local
clients; external coding CLIs and programs held by resident abilities run in
separate processes. NativeAgent's own MCP door serves other agents.

Key ownership boundaries:

- **PersistenceCore** owns atomic JSON / JSONL file IO and file-lock helpers.
- **ChatTurnRuntime**, **ProviderRouting**, **MemoryV2**, **Context**, **TrustCenter**, and
  **ToolExecution** own chat turns, model routing, recall/writeback, policy, and
  tool dispatch in process.
- **BackgroundLoops**, **TriggerScheduler**, **DreamREMCycle**, and
  **BackgroundWork** run background work from the Swift app. Work admitted
  through `UnattendedWork` uses `PermissionLaw` admission. The engine assembles
  the Diagnostics page from the status and Doctor owners.
- **PersonaEngine** compiles the selected persona documents and surface guidance.
  **TrustCenter** owns capability-pack admission and the part-installation port.
- **ToolRegistry**,
  **Research**, **Connectors**, and **MacControl** serve their
  runtime surfaces directly from Swift modules and the shared data root.

## Validation runbook

From the repository root, `./script/install_app.sh` builds and installs the integrated Mac app. Check the changed behavior in that installed app.

## Recovery

Fix the failure at its owning Swift boundary and ship the corrected build.
Follow [NORTHSTAR](../../docs/NORTHSTAR.md): fix forward; no fallbacks or
rollbacks. Do not restore an external runtime or retired backend code.
