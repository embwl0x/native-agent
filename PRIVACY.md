# NativeAgent Privacy Policy

Your agent runs on your Mac. Requests go to your chosen AI provider. With
iCloud Drive on, the Mac also makes a backup there each month. [Chat sync](#pairing-and-sharing)
uses iCloud separately and can begin before you approve a device.

**Effective date:** July 28, 2026

## What the project operator collects

The official apps do not include developer-operated analytics, advertising,
or cross-app tracking. NativeAgent does not sell personal information.
The project operator receives material a user voluntarily submits for support
and uses it to respond to that request.
Remove credentials, private conversations, and personal files before
sharing a report. [Support](SUPPORT.md#report-a-problem)

## Data on the Mac

The Mac stores chats, attachments, memories, personality, approvals, work,
settings, credentials and records of what the agent did. Open **Control →
Trust → Your data → Privacy map** for the locations. Both apps keep local
diagnostics and delivery records. You decide what to share with the project
operator for support. [Storage paths](docs/canonical_data_paths.md) ·
[Data limits](docs/data-bounds.md)

## Selected providers and connected services

The Mac sends requests to the AI provider you choose. They can include chat
text, memories, selected passages, attachments, information from connected
apps and results of actions. This also applies to work the agent starts while
you’re away. Review **What I start on my own** in [Settings](docs/SETTINGS.md#my-inner-life).

With **Full Mac**, pictures of the screen or a window can reach the provider
unmasked, including visible passwords and private messages. Check any picture
attached by **What is this?** before sending. If you choose an OpenAI voice
on the Mac, OpenAI receives the text to speak.

Each provider processes requests under its own terms and privacy policy.
Tools and connectors can send data to the service you use. Visiting a website
can disclose network and browser information to the site operator.
[What a request includes](docs/ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)

### Mac activity and access

In **Control → Trust → Activity capture**, turning on **Record which apps you use** lets
your agent answer from that history under **Full Mac**, even if you left **Let me answer
from activity history** off. With a narrower standing, that switch decides whether your
agent can use recorded activity in answers. What it uses can reach your provider.

Turning off recording stops new recordings and history queries. Saved history stays until
cleanup or **Delete all recorded activity**. Earlier notes and chats remain. Without Full Mac,
stopping recording also stops new daily notes about the app in front and changes of document
or site. With activity access while you’re present, or with Full Mac, your agent can still read
the current window, document and browser tab. [Live readings](docs/SENSES.md#body-joints)

With read access, the agent follows changes to Calendar, Reminders, Mail,
Messages and shared folders. The Mac keeps digital fingerprints of items,
calendar and reminder text, and details of changes waiting for the agent.
Changes can reach your provider. Turn off **Read** for the source or remove
the folder’s read access in **Trust** to stop new readings.
[Granted sources](docs/SENSES.md#what-the-user-granted)

## iCloud and phone data

### Monthly copies in iCloud Drive

After the first chat or memory, the Mac makes monthly copies in **NativeAgent-Backups**
if iCloud Drive is on, even if you never pair a phone. Apple’s terms apply.
The project operator has no access to that folder. The copy includes chats,
memories, the agent’s work history and files. The app leaves out credential
stores, sign-ins, permissions, phone pairing, activity recordings and unsent drafts with their files.
Personal information you put in a chat or file can still be in the copy.

The Mac keeps the three newest uploaded monthly copies, pending uploads,
copies you request and their parts. It removes surplus copies directly.
Keep backup folders together. When you go back, drafts and their files stay
with you. The previous data stays beside the active folder on the Mac.

There’s no separate switch for monthly copies. Turning off iCloud Drive for this
Mac in System Settings stops them and affects other apps too. Earlier copies
remain until removed in Finder. [What a copy holds](docs/canonical_data_paths.md#a-copy-of-the-agent)

### Pairing and sharing

The apps use your Apple Account’s private iCloud database for keys, device
information, messages and receipts. **Chat sync can start before you choose Pair.**
Once a device with the shared key appears, the Mac can publish active conversations,
attachments and pages such as pending approvals. [Pair and Remove](docs/ios-device-pairing.md#connect)
control who can answer approvals. The Mac filters recognized secrets from outgoing
chat text while keeping the original on the Mac. Deletions reach iCloud and
the phone as changes sync. [Phone data](docs/device-sync.md#transport-architecture) ·
[Credentials](docs/threat-model.md#credential-ownership)

Your phone keeps local copies for reading and search, drafts and messages
waiting to go. Tapping **Send** in the Share sheet can send the selected
content and your note through iCloud without opening NativeAgent. A pending
share can go later when the app opens. [Sharing](docs/ios-sharing.md)

### Voice and notifications

The voice key uses on-device speech recognition. The phone briefly buffers
sound for recognition and saves the words as a message. It sends text to the
Mac without attaching a recording. Unsent words can remain on the phone.
The phone tells the Mac which chat you’re speaking in and how long each step took.
If playback stops early, your next message in that chat can include the last
phrase spoken and whether you interrupted. [Voice input](docs/mobile_companion.md#the-voice-key)

Apple services can process push tokens and notification content. When iOS
hides previews on a locked phone, the alert shows only its kind. The widget
keeps the kind of update, times, a link and a pairing fingerprint. The voice
Live Activity can show the agent’s name and the state of the microphone or
reply. [Phone alerts](docs/apns-push.md)

### Optional phone readings

In **Settings → Phone senses**, choose what to share. The Mac can see
setup and permission status even for disabled readings.
It can request saved place names and switches, including disabled ones.
Enabled **Places** share arrivals and departures by name. **Location**
separately shares the phone’s last known coordinates with the Mac. With
Location on, a photo you send can share where it was taken with the Mac and
your AI provider. You can also answer a one-time request for a photo or
your current location.

Other optional readings include motion, Focus status, battery, charging,
network type, audio output, song title and artist, and a count of today’s
visible photos. Readings can reach your selected AI provider. Turning off a
reading stops new observations. Earlier readings can remain on the Mac.
[Phone senses](docs/mobile_companion.md#where-the-user-is)

## Retention and deletion

Use **Forget…** in Memories to remove a memory and matching memories and
proposals, even if spacing or capitalization differs. To help prevent relearning,
the app keeps IDs, a date and fingerprints of the text. A numerical representation
can flag a close match. New forget records omit the words. Older records can
still contain them. Source chats, action records, exports and earlier backups
remain unchanged.

To clear a conversation’s messages, type **/clear** in Mac Chat and confirm.
Archiving keeps the conversation. [Data limits](docs/data-bounds.md)

### Take your data with you

- For a readable conversation, type **/export** in that Mac chat and choose a folder. Save any
  attachments you need separately.
- Ask the agent to export memories and settings. Move the resulting archive out of the
  data folder before removing the app. **Control → Trust → Your data → Privacy map** lists
  the contents. Chats and dreams are separate.
- To [move to another Mac](docs/canonical_data_paths.md#a-copy-of-the-agent), use **Copies of me →
  Back up now**. Check what was left out. Keep the whole backup folder together because a copy
  can use files from earlier copies.

### Remove the app and data

1. Note the active folder, workspace, connection folders and monthly copy location in **Privacy map**.
   Sign out in Providers, disconnect services and [remove paired devices](docs/ios-device-pairing.md).
   Leave a [shared Codex login](docs/threat-model.md#credential-ownership) in place.
   If you configured [direct APNS](docs/apns-push.md#optional-direct-apns-configuration),
   review the external signing key and token cache separately.
   Remove any browser extension you installed for the app. Check Keychain Access for remaining
   NativeAgent entries. Revoke access at each connected service where needed.
2. Quit the Mac app. Remove it from Login Items if listed. Move the app, the active data folder,
   and its siblings ending in ` Earlier` and `.next` to the Trash. Check separately stored exports,
   [connection files](docs/canonical_data_paths.md) and workspace files before removing them.
   A shared workspace or account can be in use elsewhere.
3. For the public Mac app, check `~/Library/Preferences`, `~/Library/Caches`, `~/Library/HTTPStorages`,
   `~/Library/WebKit` and `~/Library/Group Containers` for the app’s own entries under
   `io.github.embwl0x.nativeagent.mac`, its `.face` window and its `group.` prefix.
   If Chrome was connected, check `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nativeagent.chrome.json`
   for this installation. Keep anything belonging to a different installation.
4. In Finder, review **iCloud Drive → NativeAgent-Backups** for each Mac. Removing a folder there
   removes it for other synced Macs too. Delete the mobile app to remove its local container.
   Apple’s account and backup controls govern retained iCloud, paired-device and backup data.
   Connected services, other devices, the Trash and system backups can retain their own copies.

[Removing a device](docs/ios-device-pairing.md#approval-authority) doesn’t erase it. [Repair connection](docs/ios-device-pairing.md#repair-connection)
starts pairing again and leaves data on the Mac and in iCloud.

## Security and privacy contact

The official apps use Apple platform protections and the access and approval
boundaries described in [Security](SECURITY.md). NativeAgent is a general
productivity tool and is not directed to children. Material policy changes
will be published in the project repository and release materials.

For privacy or security questions, use the project's
[private advisory form](https://github.com/embwl0x/native-agent/security/advisories/new).
[Privacy policy on the web](https://nativeagent.app/privacy)
