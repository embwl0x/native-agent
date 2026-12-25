# Grok Bot connection

How to set up the Grok Bot contact, what a webhook's acceptance proves, and how an answer finds the conversation that asked.

## Connect

Sign in to the Grok Bot Mac app (`com.anysphere.sand`) and call `app {"action":"agent.connect","args":{"agent":"Grok Bot"}}`
([connecting by name](agent-communication.md#connecting-by-name)).

`GrokBotConnection` returns `needs_agent_steps`, with the words of the editable `grok-bot-setup` ability. The agent takes those steps in Grok Bot's
chat: Grok creates or reuses one active routine named `NativeAgent reply <contact UUID>`, and its address and key never stand in chat. A new
contact needs the setup chat's name before anything is written. An interrupted setup returns the `agent.connect` that goes on in `next_call`.

The routine's own controls copy the address and the key. Then either:

- `agent.grok_paste` takes them from the clipboard into `GrokLinkCredential`, together or one at a time, answers without the values, and clears the
  clipboard if nothing else has been copied since; or
- the user pastes both in `GrokSecureSetupCard`, from Connectors.

Setup is done only with both saved. Whether Grok may run its routine is Grok Bot's own to decide.

## Delivery and disconnect

Send with `agent.message`, read with `agent.read`. `GrokRequestStore` saves the request first; `GrokBotRoute` then posts once, following no
redirects, within 45 seconds.

- HTTP 200 is `accepted`, waiting for the answer. Any other status is a refusal. A transport failure is `outcome_unknown`: look at the exchange, it is
  never sent again by itself.
- The answer comes through `nativeagent-link reply --contact <contact UUID>`, a JSON object with `message_id` and `text` on standard input,
  authenticated by the contact's Keychain credential at `POST /agent/grok-reply`. The saved request decides where it belongs, and an identical
  second one reuses the first.
- A settled conversation with a whole answer reads from the saved exchange after the request file is pruned. A missing
  request alone says nothing about delivery. A room or conversation read marks the answer seen only in the asking chat.
- A missing app is refused before posting. An older desktop contact is refused as `reconnect_required`.

Disconnect by the exact `peer:<id>`. The credentials and the contact go; if a setup chat was recorded, the agent gets the steps that remove that
contact's routine, or its name to clean up by hand.
