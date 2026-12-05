# Getting started with NativeAgent

Install NativeAgent, connect a model account, and send a first message.
`OnboardingWizard` presents setup. `SwiftNativeOnboardingClient` owns
profile inspection and setup completion.

## Install on your Mac

Use macOS 26 or later for the Mac app. Open the published DMG, drag
NativeAgent to Applications, and open the installed app. For a source
install, use the workflow in [Contributing](../CONTRIBUTING.md).

## Set up your names and connect a provider

Enter the agent's name and your name in the setup window. Continue to the
provider step. Choose **Sign in with ChatGPT**, **Sign in with Claude**, or
**Sign in with xAI Grok** and finish in the browser. Use **Or use an API key →
Add key** for protected key entry. For a Claude CLI token, use
`claude setup-token` and paste the token into **More sign-in options → Or use a
setup token**, then choose **Save token**. An eligible Codex CLI sign-in can
be adopted with **Use it**.

If the model list is empty, choose **Read accounts again**. Open **Change Chat
model** if a default is already selected. Choose a **Chat model**, click
**Use this model**, then **Continue**. `OnboardingWizard` presents those
controls, and `ProvidersFacade` owns the saved selection. If your account is
connected and the list is still empty, choose **Continue** and select a
model later in Providers.
**Skip for now** lets the user finish without an account and
connect one later in Providers.
[Providers](SETTINGS.md#mac--control--providers)

## Start a conversation

In the main window, open **Together** in Simple view or **Chat** in Advanced
view. Enter a message in the composer and send it. `ChatView` submits through
the Face to the Mac body. The composer's model and thinking controls use the
shared Chat group. [Chat controls](WHERE_THINGS_ARE.md#chat) ·
[Chat routing](SETTINGS.md#mac--control--providers) · [Turn anatomy](ANATOMY_OF_A_TURN.md)

## Grant macOS access when you need it

Use **Control → Trust** to choose a standing. Use **macOS grants** in the same
page when a feature asks for system access. `NativeAgentEngine` supplies the
Trust page. The system grant and the app's policy each govern the action.
[Trust and macOS grants](SETTINGS.md#mac--control--trust)

## If something doesn’t work

If the Mac window reports **Couldn't read setup**, choose **Retry**.
If Chat needs an account, sign in there or use **Open Providers** to repair
one. For installation or pairing, see [Support](../SUPPORT.md).
To add a phone, use [Pair with the Mac](ios-device-pairing.md).
