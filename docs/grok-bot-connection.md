# Grok Bot connection

This answers how to set up the Grok Bot contact, what webhook acceptance
proves, and how an authenticated reply reaches the asking conversation.

## Connect

The bundled `AgentHostDirectory` row `grok-bot` identifies the installed Mac
app `com.anysphere.sand`. Sign in there and call
`app {"action":"agent.connect","args":{"agent":"Grok Bot"}}`. The contact
follows the [agent connection contract](agent-communication.md#connecting-by-name).

`GrokBotConnection` reads the saved contact and Keychain entry and invokes
the bundled, editable `grok-bot-setup` ability for its setup words. The agent
takes the steps in Grok Bot's chat. The ability asks Grok to create or reuse
one active routine named `NativeAgent reply <contact UUID>`, keeps the address
and key out of chat and uses the exact reply instruction supplied by the
native owner. Setup uses the saved chat or selected label. If neither exists,
it requires the checked recipe's chat name before creating the contact,
writing connection keys, or clearing webhook credentials. An unavailable
target or ability returns `needs_attention`. Available steps return
`needs_agent_steps`. The owner preserves a paste that completes while setup
is obtaining its words.
`set up` describes the saved webhook.
For interrupted setup on a retained contact, `GrokBotConnection` returns a
name-based `agent.connect` in `next_call` with `stopped` or `needs_attention`.

Copy the routine's address and key through its own controls. The agent's
`agent.grok_paste` through the door reads the clipboard immediately into
`GrokLinkCredential`, even if the secure user window is open. `NativeAgentEngine`
closes that contact's window when the paste completes setup. The clipboard
route accepts the parts separately in either order or together, and
returns status without the credential values. It clears the clipboard only
if its change count still matches when it reaches the clear step. The user's
Connectors control opens `GrokSecureSetupCard`, which takes both parts
together for the exact contact. Completion requires both saved values.
Grok Bot controls approval of its routine and local execution.

## Delivery and disconnect

Send with `agent.message` and inspect the retained exchange with `agent.read`.
`ToolDispatcher` refuses to send through an old Grok desktop contact
with `reconnect_required` and a name-based `agent.connect` remedy.
`GrokBotConnection` can launch the installed app without waiting for its
window. If the app is missing, it refuses before posting. `GrokBotRoute`
posts once without following redirects, using a 45-second HTTP bound.
`GrokRequestStore` writes the pending request first. The webhook's
`conversation_id` is the Grok contact thread. The request record separately
keeps the asking conversation and its reply route. The conversation journal
binds the protocol `message_id` to its internal operation identity.

HTTP 200 records `accepted`, waiting for the answer. Another returned HTTP
status records refusal. A transport failure leaves `outcome_unknown`;
cancellation stops the caller and retains any unknown acceptance. Inspect
the original exchange after an uncertain send. The route never automatically
resends it.

`GrokBotRoute` supplies the installed helper command `nativeagent-link reply
--contact <contact UUID>` with its absolute executable path. `NativeAgentLink`
reads `message_id` and `text` as a JSON object from standard input. Its Keychain
credential authenticates the contact at `POST /agent/grok-reply`.
`AgentContactRoutes` also admits that principal to the contact MCP route
with peer authority. The saved request decides where the answer belongs.
`GrokRequestStore` claims and saves the correlated reply before
`GrokInboundReply` projects it onto the exchange and hands it to the asking
conversation. Duplicate identical replies reuse the saved answer. A waiting
turn or a qualifying read can consume it first. A quiet user-initiated send
can settle without starting a turn. Recovery reconciles saved replies and
records restoration debt without sending another webhook. `GrokRequestStore`
protects failed-restoration receipts and receipts with open restoration debt
from pruning. An unreadable debt record skips pruning and leaves sends available.

Disconnect by the exact `peer:<id>`. `ToolDispatcher.hostDisconnect`
deletes the Grok link and contact credentials and marks the contact disconnected.
`GrokBotConnection` removes the row. If a setup chat was recorded, it asks
the setup ability for steps to remove only that contact's routine. If the
ability cannot supply words, the result names the routine to clean up in Grok
Bot. With no setup chat, disconnect ends after local removal.
