# NativeAgentCore

[Package.swift](Package.swift) defines the runtime libraries under `Sources/`.
Use the [Blueprint](../../docs/ARCHITECTURE_BLUEPRINT.md#runtime-shape) for dependency
directions. Before moving a caller to a lower module, check [which Turn it receives](../../docs/ARCHITECTURE_BLUEPRINT.md#which-turn-to-construct)
and which readers that constructor installs.

The Mac app hosts the engine and platform adapters. The authenticated loopback bridge
serves local clients. Coding CLIs and programs held by resident abilities run in
separate processes. [Face Link](FACE_LINK.md) connects the independent window.

For installation and verification see the [working agreements](../../AGENTS.md#how-we-work).
