import DeskCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ChatActions.swift` | Register workspace and chat history actions |

enum ChatActions {}

extension ChatActions {
    static let historyActions: [ActionDescriptor] = {
        [
            ActionDescriptor(WorkContextArgs.self, name: "work_context",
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
            ActionDescriptor(ArtifactFindArgs.self, name: "artifact_find",
                run: { context, input in
                    try await context.client.impl_artifact_find(turn: context.turn, input: input)
                }, toolClass: .read,
                description: """
                    Find a document, image, mockup or handoff by what it was for or the conversation around it. Searches recorded chat attachments, \
                    structured artifact references in call results and current Desk links; returns exact references with source conversation and version \
                    evidence when recorded. Does not crawl disk, open files, infer approval from filenames, or prove current file availability. Use \
                    the returned evidence to distinguish approved work from a later draft.
                    """
            ),
            ActionDescriptor(SearchChatHistoryArgs.self, name: "search_chat_history",
                run: { context, input in
                    try await context.client.impl_search_chat_history(input: input, invokedAs: context.tool, turn: context.turn,
                        searchHits: context.invocation[SessionHistoryReader.SearchHits.self])
                }, toolClass: .read,
                description: """
                    Search saved messages by words, recorded speaker, relay or missing attribution. \
                    Set speaker to owner for the user's own words, or use peer:<id>, myself, helper:<id> or unknown. Match relay details \
                    with or without a speaker. A time bound across conversations without a query or message filters gives one digest per conversation; with session_id it gives messages. \
                    Search includes this conversation. Narrow it with scope or session_id. Message hits give snippets, conversation ids, \
                    titles, roles, timestamps, recorded attribution and is_current_session when known. For work status/resumption, start at \
                    app {} for Desk state, original evidence and document discovery. Background reads never show/detach a \
                    conversation: resolve with chat.list, then session_id, no query, sort:newest, limit:12 messages (not exchanges). Follow \
                    next_call for older pages and chat.message for truncated bodies; order collected messages chronologically and disclose \
                    coverage/truncation.
                    """
            ),
            ActionDescriptor(ReadChatMessageArgs.self, name: "read_chat_message",
                run: { context, input in
                    try await context.client.impl_read_chat_message(input: input, invokedAs: context.tool, turn: context.turn,
                        searchHits: context.invocation[SessionHistoryReader.SearchHits.self])
                }, toolClass: .read,
                description: """
                    Page a full persisted message using the exact work.context/chat.search locator, rather than rephrasing a query for another \
                    preview fragment. Call-result messages contain retained receipt metadata, not fresh reads or unabridged original output. Coverage \
                    distinguishes missing evidence from unreadable history; incomplete lookups prove neither absence nor permission to replay \
                    actions.
                    """
            ),
        ]
    }()
}
