# Phone alerts and optional APNS wakes

Which owner shows an alert, how to set up the optional direct wake, and what each receipt proves. An
alert needs the user's Apple Account, the pairing and the phone's notification permission; it needs
no Apple developer account and no provider key on the user's Mac. [Whether anything
rings](EXPERIENCE.md#known) is the experience record's.

## One renderer per event

`MacSyncMobileNotificationRelay` keeps an event's content and time before publishing it, so a retry
sends exactly what was kept. An alert is a signed letter in the conversation's zone, and beside it
the record iOS shows it from. The record says only what iOS shows and names the zone and the letter;
everything the phone acts on is read from the letter.

| Event | Record | Renderer |
| --- | --- | --- |
| Alerts, requested results included | `NANotification`, beside the letter | CloudKit's creation-only visible subscription (`direction == mac2ios`) |
| Everything else | The conversation's zone | Read after its place, woken by the zone's `bell` ([transport](device-sync.md#transport-architecture)) |

The creation subscription shows the alert even when iOS cannot run the app or the extension.
`PhoneAlert` renders the agent's name and the kind of news, count or reminder time before a
new letter is kept, when the Mac writes the visible record and when the phone prepares the alert.
Even with previews on, the diary, question, request, answer and any errors stay inside. Unknown
news says “I have something for you.” A retry keeps the original letter, including one saved by
an older Mac. The visible record and `NotificationService` each render independently of the
letter's title, subtitle and text.

The extension keeps the destination, pairing and send time together when it reads the letter.
If routing fails or time runs out, a tap keeps the event ID until the phone can check
the signed letter in the current pairing. A single Inbox item gets opening credit when its row
appears. An approval opens its Inbox card. A single answer's signed
letter names the saved message in its conversation. Several answers at once are one
alert with their number and lead to Inbox. A grouped alert keeps its delivery event ID and
omits the individual item ID. Its signed receipt confirms delivery of every linked update.
Each update stays unread until the user sees it or other evidence establishes what they know.
The Mac checks the retained letter before crediting a phone tap
to an item, including when an older phone reports opening a digest. Phone notification settings
and Focus govern the rest.

In the foreground, `NativeAgentNotificationDelegate` silences an alert for the conversation in
front or for the exact ask showing above the composer. Signed presence uses the same visible conversation.
A drawer covering Chat lets the alert through. A column beside Chat leaves it visible.
The phone handles each alert once. It is marked
handled when its signed receipt is accepted or its possible sending is saved, and one that failed is
tried at the next read under the same identity. [Notification actions](siri-notification-actions.md)

An alert goes when the user [knows](EXPERIENCE.md#known) what it told, and when its Inbox item was
put away or its approval decided. The Mac's letter (`KnownWord`) names the alerts, never a
conversation; `KnownAlerts` removes them when the app is in front, when iOS wakes it for the
letter's bell, or in `NotificationService` when the next alert arrives. iOS decides whether a
suspended app is woken and never wakes one the user swiped away, so an alert can stay until one of
those happens.

## Optional direct APNS configuration

`APNSSender` can send a background wake after the signed publication. Keep the signing key outside
the app bundle and provide a private `<dataRoot>/config/apns.json`:

```json
{
  "team_id": "YOUR_APPLE_TEAM_ID",
  "key_id": "YOUR_APNS_KEY_ID",
  "key_path": "/absolute/private/path/AuthKey_YOUR_APNS_KEY_ID.p8"
}
```

Optional `topic` and `environment` (`production` or `development`) restrict the registered targets;
otherwise the phone's registered bundle ID and environment are used. An absent file leaves direct
wakes off and is no error; an unreadable one or an invalid key reports its cause. The wake uses
background priority 5 and a content-available payload. A missing HTTP response leaves its outcome
unknown.

The sender reads and tries to save `apns_provider_token.json` beside the `.p8` key.
It needs read access to the key and write access to that directory to persist the token.
Keep both files private and out of reports.

A provider token is reused for 50 minutes. When APNS answers `TooManyProviderTokenUpdates`, the
sender saves a hold with that token and its signing identity, and reuses it up to 58 minutes after
issue, across a restart too.

## Delivery evidence

- Pairing readiness says the user has a CloudKit route. It proves no delivery.
- `PhoneAlerts` keeps three separate dated facts on the phone: this iPhone's permission to show
  alerts, and iCloud's registration for new messages and for visible alerts. Pages have none: they
  come while the app is open. **Settings → Connection → Alerts** shows each, and names the one that is missing with its remedy.
  One foreground opening per pairing checks all three. The first online path means ready.
  A returning connection or account retries failed registrations. These facts show whether
  an alert can reach the phone, never whether it was shown or seen.
- `MobileNotificationDeliveryReceipt` records the queued publication, the event and message IDs, the
  route, and any direct wake's outcome.
- A signed phone receipt confirms that the phone took the record, not that a banner was shown.
  Without it delivery stays unconfirmed. One older than 36 hours is history: the agent's own reading
  of the alert path goes back to unknown.
- Only looking at the phone proves a banner.

On the phone, **Settings → How I work → Diagnostics → Recent pushes** opens the receipts.

`CloudKitDeviceTransport` checks the whole shape of the subscription; if a save fails, only an exact
readback proves it repaired. Release setup checks the production CloudKit schema. [Release
setup](release_setup.md#device-sync) · [Pairing](ios-device-pairing.md)
