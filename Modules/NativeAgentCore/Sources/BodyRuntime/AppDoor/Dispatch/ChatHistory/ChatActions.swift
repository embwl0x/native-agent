import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatActions.swift` | Register workspace and chat history actions |

enum ChatActions {}

extension ChatActions {
    static let historyActions: [ActionDescriptor] = {
        [
            ActionDescriptor(WorkContextArgs.self, name: "work_context", answers: WorkContext.self,
                run: { context, input in
                    try await context.client.impl_work_context(turn: context.turn, invocation: context.invocation, input: input)
                }, toolClass: .read,
                description: """
                    Read current Desk status, original conversation evidence and recent Mail sender/subject matches for a topic, with dates and \
                    exact source links. When Mail Read is allowed and ready, the search returns up to five newest inbox matches from the last \
                    90 days, with mail.N names to open bodies. Mail, Messages and Notes can hold personal facts; Messages and Notes \
                    require their own readers. This detailed reader also supports conversation and result limits. Historical reports are not fresh \
                    verification; nothing is restarted.
                    """
            ),
            ActionDescriptor(ArtifactFindArgs.self, name: "artifact_find", answers: Either<ArtifactSearch, CurrentArtifacts>.self,
                run: { context, input in
                    try await context.client.impl_artifact_find(turn: context.turn, invocation: context.invocation, input: input, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Find a file, picture, video or sound by name or purpose in Chat and Desk. current:true gives the newest made or changed \
                    on this Mac, from Make, jobs, projects and Spotlight. \
                    Filter by source or time, or use thread or session for changed files. Page with next, else next_session_offset.
                    """
            ),
            ActionDescriptor(SearchChatHistoryArgs.self, name: "search_chat_history", answers: ChatSearch.self,
                run: { context, input in
                    try await context.client.impl_search_chat_history(input: input, turn: context.turn,
                        searchHits: context.invocation[SessionHistoryReader.SearchHits.self], reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    Search saved messages by words, speaker or delivery. full:true gives text and recorded answer turn_id. Otherwise previews \
                    (preview_is_text marks complete ones), time alone gives digests. Titles match separately. Pass hits to chat.message. \
                    mode "quotes" gives earlier drafts. A quote alone cannot prove posting. Disclose gaps.
                    """
            ),
            ActionDescriptor(ReadChatMessageArgs.self, name: "read_chat_message", answers: SavedMessage.self,
                run: { context, input in
                    try await context.client.impl_read_chat_message(input: input, turn: context.turn,
                        searchHits: context.invocation[SessionHistoryReader.SearchHits.self])
                }, toolClass: .read,
                description: """
                    Read one saved message by id, unique prefix or hit. An answer’s turn_id opens trace.usage and trace.calls. \
                    Tool rows hold saved receipts, possibly cut. Incomplete coverage proves neither absence nor permission to replay.
                    """
            ),
        ]
    }()
}
