# NativeAgent threat model

This answers where authority enters NativeAgent, which owners enforce
boundaries, and what remains exposed to an already trusted system or process.

## Trust boundaries

`NativeAgentEngine` composes the in-process Mac runtime. `TurnEngine`
serves admitted turns, and the model's [one door](ONE_DOOR.md) is `app`.
External words from peers, pages, tools or model responses supply data.
Authority comes from the admitted origin and the checked policy.

| Boundary | Enforcing owner |
|---|---|
| Mac and remote operator turns | `SecurityCenter` checks the origin and saved Full Mac policy. `TrustCenter` checks policy, and `ToolDispatcher` applies action admission and the applicable domain checks. |
| Connected peers | `AgentBridgePrincipal` resolves per-contact credentials. `PeerTurnEffectPolicy` and the [contact authority contract](agent-communication.md#identity-and-authority) govern their effects and steering. |
| Local runtime bridge | `ClaudeBridgeRuntime` publishes a private operator token and URL. The peer discovery document supplies only the URL. `BridgeCore` checks operator authentication, and `AgentContactRoutes` restricts peer methods. |
| Browser connector | `BrowserIPCServer` uses its own loopback address and token. |
| Phone | `MacSyncEngine`, `PairedPhoneStore` and the [signed approval contract](approval-schema.md) govern admission and response evidence. |
| Approval replay | `ApprovalInboxApprovedReplayVerifier` checks the exact approved call and its spend/effect record. Refer to [approval settlement](approval-schema.md#resolution-and-execution). |

Checked Trust and approval reads distinguish absent state from corrupt or
unreadable state. Approval is bound to the exact request. On return from a
card, dispatch checks current hard blocks before execution. Full Mac requires
admitted operator authority or the applicable checked peer grant. Its
permission-reset card remains required. For card timing and task scope, see
[authority at the door](ONE_DOOR.md#authority-and-receipts).

## Files and processes

`NativeAgentWorkspaceRoot` owns path resolution. `FileSystemActions` checks
the resolved file against the app's sensitive data paths, including credential
or authority files inside backup payloads. The raw file and Mac-control
mutation fences preserve protected system paths and owner-managed state.
`PartFileReads` additionally fences its protected credential paths after
checking declared reach. A path declaration grants a part reach to request
an operation; Trust and the domain decide the effect.

### Shell process boundary

`AuthoredToolEffects` recognizes literal certified shell reads.
`ToolDispatcher` executes them with fixed argv and the shared read-only
Git sandbox even under Full Mac. That sandbox
blocks writes, network access, Apple Events and reads of protected credential
stores. Other shell calls follow the saved builder posture. Strict mode keeps
workspace confinement. Developer Mode permits wider user-space writes with
its protected path floor. The explicit Full Mac shell mode with active Full
Mac, or the applicable sandbox-off setting, can omit the wrapper. The
ordinary child environment starts from `ManagedProcess`'s allowlist of
`HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, `PATH`,
`DOCKER_HOST` and `DOCKER_CONTEXT`. An explicit launch environment can supply
its own variables. The builder applies launch-specific additions.
`AppScriptRunner` routes JavaScript effects through the app action
gates.

## Credential ownership

| Material | Owner |
|---|---|
| Provider API keys | `ProviderAPIKeyStore`, with Keychain references |
| Anthropic direct sign-in | `NativeOAuthFlow` and `AnthropicOAuthTransport`, using `providers/anthropic_oauth_direct.json` |
| xAI OAuth | `XAIOAuthCredentialStore`, with token bytes in Keychain |
| Codex OAuth | `ChatGPTTransport` owns app-managed `codex_home/auth.json` under the data root and separately resolves the shared and command CLI credential paths. |
| Ability and Slack credentials | `Keyring` and `SlackCredentials`, respectively |
| Grok credentials | `GrokLinkCredential`, through the [protected contact setup](grok-bot-connection.md#connect) |
| Phone pairing | `PairingSecretManager` and the phone's `PairingStore` |

The xAI store records sign-out before removal. Launch reconciliation and authorized
credential writes or sign-out retries can finish interrupted cleanup. Credential
reads report pending sign-out as unavailable while the record remains.

`TurnSecretRedactor` supplies shared text recognition for output and receipts.
`NativeAgentSecretRedactor` supplies structured/runtime redaction.
[Secret insertion and redaction](skill_manifest_spec.md#secret-insertion-and-redaction)
owns the ability broker's credential flow and its limits.

## Residual exposure

A same-user process that can read the operator token can authenticate to that
loopback door. Root, compromised paired devices and the external providers
that carry signed traffic remain outside these application boundaries.
Prompt injection can shape model input. The authorization checks govern
whether a requested effect can run. Broad shell authority permits effects
within the authority actually granted by the user and macOS.
