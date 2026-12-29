# NativeAgent internal workings

For the order of a turn see [Anatomy](ANATOMY_OF_A_TURN.md). These decisions
depend on the configuration and state the turn meets.

## What Fluid Context means across the system

`NativeContextFlowRuntime` is scoped to the data root.
`NativeContextFlowConfiguration` validates each present saved and environment
setting, including under an override and before onboarding. Public-safe mode
uses `off` before onboarding. Otherwise the environment choice takes
precedence over the saved choice, with `active` when both are absent.
An invalid setting makes `TurnEngine` fail request preparation
with `contextLoadFailed` and its cause.
The [turn anatomy](ANATOMY_OF_A_TURN.md#recall-unavailability) owns what a
turn can do with an unavailable reading.

`NativeContextFlowRuntime` prepares the packet from registered projections
and the current query. `ContextPreparation` leases an immutable published
generation for the turn. A failed source compilation excludes that source's
old atoms from new selections and expansions while healthy sources remain
usable. Existing leases keep their generation. `ContextSelector` selects
what fits. `MemoryContext` checks canonical scope and live Trust. See
[memory recall](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
and [senses](SENSES.md) for the source contracts.

## Operation recovery

Before ingress, `NativeAgentEngine` attempts recovery through both
`MacControlOperationStore` and `BrowserClient`. A failure blocks
new effects on that owner's path and leaves its cause available. Mac looks
and unrelated surfaces can still start. [Doctor](AUTOMATED_SYSTEMS.md#doctor)
reads both recovery states.

## Built-in browser operation ownership

`BrowserClient` owns browser operation state and its transition
outbox. An interrupted external outcome can stay unknown. A damaged operation
reports its own failure, and blocks starts if the store cannot establish
that the effect ended. Healthy rows remain readable. Cancelling an executing
run leaves it `cancel_pending` until settlement records its terminal receipt.
The motor view still expects terminal evidence during that interval.

`BrowserWindowController` holds each WebKit wait through the callback,
content-process termination, window closure or caller cancellation. A navigation interruption retires the
affected view and leaves uncertain effects marked as such. The next explicit
navigation can establish a new page. The Chrome extension has its own
[surface contract](../Extensions/NativeAgentChrome/README.md).

## Provider routing

`ProviderRouter` supplies the checked routing snapshot.
`ProviderRoutingSnapshot` selects a provider, model and controls on the
[model surface](SETTINGS.md#mac--control--providers) carried by the turn
(`Turn.modelSurface`, otherwise the conversation surface). Structured chat, a part’s lazy Chat call and
a resumed helper bind the admission `ProviderRouter.requireAdmittedRoute` returns.
Chat applies the requested service tier before validation. The admitted model's
catalog row says what that model can take (`ModelAdmission.Capabilities`:
context length, images, tool format, thinking levels). The model and adapter
must both accept pictures or native calls for the agent to send them. Models
without native tools use the same text protocol as the CLI adapters. A thought or return keeps the route checked
before the work was claimed, including its capabilities. A saved admission or
explicit request takes precedence over that check. A thought or helper that binds a route
without that check reads the same row through the listed first-party spelling
(OpenRouter matches exactly). Capabilities are outside the admission's equality and its saved form,
so a resumed turn reads them again. `ContextBudgetPolicy` takes the turn's window
from them, and the turn's own history fitting uses that window every round. Before dispatch, Google and DeepSeek check
the request's API key against routing's saved credential verdict, including for
parts that explicitly select a surface. Catalog rows stay typed through routing.
OpenRouter checks the key and its matching catalog together after any hold.
The current row checks availability, Think and any required native tools or pictures.
`ProviderSurfaceGroups` names
the shared Chat, Work, and Memory and mind choices. Dependent operations read the
admission or its failure. Independent groups can keep working.

DeepSeek uses the protected API-key entry and checks it against `GET /models`.
The built-in Flash and Pro descriptors supply fields missing from ID-only
lists. DeepSeek's stated context window, output ceiling, input modalities,
and thinking levels take precedence when present. Flash can take images and
Pro has text input according to the built-in descriptors. The admitted
model's catalog determines what the transport sends. When the requested output allowance would
consume the entire window, the request leaves the output length to DeepSeek and fitting reserves
no explicit output allowance. A provider default of
`none` turns thinking off. DeepSeek takes back the reasoning its
message holds and requires a `reasoning_content` field on every assistant row.
The shared encoder fills that field with an empty string when the message holds
none. See [the turn's request assembly](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled).

Cloud speech reads Chat's provider from `chatRouteProvider()` and uses that
provider's declared speech model.

### Model lists

`FirstPartyModelDiscovery` fetches the account's list, and `ModelCatalogCache`
binds publication to the credential that fetched it. A failed refresh keeps
the prior complete list for that credential with its failure evidence and fetch time.
The result of `provider.refresh` reports when the account and model list readback
completed. Account connection checks and provider answers supply separate evidence.
One checked list per route supplies picker and controls in a snapshot. Live first-party matches
prefer the exact ID, then a matching plain or dated name. Distinct dates stay separate. `FirstPartyModelCatalog` combines
provider limits with the build's effective contract. Without a complete
account list, `FirstPartyModelDiscovery` can describe shipped rows with
`offered:false`. See [Provider settings](SETTINGS.md#mac--control--providers)
for the picker behavior.

Saving a key starts discovery for that account. OpenRouter and Moonshot share the missing or
outdated list check on launch and when reading Providers. A blank Chat choice can take up a
connected account while the list is loading. Model validation applies once a model is named.
OpenRouter rows need text input and output, a positive window and readable controls. A partial list
offers its usable rows. An omitted saved choice stays selected, but sending waits for a refresh
to verify its controls. An unreadable or wholly
unusable list fails the refresh. Connection checks that read a model list use the provider’s decoder
for both draft and saved keys. An unreadable list fails the check. If saving a decoded list fails,
the check passes with a warning. Checking a draft key publishes neither a model list nor a saved verdict.

`ProviderRouter` validates Think against a catalog row for the
model. `ModelSlot` can retain a saved or inherited model on an unoffered
shipped row before the account lists it. A Fast-only save skips model
selection validation.

### OAuth token-response contract

`OAuthGrantOperations` requires a nonempty access token without whitespace
or control characters. It validates a refresh token when supplied and
requires one when the grant declares it mandatory. An optional expiry must
parse as finite positive seconds. For optional fields, JSON null means
omission. `OAuthTokenManager` serializes refresh by credential and checks the
saved state before committing the result.

<a id="6-one-agent-across-every-surface"></a>

## One agent across every surface

The [surface entry points](ARCHITECTURE_BLUEPRINT.md#high-level-flow) share the resident engine.
The [session](session-conversations.md#the-session-declares-its-kind) identifies the room.
[Attribution](ANATOMY_OF_A_TURN.md#2-the-user-message-becomes-durable) identifies the speaker.
