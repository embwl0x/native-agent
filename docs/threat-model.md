# NativeAgent threat model

Where authority enters, who enforces each boundary, and what stays exposed.

## Trust boundaries

Words from other agents, pages, tools and model replies are data. Authority comes from the admitted origin and the checked policy.

| Boundary | Enforcing owner |
|---|---|
| Turns of the user, on the Mac and remote | `SecurityCenter` checks the origin and the saved Full Mac policy, `TrustCenter` the policy, `ToolDispatcher` the action and its domain. |
| Other agents | `AgentBridgePrincipal` resolves each contact's credential; `PeerTurnEffectPolicy` and the [contact contract](agent-communication.md#identity-and-authority) govern what they set off. |
| Local runtime bridge | `ClaudeBridgeRuntime` publishes a private operator token and URL; the discovery document for other agents has only the URL. `BridgeCore` checks the operator, `AgentContactRoutes` limits the contacts' methods. |
| Browser connector | `BrowserIPCServer`, with its own loopback address and token. |
| Phone | [Chat sync and device approval](ios-device-pairing.md#connect) use different checks. `MacSyncActionRouter` checks `PairedPhoneStore` for [signed actions](approval-schema.md). |
| Approval replay | `ApprovalInboxApprovedReplayVerifier` checks the exact call and its spend record ([settlement](approval-schema.md#resolution-and-execution)). |

Trust and approval reads tell absent from corrupt. An approval is bound to the exact request, and the hard blocks are checked again when it comes
back. With admitted Full Mac authority, your agent can reset macOS privacy permissions without
asking again. See [authority and receipts](ONE_DOOR.md#authority-and-receipts) for the limits on that grant.

## Files and processes

`FileSystemActions` checks the resolved file against the app's sensitive paths, including those inside copies of the agent, a life being prepared
beside the data root and the lives set aside after going back. `PartFileReads` also fences protected credentials after a part's declared reach. A
declared path lets a part ask; Trust and the domain decide.

### Shell process boundary

Literal shell reads that `AuthoredToolEffects` recognizes run with fixed arguments in a read-only sandbox, even under Full Mac: no writes, no
network, no Apple Events, no protected credential stores. Every other shell call follows the saved posture: strict mode stays inside the
workspace, Developer Mode allows wider user-space writes above a floor of protected paths, and only the explicit Full Mac shell mode with active
Full Mac, or the sandbox-off setting, runs without the wrapper. Active Full Mac permits starting in a parent of a protected store, including the home folder.
The same command rules apply there. Protected stores themselves remain excluded as starting folders, and mutation checks still cover parents.

A child process starts from `ManagedProcess`'s allowlist (`HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, `PATH`,
`DOCKER_HOST`, `DOCKER_CONTEXT`) and what its launch adds. JavaScript effects go through the door (`AppScriptRunner`).

## Credential ownership

| Material | Owner |
|---|---|
| Provider API keys | `ProviderAPIKeyStore`, in Keychain |
| Anthropic direct sign-in | `NativeOAuthFlow` and `AnthropicOAuthTransport`, in `providers/anthropic_oauth_direct.json` |
| xAI OAuth | `XAIOAuthCredentialStore`, in Keychain; a sign-out is recorded before removal, and until it finishes the credential reads as unavailable |
| Codex OAuth | `ChatGPTTransport` looks first for `codex_home/auth.json` under the data root. Only when it’s absent and you’ve chosen [Use it](SETTINGS.md#mac--control--providers) can the app use an existing `~/.codex/auth.json`. Signing out withdraws consent and removes the app copy, leaving the shared sign-in alone. |
| Ability and Slack credentials | `Keyring` and `SlackCredentials` |
| Grok credentials | `GrokLinkCredential`, through the [protected setup](grok-bot-connection.md#connect) |
| Contact keys | `AgentPeerCredentials`, in Keychain; a key read since launch stays in memory while its saved date is the same |
| Phone pairing | `PairingSecret` on the Mac and `PairingStore` on the phone |

`TurnSecretRedactor` recognizes secrets in output and receipts, `NativeAgentSecretRedactor` in structured data.
[Secret insertion](skill_manifest_spec.md#secret-insertion-and-redaction) states the ability broker's flow and its limits.

## Residual exposure

A process of the same user that can read the operator token can use that loopback door. Root, a compromised paired device and the providers that
carry the traffic are outside these boundaries. Injected words can shape what a model asks for; the checks decide what runs, and a broad shell
grant permits what it says.
