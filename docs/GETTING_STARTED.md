# Getting started with NativeAgent

Start on an **Apple silicon Mac running macOS 26 or later**. The iPhone and iPad
app is optional. If you’re moving from another Mac, [bring your agent over](#bring-your-agent-to-another-mac)
before setting up a new one.

## Install on your Mac

[Download the Mac app](https://github.com/embwl0x/native-agent/releases/latest).
Open the disk image and open NativeAgent inside it. Choose **Move to Applications**.
If the shared folder isn’t writable, NativeAgent uses your own Applications folder.
An older copy goes to the Trash. If the same build or a newer one is there,
choose **Open installed copy**. For a source install, see [Contributing](../CONTRIBUTING.md).

Already installed? [Check the upgrade notes](release-notes/0.6.35.md#updating-from-0631).

## Set up Chat

1. Sign in with **ChatGPT**, **Claude** or **xAI Grok** in your browser.
   If NativeAgent offers a ChatGPT sign-in saved by Codex, choose **Use it** to
   share that account. **Other ways to connect** includes API keys and the
   Claude setup token from `claude setup-token` in Terminal.
2. You need access to a **Chat model**. If asked to choose, select one and
   press **Use this model**. To switch, open **Change Chat model**.
3. Check **What I start on my own**. Choose how often your agent can start
   work while you’re away, or choose **Off**. Your provider may charge for
   this work as well as replies. Check the names and press **Start**.

You can choose **Start without an account** and send your first question in Chat.
It waits there while you sign in. If the model list is empty, try **Read accounts again**
or choose **Start without Chat** and finish in [Providers](SETTINGS.md#mac--control--providers).

After the first chat or memory, NativeAgent backs up chats, memories and files monthly
if iCloud Drive is on. [What’s included and how to remove copies](../PRIVACY.md#icloud-and-phone-data)

## The first hour

Once Chat is ready, your agent says hello unless you spoke first. You can describe
the role and tone you want now or later. If you skipped that question, your agent can ask again when it checks your day.

If you see **My senses on this Mac**, choose **Review permissions** to go
through the requests or **Not now** to skip. The card shows what each
permission made available and whether you need to restart. Choose **Continue**
to resume an interrupted review. Change access in [Trust](SETTINGS.md#mac--control--trust).
Before granting **Full Mac**, read [Control your Mac](USER_GUIDE.md#control-your-mac).
It explains what your agent can do without asking and which macOS grants you need.

Your agent looks for an unanswered request or something to help with today.
If you choose **Not now**, that first look uses what’s already open and what
you’ve said.

Try attaching a meeting agenda in **Chat** and asking “What do I need to
prepare? Make me a checklist.” Select a line in the reply, open the shortcut
menu and choose **Ask about this**. Try “Which file should I read first?”

Open **Today** to see what needs your answer, what changed and what’s ahead.
When you return in the morning, Today leaves any draft or running reply in view.

## Add an iPhone or iPad

1. Get [NativeAgent from the App Store](https://apps.apple.com/app/id6795542051)
   on iOS 26 or iPadOS 26 or later. **Have an iPhone?** on the Mac permission
   card also has a code you can scan to open the Store page.
2. Use the same Apple Account for iCloud on both devices. Keep the Mac awake
   and online with NativeAgent open for pairing, replies and actions.
   [Chat can sync before you choose Pair](ios-device-pairing.md#connect).
3. Open **Pair with Mac** on the phone. Tap **Check for Mac** or **Connect**
   if needed. The phone shows a code while asking. If the request is waiting,
   open **Control → Connectors → iPhone** on the Mac. Choose **Pair** only
   if both groups of four characters match. [Pairing help](ios-device-pairing.md)

Open the checklist in the same chat on your phone. Select a line, choose
**Reply to selection**, then tap the voice key. Allow speech recognition and
microphone access if asked, then tap again. Speak when the phone is listening.
On an open line, each pause sends your words. Tap again to finish.
Once permissions are set, hold to ask one question and release to send.
[Voice and reading aloud](mobile_companion.md#the-voice-key)

## Bring your agent to another Mac

1. Finish work on the old Mac. In **Control → Trust → Your data → Copies of me**,
   choose **Back up now**. Wait for **in iCloud**. Keep the folder together.
2. Use the same iCloud Drive on the new Mac. In setup, check the Mac name and
   date and choose **Bring … here**. If setup is complete, open **Copies of me**,
   expand the other Mac’s folder and choose **Go back to this**. If the copy
   is still arriving, check iCloud Drive in Finder and return to setup.
3. Chats, memories, Desk work and files the agent keeps come over. Work in
   progress stays stopped. Each Mac keeps separate sign-ins, permissions and
   phone settings. Connect accounts, move outside projects separately and
   share their folders again. Tell the agent which helpers use the new paths.
4. [Move the phone connection](ios-device-pairing.md#move-to-another-mac) if you
   want the new Mac to answer. The two Macs can run scheduled helpers and watches
   independently. Changes don’t sync between Macs. If retiring the old Mac,
   turn off [launch at login](SETTINGS.md#launch-at-login) and quit NativeAgent there.

## If something doesn’t work

If setup says **I can't read setup yet**, choose **Try again**. **Start setup over**
sets the current personality aside in its history. For account, update or pairing
issues, see [Support](../SUPPORT.md).
