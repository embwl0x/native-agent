# Security Policy

Report a vulnerability privately and find the owner of each security boundary.
Use the project's [private advisory form](https://github.com/embwl0x/native-agent/security/advisories/new).
The project handles reports on a best-effort basis.

## Authority and isolation

`NativeAgentEngine` holds the Mac runtime. `SwiftNativeSecurityCenter`
checks action authority and `MacIntegrationPermissionStore` supplies the
saved Mac integration switches. See the [authority contract](docs/ONE_DOOR.md#authority-and-receipts)
for cards, Trust, and action receipts.

| Boundary | Owner and contract |
| --- | --- |
| Local agent bridge | `ClaudeBridgeRuntime` publishes the operator discovery material separately from peer discovery. The listener uses loopback and protected routes check credentials. |
| Phone | `CloudKitDeviceTransport` carries signed device messages. `MacSyncActionRouter` uses `PairedPhoneStore` for device approval authority. |
| Mac apps and files | `SwiftNativeSecurityCenter` and the domain owners check admission. `FileSystemActions` fences sensitive data paths. macOS grants remain a separate decision. |

See the [threat model](docs/threat-model.md#trust-boundaries) for browser and
peer boundaries, [pairing](docs/ios-device-pairing.md#approval-authority) for
phone signatures, and the [shell process boundary](docs/threat-model.md#shell-process-boundary)
for confinement. Loopback separates network reachability. Other processes
running as the same user can access whatever that account permits.

**Pause everything** is checked by `SwiftNativeSecurityCenter` during
non-chat Full Mac admission, including driven-agent launch.
`SwiftNativeTrustCenter` rechecks it for each Chrome effect, including the
enabled-switch path. `MemoryApprovalTransactions` checks it before
classification and again under the Trust lock before staging or
automatically applying memory kind backfill.

## Credentials

`ProviderAPIKeyStore` uses Keychain references for provider API keys.
`DeviceSecretKeychain` holds device pairing material. Credential owners
with file-backed storage have their own boundaries. Treat diagnostics,
exports, and backups as sensitive when sharing them.
[Secret storage](docs/threat-model.md#credential-ownership) · [Privacy](PRIVACY.md)
