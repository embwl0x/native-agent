# NativeAgent data bounds

This answers which common stores have limits and what the app retains when
they fill. The limits belong to individual stores.

| Store | Limit and owner |
|---|---|
| Phone presence evidence | `PhonePlaceHistory` retains the 64 newest place events. `PhoneSenseHistory` retains up to 64 sense events, protecting the latest setup and observation per source and the first movement after Mac input when present. |
| Active memory | `MemoryV2` defaults to 2,000 active rows. Its [memory retention policy](MEMORY_SYSTEM_MAP.md) governs archival and protection. |
| Approvals | `SwiftNativeApprovalInbox` applies the [approval retention policy](approval-schema.md#approval-receipts). |
| Hot conversations | `ChatSessionRetention` targets 200 unprotected hot sessions. Pins, the conversation anchor, mapped doors and protected contact sessions stay hot. Eligible conversations can move into the archive. |
| Streaming transcript tails | `TranscriptsFacade` targets eight cached boxes. Active and consumer-held boxes can keep the count above that target. |
| Model conversation replay | `ContextBudgetPolicy` and `SessionHistoryTail` apply the [conversation input budget](conversation-context-history.md#the-conversation-is-held). |
| Active cognitive nodes | `CognitiveConfiguration` defaults to 256. |
| Cognitive artifacts | `CognitiveSubstrate` budgets active-node limit + 14 × daily reflection-call budget + 64, using nonnegative inputs. `CognitiveSQLiteStore` exempts `care`, `care_migration`, `care_retired_migration`, `standing_view`, `thought_seed`, `attention_landing` and owed `reflection_receipt` rows from pruning. Owed reflection receipts also bypass the bounded restore read. |
| Traces, receipts and captures | See [runtime storage limits](runtime-storage-limits.md) for the experience horizon and each diagnostic rotation policy. |
