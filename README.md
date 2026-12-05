# NativeAgent

NativeAgent is a personal agent for Mac. This page explains where the agent runs,
how to install it, and where to find the owner of each part of the app.

<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128@2x.png" width="128" alt="NativeAgent app icon">
</p>

## Install and start

Download the Mac app from [GitHub Releases](https://github.com/embwl0x/native-agent/releases)
and follow [Getting started](docs/GETTING_STARTED.md) to connect a model and
start a conversation. For a source install, follow [Contributing](CONTRIBUTING.md).
For iPhone and iPad, follow [Pair with the Mac](docs/ios-device-pairing.md).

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
