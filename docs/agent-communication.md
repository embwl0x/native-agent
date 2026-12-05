# Agent conversations

This answers how the agent connects to another agent, binds sends and replies
to an exchange, and brings a commissioned job back into the conversation.

## Every agent is itself

`AgentPeerStore` keeps contact identities, route configuration and observed
proof. A contact brings its own service identity and conversation. A helper
uses its `StandingBots` loop. The agent's own line uses its held turn in an
own-work session. [Session conversations](session-conversations.md) owns
the session kinds.

`AgentConversationSession` coordinates the conversation, and
`AgentConversationStore` keeps its retained exchanges, reply locators and
delivery evidence. A conversation label helps select the room; exact remote
IDs locate retained work. `ContactThread` owns the transcript bytes.
`AgentConversationContinuation` brings a returned answer to the asking
conversation, with recorded origin and steering on the admitted `Turn`.
The [experience record](EXPERIENCE.md) owns what happened and what remains
owed. The Face reads contact and transcript projections. Elsewhere follows
the [shared timeline's bounds and disclosure](EXPERIENCE.md#reading-the-agents-own-record).

## Agent-facing actions

Use the model's [one door](ONE_DOOR.md). `AppActions` publishes the contact
actions and `SwiftToolDispatcher` routes them.

| Action | Use |
|---|---|
| `agent.contacts` | `SwiftToolDispatcher` reads saved contacts and reuses observations. `details:true` expands the reading. When the user asks to find agents, `discover:true` refreshes discovery. `discover:"<name>"` checks saved matches first and discovers on a miss. `AgentDiscoverySession` can return a `recipe_draft` for an unrecognized host. |
| `agent.connect` | Connect or disconnect a named host or exact peer. See [Connecting by name](#connecting-by-name). |
| `agent.message` | Send `agent` and `text`, with a conversation label where supported. `wait_seconds` defaults to 20 and accepts 0–120 for a live lane; async routes return their retained receipt. |
| `agent.read` | Read an existing exchange, exact reply or job. A contact wait takes `wait_seconds` from 1 to 300 and accepts the contact, locator and details fields; history and listing filters use a separate read. |
| `agent.cancel` | Stop the named job or contact work through its route. Exact send IDs can withdraw held sends, and `clear_queue:true` also withdraws queued follow-ups. |
| `agent.reply` | A contact's connecting ability answers in that contact's conversation. `done:false` supplies progress. |
| `agent.jobs` | Read retained jobs and their return deliveries. |

Message receipts carry `message_facts` for the exact send. Each of `accepted`,
`reached`, and `read` reports its state, evidence boundary, and identity.
A saved local exchange or queue entry establishes acceptance. Recipient-side
evidence establishes reach, including the written tool response that releases
a held send. A correlated answer establishes read. Silence leaves the later
facts unknown. Use `message_facts.read_with` when it is present to inspect the
same retained exchange through `agent.read`. This read leaves the reply
available and makes no transport call.

### Outgoing files

`AgentMessageFiles` admits `files:[{path}]` on saved A2A routes without an
ability override. `SwiftToolDispatcher` reads the checked attachment bytes and
allows up to four regular files totaling 8 MiB. The A2A adapter sends inline
file parts. Missing, unreadable or refused attachments can block the whole
send before text leaves. The other contact send adapters accept text.

## Jobs

`AgentJobs` accepts `agent.job {agent,brief,instructions?,where?,reach?,done?,desk?}`.
It retains the commissioning turn's file-access ceiling and peer steering.
`AgentJobStore` owns job state, and the job's route owns start, stop and
completion. Another agent's job can use Codex, Claude Code, ACP or A2A when
the contact supplies that door. A repo job can allocate a worktree through
`BuilderWorktreeAllocator`. `AgentJobs` checks `where`, and each local launch
door checks its actual working directory at start and resume, including a saved
contact default when `where` is omitted. The checks refuse protected data and
credential paths, Git metadata directories and indeterminate Git discovery.
`JobDoors` checks requested write paths relative to the actual working directory.
Use `agent.read` for the report, check result and retained deliverable,
`agent.apply` for the gated merge, or `agent.discard` for a settled worktree.

`OwnLineDoor` admits `agent:"self"` with the brief as an arriving message
on the Chat surface. The line carries the commissioning limits and owns its
own-work session. `AgentJobs` accepts `instructions` only for `agent:"self"`.
That line accepts `done:{file}` or `done:{grep,in}` and refuses `where`,
`reach` and command checks. Several can run side by side. Its return is the agent's
own speech with its recorded authorship and sources. An external job's
report retains the contact's authorship. The commissioning conversation
receives the return through its recorded route. Only current-life work may
resume under the [restore law](canonical_data_paths.md#restore-law).

## Connecting by name

`AgentHostDirectory` reads known hosts and their aliases.
`AgentHostConnection` prepares a concrete host proposal, records the accepted
binding and verifies or removes its owned configuration. `AgentRecipeStore`
owns the connection recipe. `agent.connect` selects a name, a supplied endpoint
or a declared desktop route through `SwiftToolDispatcher`. Use the exact saved
`peer:<id>` when names are ambiguous or a contact is being disconnected
(`disconnect:true`). An `ability` ID on a saved contact selects a connecting
part; `ability:false` selects its built-in route. See [Grok Bot](grok-bot-connection.md)
for that contact's protected routine setup.

`agent.verify` performs the route's explicit checks without sending a
message. `AgentPeerStore` records observed inbound and outbound proof
separately. A configuration check describes setup, and a returned answer
supplies reply evidence.

### Honest states

`AgentConversationSession` keeps the send, returned receipt and reply under
their retained identities. A wait can end while the same exchange remains
open. A checked conversation read can report `execution: executed` and
`effect: none`. `AgentContactRoutes` reports `retrieval_result_class`,
`execution_result_class` and `execution_terminal` separately. Retrieval can
succeed for a task whose execution failed or was cancelled.
If a route lacks terminal evidence after dispatch, reopen the retained exchange
using the original IDs. Restart reconciliation reads the saved handle or
reports its cause without repeating an uncertain send.

`AgentConversationSession` distinguishes a stop still `stopping`, a reply
`stopped`, a wait `released` while the answer can still arrive, and
`cannot_stop`. A stop that acts reports `status: ok` with `effects: occurred`.
An empty stop reports `no_change`. The prior send's evidence stays under
`last_send_`.

`AgentConversationContinuation` reconciles retained answers and uses
`OneClock` for the next due read where the route needs one. It delivers
against the original asking scope. `AgentContactHealth` distinguishes a
confirmed no-send from an unresolved possible delivery. Use the failing
route's remedy when evidence remains unavailable.

### Identity and authority

`AgentBridgePrincipal` verifies a saved contact's credentials.
`PeerTrust` reads the user's current contact grant. Peer-authored arrivals
carry agent provenance into the shared engine, and `PeerTurnEffectPolicy`
checks peer-steered effects. An authenticated contact enabled in Trust →
Connected agents can carry the user's authority under current Trust and
domain gates. For the difference between **Just this** and **For this task**,
see [authority at the door](ONE_DOOR.md#authority-and-receipts).
`AgentJobs` carries an untrusted report's author into the receiving Ask
when its report, note or job-folder check is read. An own-line report carries
its recorded sources.

## Remote interoperability

`AgentContactRoutes` authenticates and routes local contacts.
`NativeAgentMCPWire` exposes the contact conversation methods, including
`agent_message`, `agent_reply` and `agent_desk`.
`AgentContactA2AEndpoint` serves A2A tasks for admitted contacts on A2A routes.
A verified request's session and request identities select retained results
for that caller. These contact routes share the agent's turn admission and
preserve peer authorship. See the [threat model](threat-model.md#trust-boundaries)
for operator and contact credential boundaries.

`AgentContactRoutes` serves `POST /agent/mcp` with the scoped contact bearer
in `Authorization`, `Accept: application/json, text/event-stream` and
`Content-Type: application/json`. It rejects missing contact authority with
HTTP 401, a foreign `Origin` with 403, other methods with 405, missing Accept
types with 406, and missing or non-JSON Content-Type with 415. If supplied,
`Origin` must match `http://127.0.0.1:<port>`. An optional
`MCP-Protocol-Version` outside `2025-11-25`, `2025-06-18` and `2025-03-26`
returns 400. `NativeAgentMCPWire` accepts one JSON-RPC 2.0 object up to
100,000 bytes. Requests need an ID. Its protocol errors include `-32700`
for an unreadable or oversized request, `-32600` for an invalid envelope,
`-32601` for an unsupported method and `-32602` for invalid parameters.

### Other agents connecting to the agent

`ClaudeBridgeRuntime` publishes local discovery. A connected client uses
its contact credential, opens or names a conversation and keeps the returned
session and request IDs. `NativeAgentLink` ships as `Contents/MacOS/nativeagent-link`
in the installed app. Use the generated connection environment with these forms.

```text
nativeagent-link message <text> [--session id] [--request id] [--contact id]
nativeagent-link reply --session id --request id [--offset n] [--artifact id] [--contact id]
nativeagent-link mcp
nativeagent-link contacts
```

The CLI `message` generates an omitted request ID and waits up to 25 seconds
before returning an enqueue acknowledgment for work still pending.
`NativeAgentMCPWire` requires the MCP `agent_message` caller to supply a
canonical UUID `request_id`. `mcp` relays newline-delimited JSON-RPC over
stdio. If the credential is revoked, `contacts` opens the installed app's
Connections page. Repair the existing connection and recover the original
request using both returned IDs.

#### The table

`AgentContactRoutes` admits `agent_desk {piece:"table"}` for a saved contact
with a table-capable door (`canReadTable`). The wider Desk reading requires
`AgentPeerContact.atTable`, derived from the user's `readsDesk` lever or
Trust. A piece read is scoped to a piece laid on an open item. The read
checks the current grant before returning its words and records the
contact's last act.

To change the standing board, the contact must be trusted. Its `do` can be
`put`, `cross` or `remove`. `AgentPeerStore` checks the contact under its
write lock. `SwiftToolDispatcher` signs marks with the contact's stable
identity, restricts edits and removal to its own elements, and allows a
trusted contact to cross an element placed by another hand. A cross on an
item card marks the card without closing the item. The contact can undo
only its own cross on an item card. [Desk](DESK.md) owns the board and item meanings.
