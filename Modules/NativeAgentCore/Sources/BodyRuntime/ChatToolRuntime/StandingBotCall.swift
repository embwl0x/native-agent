// Blueprint: | `StandingBotCall.swift` | Typed helper operation |

enum StandingBotCall: Sendable {
    case create(BotCreateArgs)
    case update(BotUpdateArgs)
    case pause(BotPauseArgs)
    case delete(BotDeleteArgs)
    case list(BotListArgs)
    case runOnce(BotRunOnceArgs)
    case ask(BotAskArgs)
    case shelfRead(ShelfReadArgs)
    case shelfEntry(ShelfEntryArgs)
}
