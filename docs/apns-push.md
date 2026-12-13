# Phone alerts and optional APNS wakes

This page explains which owner displays an alert, how to configure optional
direct wakes, and what each receipt proves. The ordinary phone alert uses
CloudKit with the user's Apple Account, pairing, and phone notification
permission. Direct APNS credentials are optional for ordinary banners.

## One renderer per event

`MacSyncMobileNotificationRelay` retains an event's content and original time
before publishing a signed envelope. `CloudKitDeviceTransport` chooses the
record family from the envelope. Explicit replays must match the retained
publication and server record.

| Event | Record | Renderer |
| --- | --- | --- |
| Notifications, including requested results | `NANotification` | CloudKit's creation-only visible subscription |
| Other chat and control traffic | `NAChatMessage` | The matching consumer, with silent CloudKit wakeups |

The visible subscription uses `direction == mac2ios` on creation and
supplies the title, body, sound, and event identity. `NotificationService`
can enrich the system request from its exact record, including subtitle and
navigation metadata. It adds the cached communication sender and conversation
identity only when the record's pairing fingerprint matches the cached pairing.
Phone notification settings and Focus govern presentation.
The bridge marks a verified notification for this phone as handled once the
signed receipt is accepted or a possible submission is durably recorded in the
action ledger. The phone keeps failed handoffs for retry during full receive
drains, with the same receipt identity for each phone and event.
[Notification actions](siri-notification-actions.md)

`NativeAgentNotificationDelegate` suppresses foreground banner and sound
for an `icloud_chat_reply` alert that matches the visible chat session or the
visible, still-sessionless pending exchange by correlation ID.

## Optional direct APNS configuration

`APNSSender` can dispatch a background wake after the signed
publication. This is optional for ordinary alerts. Work Live Activity pushes
use a separate route and registration. Keep the signing key outside the app
bundle and provide a private `<dataRoot>/config/apns.json` when configuring
direct APNS.

```json
{
  "team_id": "YOUR_APPLE_TEAM_ID",
  "key_id": "YOUR_APNS_KEY_ID",
  "key_path": "/absolute/private/path/AuthKey_YOUR_APNS_KEY_ID.p8"
}
```

Optional `topic` and `environment` restrict registered targets. Otherwise
the sender uses the phone's registered bundle ID and environment.
Environment values are `production` and `development`. An absent file
leaves direct wakes unconfigured. An unreadable configuration or invalid
key reports its cause. Individual wake outcomes accompany the publication
receipt. The wake uses background priority 5 and a content-available
payload. A missing HTTP response leaves the wake outcome unknown.

When APNS rejects the current token with `TooManyProviderTokenUpdates`, the
sender saves the minting hold with that token and its signing identity. After
restart the same token can be reused during the hold, up to 58 minutes after
issue. Existing token files without a hold keep the normal 50-minute reuse limit.
If the hold write fails, sync reports the storage error and still handles the
APNS response as an explicit rejection. The sender keeps the hold in memory.

## Delivery evidence

- Pairing readiness says the user has an eligible CloudKit route.
- `MobileNotificationDeliveryReceipt` records the queued publication, event
  and message IDs, route, and optional APNS outcomes.
- A signed phone receipt confirms that the phone consumed the record.
  `OrganismKernel` uses delivery evidence in its notification reading.
  Missing evidence leaves delivery unconfirmed.
- Banner display requires observing the phone. APNS acceptance refers to the
  wake, and the publication receipt leaves display unverified.

On the phone, **Control → Advanced → Power user → Diagnostics → Recent
pushes** opens the receipts in `DiagnosticsView` when the Power user section
is published.

Release setup checks the production CloudKit schema. A published ordinary
alert and its signed receipt are separate observations from a matching banner
on the installed phone. `CloudKitDeviceTransport` verifies the complete
subscription shape. If a save fails, only an exact readback settles repair.
[Release setup](release_setup.md#device-sync) ·
[Pairing](ios-device-pairing.md)
