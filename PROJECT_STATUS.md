# NativeAgent Project Status

## What the checkout does

The resident agent runs inside the Mac app. The Mac window runs separately.
The iPhone can show saved readings while the Mac is unavailable. New requests wait for the Mac to receive and execute them. See [phone transport](docs/mobile_companion.md#transport-architecture).

| Area | What is available |
|---|---|
| Work | [Desk](docs/DESK.md) holds durable work. [Helpers](docs/session-conversations.md#helpers) have their own sessions. |
| Growth | Installed [parts](docs/skill_manifest_spec.md#the-one-form) run within their declared reach and current authority. |
| Web search | A configured SearXNG service takes the query. Otherwise the agent can use Chrome. With neither route, `no_search_route` points to Mac browser controls. See [route selection](docs/ARCHITECTURE_BLUEPRINT.md#change-an-action). |
| Models | A saved choice still needs [route admission](docs/INTERNAL_WORKINGS.md#provider-routing). Check the connected account and the model's offered capabilities. |
| Release | Mac reads [VERSION](VERSION), iPhone the [project manifest](iOS/NativeAgentMobile/project.yml). See [release setup](docs/release_setup.md). |

## What to verify in use

- For phone work compare the saved snapshot with the Mac's signed response to the new request.
- For a change in the world read [effect evidence](docs/ONE_DOOR.md#authority-and-receipts)
  from the owner. See [Senses](docs/SENSES.md) for Mac evidence.
- For a permission remedy check the inline card. For a pending approval check the
  [decision and execution receipts](docs/approval-schema.md) separately.

Trace a change with the [Blueprint](docs/ARCHITECTURE_BLUEPRINT.md#worked-routes).
Use the [documentation guide](docs/README.md) for other owner contracts and
[AGENTS.md](AGENTS.md) for checkout verification.
