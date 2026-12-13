# Getting started with NativeAgent

Install NativeAgent, connect a model account, and send a first message.
`OnboardingWizard` presents setup. `OnboardingClient` owns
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
controls, and `ProvidersFacade` owns the saved selection. The list holds the
models the connected accounts offer, the same list as in Providers. **Continue**
appears once Chat can begin: its account is connected and offers the chosen
model, or keeps a model chosen before that the account no longer lists, and setup
says so. If the list is empty or the accounts could not be read, choose **Skip
for now** and select a model later in Providers.
**Skip for now** lets the user finish without an account and
connect one later in Providers. The agent's first greeting waits until setup is
finished, the conversation is restored and Chat can begin, then arrives once,
when the last of those comes true or on the next launch, unless the user has
already sent a message in any conversation. If it cannot be sent, the window
says why.
[Providers](SETTINGS.md#mac--control--providers)

## Start a conversation

In the main window, open **Chat**. Enter a message in the composer and send it. `ChatView` submits through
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
If interrupted setup finds a file changed on the Mac since it began, it names the
file and offers **Start setup over**, which backs up the persona files first and
lists each backup and its folder on the names step.
If Chat needs an account, sign in there or use **Open Providers** to repair
one. For installation or pairing, see [Support](../SUPPORT.md).
To add a phone, use [Pair with the Mac](ios-device-pairing.md).
