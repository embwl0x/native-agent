# NativeAgent Support

Find the supported install and pairing paths, investigate common problems,
and report a problem with the evidence the source owner needs.

## Install and update

For the Mac DMG and first conversation, follow
[Getting started](docs/GETTING_STARTED.md). Use iOS or iPadOS 26 or later
for the mobile app and a compatible Mac build for the phone link.
[Latest Mac release](https://github.com/embwl0x/native-agent/releases/latest) ·
[Pair with the Mac](docs/ios-device-pairing.md)

If macOS blocks a download, check its origin against the official Mac
release and verify the signed, notarized artifact using the
[release verification command](docs/release_setup.md#preflight-publication-and-verification).

Use **Control → Settings** to check for updates where the build supplies a
signed feed. `UpdateController` owns the Mac's Sparkle update state and
presentation through the Face. [Settings](docs/SETTINGS.md#mac--control--settings)

## Common problems

| Symptom | Where to look |
| --- | --- |
| Phone cannot reach the Mac | Keep the Mac awake with NativeAgent open. Use **Control → Connection** on the phone to check the connection and refresh. `MacBridgeClient` tracks evidence of Mac contact. [Pairing and repair](docs/ios-device-pairing.md) |
| Phone action is waiting | Keep the Mac awake, resolve any approval there, and follow the original request before repeating a consequential action. [Remote actions](docs/mobile_companion.md#remote-actions-and-snapshots) |
| Phone banner is missing | Check phone notification settings and Focus, then inspect publication and the phone's [Recent pushes](docs/apns-push.md#delivery-evidence). |
| Provider or connector refuses a request | Check the selected route in **Control → Providers** or the service under **Connectors**. `ProvidersFacade` owns the provider connection reading. [Settings](docs/SETTINGS.md) |
| A Mac permission is missing | Open **Control → Trust → macOS grants** and follow the grant's action. The grant and the app's Read/Write controls each govern access. [Trust](docs/SETTINGS.md#mac--control--trust) |
| Chrome is unavailable | Read the Chrome connection in **Control → Trust** and follow the extension's setup. [Chrome extension](Extensions/NativeAgentChrome/README.md) |

## Report a problem

Include the Mac app version and build, phone build if involved, OS version,
the steps leading to the problem, and the observed outcome. The Mac
`NativeAgentEngine` supplies Doctor through `DoctorFacade`. Settings'
**About** readout supplies build identity. Share only the relevant, redacted
details. [Bug or support issue](https://github.com/embwl0x/native-agent/issues/new/choose)

Use the [Security Policy](SECURITY.md) for private vulnerability reports.
For local removal and retained external copies, see
[Privacy and deletion](PRIVACY.md#retention-and-deletion).
