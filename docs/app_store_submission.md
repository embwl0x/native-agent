# NativeAgent Mobile App Store submission

Prepare the iPhone and iPad listing, review instructions, and signed archive.
The `NativeAgentMobileApp` uses the Mac agent over the paired transport.
Give review the exact compatible Mac build and the means to connect a provider.

## Listing draft

| Field | Draft |
| --- | --- |
| Name | NativeAgent |
| Subtitle | Your Mac agent, on iPhone |
| Promotional text | Continue conversations, follow work, and review requests from your NativeAgent Mac on iPhone or iPad. |
| Keywords | AI,assistant,Mac,companion,chat,memory,productivity,notifications |
| Primary category | Productivity |
| Copyright | [PUBLIC_COPYRIGHT_HOLDER_AND_YEAR] |

> Stay connected to the personal agent running on your Mac. Continue chat
> from iPhone or iPad, browse shared readings, review requests, and follow
> work on Table. Share text, links, images, and PDFs into Chat.
>
> Live work requires NativeAgent open on an awake Mac, the same Apple Account
> on both devices, and a connected AI provider on the Mac.

The build supplies the support and privacy URLs. Supply review contact
information, provider access instructions, and the exact Mac download URL
in App Store Connect. Use sample content in screenshots and review material.
`script/ios_release.sh` preflights the submission files in
`distribution/ios/metadata/en-US/`. Use the phone's **Table** label in
that listing and in screenshots. `ContentView` opens the `desk` page there.
[Support](https://nativeagent.app/support) · [Privacy](https://nativeagent.app/privacy)

## Permissions and capabilities

The mobile `project.yml` and target entitlements declare the permissions
below. Reconcile the declarations with the exact signed archive.

| Declaration | Source owner and purpose |
| --- | --- |
| Microphone and Speech | `VoiceInputController` and `TalkModeController` capture and recognize speech. |
| Camera and location when in use | `PhoneRequests` handles user-mediated photo and location requests. `PhonePlaces` saves locations. |
| Always location, Motion, Focus, Photos, and Media & Apple Music | `PhonePlaces` and `PhoneSenses` supply opted-in readings. Chat can attach selected media. [What the readings share](mobile_companion.md#where-the-user-is) |
| Production CloudKit and remote notifications | `CloudKitDeviceTransport` and `NativeAgentMobilePushDelegate` support paired messages and wakes. |
| Communication and time-sensitive notifications | Check `com.apple.developer.usernotifications.communication` and `com.apple.developer.usernotifications.time-sensitive` in the signed mobile app. `NotificationService` prepares the remote presentation. |
| Shared App Group | `SharedChatInbox` uses the App Group for Share handoffs. |

The mobile target also declares CloudDocuments and a ubiquitous key-value
store entitlement. The paired Mac message path is CloudKit.
[Transport architecture](mobile_companion.md#transport-architecture)

The bundled mobile privacy manifest declares no tracking and provides
required reasons for file timestamps and UserDefaults. The project declares
`ITSAppUsesNonExemptEncryption` as false. Complete the privacy, age-rating,
and export answers for the archive and its distribution. [Privacy policy](../PRIVACY.md)

## Review notes draft

> This companion uses the agent running in NativeAgent on Mac. Keep that
> Mac awake with NativeAgent open for live replies and actions.
>
> - Mac download: [PUBLIC_MAC_DOWNLOAD_URL]
> - Builds: [IOS_VERSION_AND_BUILD], [MAC_VERSION_AND_BUILD]
> - Provider setup: [REVIEW_PROVIDER_SETUP]
>
> Complete Mac setup and use the same Apple Account on both devices.
> On the phone, open **Pair with Mac** and choose **Connect** when the key is
> available. While it waits, open **Control → Connectors → iPhone** on the Mac,
> match both code groups, and choose **Pair**. Wait for confirmation, then send one
> message from the phone and read the reply in that conversation.

`PairingView` also exposes **Skip** when setup allows it. The shell opens
without pairing. Live requests still require the paired Mac.
[Pairing and confirmation](ios-device-pairing.md)

The Mac dependency raises a minimum-functionality question under Apple's
standalone-app guidance. The release owner records one path before
submission. Obtain an App Review position supporting the paired design, or
make the unpaired iOS experience independently useful while keeping the
agent runtime on the Mac. [App Review Guideline 4.2.3(i)](https://developer.apple.com/app-store/review/guidelines/#minimum-functionality)

## Archive and submission

From clean source, set `NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA` to the
production schema export. `./script/ios_release.sh --preflight` checks local
readiness and Apple account inputs. `./script/ios_release.sh --archive --export`
produces a signed archive and local export. The script distinguishes
local/source blockers (exit 2) from missing account material (exit 3).
Submission is a separate App Store Connect action.

`iOS/NativeAgentMobile/Config/CanonicalIdentifiers.xcconfig` owns the IDs.
Inspect the exact app and extension entitlements, the archive version/build,
and the embedded privacy manifest. Check that the Mac and phone resolve the
same production CloudKit container. Install both builds and verify pairing
and a chat round trip before claiming compatibility.
[Mac release setup](release_setup.md#device-sync) · [Share extension](ios-sharing.md)
