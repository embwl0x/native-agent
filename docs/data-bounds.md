# NativeAgent data limits

These limits apply separately. Archiving a chat keeps its transcript on the Mac.
Clearing a cache leaves the original chat, files you saved and earlier backups alone.
A cleanup age tells you when something can go. It may stay longer until cleanup runs.

## Chats, memory and approvals

- **Active chats.** The Mac aims to keep 200 unprotected conversations active. Older ones
  and chats empty for a day can go to the archive. A linked opening counts as activity in
  a work chat. Pins, the main conversation, chats tied to other services, protected contact
  chats and selected, open or running chats stay active. If messages are expected but the
  transcript is missing, empty or unreadable, the chat stays active with an explanation.
- **What your model receives.** Each request has room for up to 200,000 input tokens, or
  less if the model’s window minus space for its reply is smaller. Tokens are pieces of
  text or other input. When history no longer fits, your agent leaves out older whole
  exchanges in steps of about half a budget. This doesn’t erase them from your Mac.
- **Local copies for display.** The Mac window remembers the last rows it read for up to
  24 recent conversations. The live transcript cache aims for eight conversations and
  can hold more while they’re in use.
- **Memories.** There’s no count that forces an active memory into the archive. Separate
  working records default to 256 active items. The limit for related records is the active
  limit plus 14 times the daily reflection allowance plus 64. Ongoing concerns, standing
  views, saved thought and attention state, maintenance settings and outstanding reflection
  receipts have separate protection.
- **Approvals.** The Mac holds 300 approval records. It removes the oldest settled ones
  first. Requests still pending, waiting for a receipt or awaiting a report keep their
  place. If all places are protected, the Mac refuses a new request.
- **Inbox.** Open, unseen and unfiled matters stay available. The app also loads up to
  500 recent settled Inbox items and 500 other matters without an Inbox row. At launch
  those two lists look back 30 days. Older records can still exist.

## iPhone, iPad and iCloud

- **Reading offline.** You can read already synced conversations. The phone loads messages
  in pages of 80. That page size doesn’t limit stored history. Files, including the full text
  of some long messages, download separately. The phone keeps recent files for this pairing
  with a 200 MiB cleanup target. Archiving or deleting a chat on the Mac removes it from
  active sync as changes arrive. Unfinished sends can keep records there longer.
- **Waiting to send.** There’s no count limit on messages the phone holds until the Mac
  takes them. It remembers the last 64 message IDs it released. The Share sheet can hold
  20 waiting shares.
- **Requests and receipts.** Ordinary messages between the apps about actions and events
  have different rules from chat. The Mac can remove up to 100 of its own ordinary notices
  older than seven days per cleanup. Requests and open items are protected. Requests for a
  photo or location and withdrawals track pickup by the phones involved. Ordinary phone
  notices can go once handled. The Mac keeps a phone’s answer after handling it.
  Cleanup during later handling can remove it once the answer is older than seven days.
- **Places and phone senses.** The Mac keeps the newest 64 place events and up to 64 sense
  events. It favors each device’s latest setup and reading per source and first movement
  after known Mac input. The phone keeps the latest readings and up to 16 starts of movement
  today. The Mac also remembers when the phone last confirmed unchanged setup.
- **Monthly copies.** The Mac keeps the three newest monthly copies confirmed in iCloud Drive,
  pending uploads, requested copies and their parts. Surplus copies skip the Trash.
  Keep backup folders together.

## Activity, pictures and diagnostics on the Mac

- **Recorded activity.** In Control → Trust → Activity capture, choose 7, 14, 30 or 90 days.
  The default is 30. Older entries go at cleanup. Turning recording off leaves saved history.
  Use Delete all recorded activity to clear it. Earlier notes and chats remain.
- **Traces and receipts.** Detailed records can be up to 8 MiB each. Details older than
  seven days are eligible for cleanup when your agent is idle. The record of what happened
  can remain. The app also keeps the last saved context for each conversation.
- **Tool results and pictures.** Saved results keep up to 4 MiB of redacted text, or
  256 KiB for a script or ability read. Those results, pictures shown to a model and screen
  images shown in the Work pane are eligible for cleanup after seven days, checked when
  saving. Files attached to replies and versions saved in Make are separate.
- **Browser captures.** On a new save, the browser cache applies limits of seven days,
  128 MiB and 256 groups. One file can use 16 MiB and one group 32 MiB. Separate page
  screenshots have targets of seven days, 64 files and 64 MiB. The newest save is protected.
- **Logs.** Activity events and Telegram receipts each trim from over 5,000 entries to
  4,000 on the first append and at checks 128 appends apart. The window connection log
  rotates at 32 MiB and can keep one previous copy. Diagnostics for replies cut short
  keep the latest 100 text files on save.
