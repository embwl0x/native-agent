# NativeAgent data bounds

This answers which common stores have limits and what the app retains when
they fill. The limits belong to individual stores.

| Store | Limit and owner |
|---|---|
| Phone places | `PhonePlaceHistory` keeps the 64 newest place events. |
| Phone senses | `PhoneSenseHistory` keeps up to 64 events, protecting the latest setup and reading per source and the first movement after known Mac input. |
| Phone presence evidence | `PhonePlaceHistory` retains the newest 64 structurally valid place events. `PhoneSenseHistory` retains up to 64 sense events. |
| Active memory | `MemoryV2` defaults to 2,000 active rows. Its [memory retention policy](MEMORY_SYSTEM_MAP.md) governs archival and protection. |
| Approvals | `ApprovalInbox` applies the [approval retention policy](approval-schema.md#approval-receipts). |
| Hot conversations | `ChatSessionRetention` targets 200 unprotected hot sessions. Pins, the conversation anchor, mapped doors and protected contact sessions stay hot. Eligible conversations can move into the archive, each with its transcript or, when its row records zero messages, an empty one; a conversation whose index records messages but whose transcript is missing, empty or unreadable stays hot and owes `chat.archive` repair, for manual and automatic archival alike. |
| Streaming transcript tails | `TranscriptsFacade` targets eight cached boxes. Active and consumer-held boxes can keep the count above that target. |
| Model conversation replay | `ContextBudgetPolicy` and `SessionHistoryTail` apply the [conversation input budget](conversation-context-history.md#the-conversation-is-held). |
| Active cognitive nodes | `CognitiveConfiguration` defaults to 256. |
| Cognitive artifacts | `CognitiveSubstrate` budgets active-node limit + 14 × daily reflection-call budget + 64, using nonnegative inputs. |
| Traces, receipts and captures | See [runtime storage limits](runtime-storage-limits.md) for the experience horizon, failed maintenance after a committed detail write, `record.read` page bounds, result-file cleanup, partial disk accounting and each diagnostic rotation policy. |

`CognitiveSQLiteStore` exempts `care`, `care_migration`, `care_retired_migration`,
`standing_view`, `thought_seed`, `attention_landing`, the ablation setting and owed
`reflection_receipt` rows from pruning. Owed reflection receipts also bypass the bounded restore read.
Phone place ingress checks event timestamps against the current clock. History reads validate saved events independently of that clock.

`PhoneSenseHistory` protects the latest setup and observation per source and the first movement after Mac input when present.
