# NativeAgent Privacy Policy

This policy explains what the official Mac and mobile apps store, what they
send to providers or other services, and how the user can remove their data.

**Effective date:** July 28, 2026

## What the project operator collects

The official apps do not include developer-operated analytics, advertising,
or cross-app tracking. NativeAgent does not sell personal information.
The project operator receives material a user voluntarily submits for support
and uses it to respond to that request.
Remove credentials, private conversations, and personal files before
sharing a report. [Support](SUPPORT.md#report-a-problem)

## Data on the Mac

`NativeAgentEngine` runs the agent on the Mac. The app can keep conversations
and attachments, persona and memory, approvals and work, preferences,
credentials, and operation records on the device. `ExperienceStore` owns
the experience record. Local diagnostics and receipts help the app report
outcomes and investigate failures. Use **Control → Trust → Privacy map** to
read the app's data inventory. `DoctorFacade` prepares diagnostic reports on
the Mac. The apps keep local diagnostics, receipts, and bounded runtime
telemetry on the user's devices unless the user chooses to share them with
the project operator. [Storage paths](docs/canonical_data_paths.md) ·
[Data limits](docs/data-bounds.md)

## Selected providers and connected services

When a turn uses a configured AI provider, `ProvidersFacade` supplies the
route. Requests go directly to the selected provider and can include
conversation words, selected context, attachments, and tool results.
The provider processes those data under its
own terms and privacy policy. Tools and connectors can also send operation
data to the selected service. Visiting a website can disclose ordinary
network and browser information to its operator.
[Turn request assembly](docs/ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)

The user can separately enable Mac activity recording and access to that
history for answers. `NativeAgentEngine` exposes the controls in
**Control → Trust → Activity capture**. macOS and iOS also supply their own
permissions for features that need them. [Settings and grants](docs/SETTINGS.md#mac--control--trust)

## iCloud and phone data

`CloudKitDeviceTransport` moves signed messages, projections, pairing
material, and receipts through the private database of the user's Apple
Account. `NativeAgentEngine` applies the shared secret policy to phone
projections and outgoing reply text before publication. The original Mac
transcript and copies already accepted by iCloud or the phone remain as
they were. [Phone projection](docs/EXPERIENCE.md#delivery-and-face) ·
[Mobile transport](docs/mobile_companion.md#transport-architecture) ·
[Secret storage](docs/threat-model.md#credential-ownership)

`PhonePlaces` and `PhoneSenses` publish opted-in observations to the paired
Mac. The Mac can also read setup state for disabled senses, including
permissions and missing steps, and can request saved place names and
switches, including disabled places. Relevant readings can reach its
selected AI provider.
`VoiceInputController` recognizes mobile dictation on the device and submits
recognized text. [Phone senses](docs/mobile_companion.md#where-the-user-is) ·
[Voice input](docs/mobile_companion.md#voice-notes)

Apple services can process push tokens and notification or Live Activity
payloads. Enabled notifications and Live Activities may display on a
locked device. [Phone alerts](docs/apns-push.md)

## Retention and deletion

Use **Forget this…** in Memories to remove a selected memory and copies that
differ only in case or whitespace. Forget hides matching proposals from review
and history and refuses new matches. Use **/clear** in Mac Chat and
confirm to clear that conversation's messages. Archiving a
conversation retains its data. Review the owning store's retention under
[Data limits](docs/data-bounds.md).

To remove Mac data, note the active data folder under **Control → Trust →
Privacy map**, then quit NativeAgent. Remove the app, that folder, and any
separate workspace files you want to delete. Keychain items, backups and
exports have separate locations.
For mobile local container data, remove the app. Apple's account and backup
controls govern retained iCloud and backup copies. Remove external records
or revoke connected credentials using the service that holds them.
[Storage paths](docs/canonical_data_paths.md) · [Find the active folder](docs/SETTINGS.md#where-is-my-data)

Connection repair reconciles phone delivery state for pairing.
[Repair connection](docs/ios-device-pairing.md#repair-connection)

## Security and privacy contact

The official apps use Apple platform protections and the access and approval
boundaries described in [Security](SECURITY.md). NativeAgent is a general
productivity tool and is not directed to children. Material policy changes
will be published in the project repository and release materials.

For privacy or security questions, use the project's
[private advisory form](https://github.com/embwl0x/native-agent/security/advisories/new).
The distribution project embeds the [official privacy URL](https://nativeagent.app/privacy).
