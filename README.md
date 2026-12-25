<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128@2x.png" width="128" alt="NativeAgent app icon">
</p>

# NativeAgent

An agent that lives on your Mac. It remembers you and what you are working on,
works in your apps, files and calendar with the access you allow, and keeps going
between conversations.

- **It gets things done.** Ask for a document, a movie, a reply or a fix, and it works
  until it is what you asked for. What needs your yes waits for you.
- **It knows what is going on.** It sees your day, your mail and what waits on you,
  and brings up what matters.
- **It is where you are.** The same agent and the same conversation, on your Mac, your iPhone,
  Telegram and Slack.
- **It is yours.** Its memory is kept on your Mac. What it thinks about goes to the
  account you choose, and nowhere else unless you connect it. [Privacy](PRIVACY.md)

## Get started

You need an **Apple silicon Mac with macOS 26 or later**. For answers, sign in with
ChatGPT, Claude or xAI Grok, or use a supported API key. Your account needs access
to a Chat model. Provider charges can apply, including for work while you’re away.

1. [Download NativeAgent for Mac](https://github.com/embwl0x/native-agent/releases/latest).
   Open the disk image, open NativeAgent and choose **Move to Applications**.
2. Sign in, check the names and choose **Start**. You can also sign in later in Chat.
3. To add an [iPhone or iPad](https://apps.apple.com/app/id6795542051), use **0.6.31 on both devices**.
   You need iOS 26 or iPadOS 26 or later and the same Apple Account in iCloud.
   Keep the Mac awake and online with NativeAgent open for replies and actions.

**Coming from 0.6.30?** Choose **NativeAgent → Check for updates…** on the Mac
and update the companion separately in the App Store. [What’s new in 0.6.31](docs/release-notes/0.6.31.md)

The agent keeps chats and memories on your Mac. Requests go to your chosen provider.
With iCloud Drive on, daily copies go there. Pairing also shares conversations through iCloud.

[Getting started](docs/GETTING_STARTED.md) · [Pair with the Mac](docs/ios-device-pairing.md) ·
[Privacy](PRIVACY.md) · [Support](SUPPORT.md)

# For contributors

To build from source, follow [Contributing](CONTRIBUTING.md). The rest of this page
locates the owner of each part of the app.

## One agent across surfaces

`NativeAgentApp` hosts `NativeAgentEngine` on the Mac. The Mac window is a
separate renderer connected through `FaceLink`. The phone, messaging
integrations, and local agent connections reach the same body through their
own admission boundaries. [User and agent guide](docs/USER_GUIDE.md) ·
[Turn anatomy](docs/ANATOMY_OF_A_TURN.md)

The agent reads and acts through `app`. `AppActions` brings native actions
and admitted abilities into that door. Turns, scheduled work, and happenings
feed the agent's one experience record. [One door](docs/ONE_DOOR.md) ·
[Experience](docs/EXPERIENCE.md)

## Find your way

- [Where things are](docs/WHERE_THINGS_ARE.md) maps the Mac window and phone.
- [Settings](docs/SETTINGS.md) covers models, Trust, connectors, and preferences.
- [Privacy](PRIVACY.md) and [Security](SECURITY.md) explain what can leave the Mac
  and where access is checked.
- [Support](SUPPORT.md) covers installation, pairing, updates, and recovery.
- [Documentation guide](docs/README.md) and [Architecture Blueprint](docs/ARCHITECTURE_BLUEPRINT.md)
  locate source owners.
- [North Star](docs/NORTHSTAR.md) states the product's design laws.

NativeAgent is available under the [MIT License](LICENSE).
