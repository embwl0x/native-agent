# NativeAgent data bounds

Which stores have limits, and what the app keeps when they fill. Each limit belongs to its own store.

| Store | Limit and owner |
|---|---|
| Phone places | `PhonePlaceHistory` keeps the 64 newest place events. |
| Phone senses | `PhoneSenseHistory` keeps up to 64 events, protecting the latest setup and reading per source and the first movement after known Mac input. The phone's own record holds the newest of each and at most 16 beginnings of today's movements. `mobile/sense-setup-check.json` beside them holds one fact: when the phone last found that setup unchanged. |
| Conversations on a phone | No limit on words: `ZoneStore` holds every conversation the Mac keeps, and what leaves the Mac leaves the phone. Files are fetched when opened. A letter from the phone goes once the Mac has handled it; one from the Mac is cleared after 7 days. |
| Messages a phone has not handed over | No limit. `ChatHeld` keeps each until the Mac has it, and the last 64 identities let go. |
| Active memory | Not bounded: none is archived for the number of others ([memory](MEMORY_SYSTEM_MAP.md#consolidation-and-hygiene)). |
| Approvals | `ApprovalInbox` applies the [approval retention policy](approval-schema.md#approval-receipts). |
| Hot conversations | `ChatSessionRetention` targets 200 unprotected hot sessions and says which are past their time (past those 200, or empty for a day). A work conversation with a linked opening counts as occupied even before the first local message. Pins, the conversation anchor, mapped doors, protected contact sessions, the selected conversation and one with a view still open or a turn running stay hot. The body archives the rest through the door the user's Archive uses, each with its transcript or, when its row records zero messages, an empty one; a conversation whose index records messages but whose transcript is missing, empty or unreadable stays hot and says why, for manual and automatic archival alike. |
| Streaming transcript tails | `TranscriptsFacade` targets eight cached boxes. Active and consumer-held boxes can keep the count above that target. |
| Model conversation replay | `ContextBudgetPolicy` and `SessionHistoryTail` apply the [conversation input budget](conversation-context-history.md#the-conversation-is-held). |
| Active cognitive nodes | `CognitiveConfiguration` defaults to 256. |
| Cognitive artifacts | `CognitiveSubstrate` budgets active-node limit + 14 × daily reflection-call budget + 64, using nonnegative inputs. |
| Traces, receipts and captures | See [runtime storage limits](runtime-storage-limits.md) for how long details, results, pictures, captures and logs stay. |

`CognitiveSQLiteStore` exempts `care`, `care_migration`, `care_retired_migration`,
`standing_view`, `thought_seed`, `attention_landing`, `night_cares`, the ablation setting and owed
`reflection_receipt` rows from pruning. Owed reflection receipts also bypass the bounded restore read.
Phone place ingress checks event timestamps against the current clock.
