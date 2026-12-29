# Security Policy

Report a vulnerability privately and find the owner of each security boundary.
Use the project's [private advisory form](https://github.com/embwl0x/native-agent/security/advisories/new).
The project handles reports on a best-effort basis.

## Authority and isolation

`NativeAgentEngine` holds the Mac runtime. `SecurityCenter`
checks action authority and `MacIntegrationPermissionStore` supplies the
saved Mac integration switches. See the [authority contract](docs/ONE_DOOR.md#authority-and-receipts)
for cards, Trust, and action receipts.

| Boundary | Owner and contract |
| --- | --- |
| Local agent bridge | `ClaudeBridgeRuntime` publishes the operator discovery material separately from peer discovery. The listener uses loopback and protected routes check credentials. |
| Phone | [Chat sync can start before Pair](docs/ios-device-pairing.md#connect). `MacSyncActionRouter` checks device authority separately for signed Inbox actions. |
| Mac apps and files | `SecurityCenter` and the domain owners check admission. `FileSystemActions` fences sensitive data paths. macOS grants remain a separate decision. |

See the [threat model](docs/threat-model.md#trust-boundaries) for browser and
peer boundaries, [pairing](docs/ios-device-pairing.md#approval-authority) for
phone signatures, and the [shell process boundary](docs/threat-model.md#shell-process-boundary)
for confinement. Loopback separates network reachability. Other processes
running as the same user can access whatever that account permits.

**Pause everything** is decided by `PermissionLaw.workRefusal` for door calls,
effect authority, and work admitted through `UnattendedWork`. Full Mac admission,
including driven-agent launch, and each Chrome effect use that law.
`MemoryApprovalTransactions` reads the Full Mac judgment before classification
and again under the Trust lock before staging or automatically applying memory
kind backfill.

## Credentials

`ProviderAPIKeyStore` uses Keychain references for provider API keys.
`DeviceSecretKeychain` holds device pairing material. Credential owners
with file-backed storage have their own boundaries. Treat diagnostics,
exports, and backups as sensitive when sharing them. Keep the [shared Codex
sign-in](docs/threat-model.md#credential-ownership) and any [direct APNS key and cached
token](docs/apns-push.md#optional-direct-apns-configuration) out of reports. Both can live outside the data folder.
[Secret storage](docs/threat-model.md#credential-ownership) · [Privacy](PRIVACY.md)
