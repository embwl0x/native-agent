import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `ChatActions+Turn.swift` | Register turn reads, interaction and image actions |

extension ChatActions {
    static let turnActions: [ActionDescriptor] = {
        [
            ActionDescriptor(ToolResultPageArgs.self, name: "tool_result_page",
                courier: .resultPage, run: { context, input in
                    await context.client.impl_tool_result_page(turn: context.turn, input: input)
                }, toolClass: .read, capabilities: [.catalogRead, .toolCall],
                description: """
                    Read a retained result without repeating its action, across turns and relaunches. An untrusted-steered turn reads only its \
                    conversation's results; other turns read any handle. Bodies over 4 MiB keep their head and say how many bytes were cut. Follow \
                    next_call; continue:true resumes this turn's last read. Exact result_handle/page also works. Query returns the \
                    lines that match in source order, each with its path, line or offset, the adjacent lines and section_page, the page a \
                    read without query shows its whole section on; it cannot search unread source content. \
                    source_continues means the answer held only part of its source: its next_call reads on, pages never do. Read-only, redacted; \
                    retained for the record's 7-day detail horizon, including after relaunch.
                    """
            ),
            // A request addressed to the user is a question, not an effect: the user's own answer on the card is the decision, so no posture or steer puts
            // a card in front of the card.
            ActionDescriptor(RequestInteractionArgs.self, name: "request_interaction",
                run: { context, input in
                    await context.client.impl_request_interaction(invocation: context.invocation, input: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Raise an inline setup/choice card; required kind and why, with canonical target except choose. Secrets go only in cards, never \
                    chat. api_key supports provider sign-in or keys; reach secret:<name> uses api_key target:secret:<name> with hosts/programs and \
                    optional sign_in. The user supplies the secret on the card; it stays in the keyring and code uses {{secret:<name>}} without \
                    seeing it. Connector cards require an explicit connect/add/set up/enable request; ordinary read/status requests only report the \
                    blocker. Other kinds may request a known missing prerequisite. Cards settle to receipts; configured targets return without a \
                    card. Connector/permission/capability cards are nonblocking: skip the unavailable step and continue. API-key/model/choice cards \
                    stop the turn until the user acts. choose requires title, nonempty options and decline_consequence. Canonical targets and \
                    controls are listed in parameters; unsupported targets refuse. For participants use agent.connect; for helpers bot.create. \
                    Example: {\"kind\":\"connector\",\"target\":\"slack\",\"why\":\"Connect Slack as requested.\",\"decline_consequence\":\"I will \
                    continue without Slack.\"}.
                    """
            ),
            ActionDescriptor(ImageGenerateArgs.self, name: "image_generate",
                run: { context, input in
                    await context.client.dispatchImageGenerate(turn: context.turn, invocation: context.invocation, input: input,
                        makeReference: context.transportMetadata["__make_ref"]?.stringValue, surface: context.surface)
                },
                toolClass: .write, capabilities: [.appDataWrite, .imageGeneration, .networkWrite, .toolCall],
                description: """
                    Generate raster images with the Work account when it can draw, else your ChatGPT sign-in: Codex uses \
                    image_gen.imagegen; OpenAI uses its separately billed image API. Only Codex supports edits/local references here. Provider \
                    and image model are route-owned, never selected by the call's arguments; with neither able to draw, it asks for a Work choice that can. \
                    Requires admitted Full Mac or Trust’s image-generation permission. Saves under data/generated_images/; returns paths, \
                    thumbnails and a receipt.\u{20}
                    """ + CodexImageGenerationHelp.usage
            ),
            ActionDescriptor(ContextLookupArgs.self, name: "context_lookup",
                run: { context, input in
                    try await context.client.impl_context_lookup(args: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: "Find NativeAgent capabilities and where to use them."
            ),
            ActionDescriptor(ScratchpadReadArgs.self, name: "scratchpad_read",
                run: { context, input in
                    try await context.client.impl_scratchpad_read(args: input)
                }, toolClass: .read,
                description: """
                    Read the current conversation scratchpad written by /scratch controls or app action chat.scratch. The app fills in \
                    session_id when available.
                    """
            ),
            ActionDescriptor(TimeNowArgs.self, name: "time_now",
                run: { _, _ in
                    ClockReply.read([:]) { $0.chat }
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Return the current date and time in multiple representations: ISO-8601 UTC, ISO-8601 local timezone, epoch seconds, and a \
                    human-readable summary including weekday + day of year. Zero inputs.
                    """
            ),
            ActionDescriptor(RecentTraceSummaryArgs.self, name: "recent_trace_summary",
                run: { context, input in
                    try await context.client.impl_recent_trace_summary(turn: context.turn, invocation: context.invocation, input: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read traces and receipts from the life record. view:receipts returns up to 50 dispatch lines with time, action, outcome and \
                    recorded reason. effects_only filters successful non-read receipts. since accepts today or an ISO-8601 timestamp. completed_turns \
                    selects finished turns. name and turn_id select exact evidence. coverage reports matches, page size and scan gaps. Follow next_call \
                    when present. Event results are bounded to 32 KiB; fields reads bounded, secret-redacted payload values. lives reports the app's starts \
                    and how each ended.
                    """
            ),
        ]
    }()
}
