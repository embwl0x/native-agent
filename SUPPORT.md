# NativeAgent Support

## Install and update

[NativeAgent for Mac](https://github.com/embwl0x/native-agent/releases/latest)
needs an Apple silicon Mac running macOS 26 or later. For replies, connect ChatGPT,
Claude, xAI Grok or a supported API key with access to a Chat model.
[First conversation](docs/GETTING_STARTED.md)

**Updating from 0.6.30?** Choose **NativeAgent → Check for updates…** on your Mac.
If you use the [iPhone or iPad app](https://apps.apple.com/app/id6795542051),
update it separately in the App Store. Use 0.6.31 on both devices. If only one
update is available, keep using Chat on the Mac and try pairing once both arrive.

The companion needs iOS 26 or iPadOS 26 or later and the same Apple Account in
iCloud as the Mac. Keep both devices online and the Mac awake with NativeAgent
open for pairing, replies and actions. You can still read chats already on the phone
without a connection.

If macOS blocks the download, check its origin against the official Mac release.
[How to verify the release](docs/release_setup.md#preflight-publication-and-verification)

## Common problems

| What you see | What to do |
| --- | --- |
| A question is waiting for an account | Sign in under the message or open **Control → Providers**. Check **Chat model**. For a saved account, choose **Test the connection**. |
| The phone can’t find the Mac | Check the iCloud account on both devices. On the Mac, open **Control → Connectors → iPhone** and choose **Check iCloud delivery**. On the phone, tap **Check for Mac**. |
| The phone shows a code but the Mac hasn’t replied | The phone shows its code while asking. Check both updates and the connection. If the phone says it couldn’t send, tap **Connect** again. If the request is waiting, choose **Pair** on the Mac only if both codes match. [Pairing help](docs/ios-device-pairing.md) |
| A message or decision is still waiting | Follow the step in Chat or **Settings → Connection**. If Chat offers **Get the Mac update**, open NativeAgent 0.6.31 on the awake, online Mac. Leave the saved message in place. Check the original request on the Mac before repeating an action. **Saved from an earlier pairing** stays with that pairing. [Moving Macs](docs/ios-device-pairing.md#move-to-another-mac) |
| Replies appear as text only | Check **Quiet mode** on the Mac. For text chats, turn on **Speak chat replies** on the phone. For speech, the Apple voice chosen on your Mac must also be installed on the phone. [Voice help](docs/mobile_companion.md#the-voice-key) |
| A phone alert is missing | Check notification settings and Focus, then look at [Recent pushes](docs/apns-push.md#delivery-evidence). |
| The agent can’t use a Mac app | Check **Control → Trust → macOS grants** and the app’s Read and Write controls. [Trust](docs/SETTINGS.md#mac--control--trust) · [Chrome setup](Extensions/NativeAgentChrome/README.md) |
| A service won’t connect | Check that service in **Control → Connectors**. [Settings](docs/SETTINGS.md#mac--control--connectors) |

## Report a problem

Include the steps, what happened, OS versions and the version and build of each app
involved. On the Mac, **Control → Settings → About → Copy build identity** copies
the build details. Check **Diagnostics** for relevant findings.

[Open a support issue](https://github.com/embwl0x/native-agent/issues/new/choose)
with private details removed. Leave out credentials, pairing codes, chat text and
personal files. Follow the [Security Policy](SECURITY.md) to report vulnerabilities
privately. [Privacy and deletion](PRIVACY.md#retention-and-deletion)
