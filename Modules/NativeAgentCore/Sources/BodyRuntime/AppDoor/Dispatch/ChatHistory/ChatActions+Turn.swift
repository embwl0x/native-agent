import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `ChatActions+Turn.swift` | Register turn reads, interaction and image actions |

extension ChatActions {
    static let turnActions: [ActionDescriptor] = {
        [
            ActionDescriptor(ToolResultPageArgs.self, name: "tool_result_page", answers: ResultPage.self,
                courier: .resultPage, run: { context, input in
                    await context.client.impl_tool_result_page(turn: context.turn, input: input)
                }, toolClass: .read, capabilities: [.catalogRead, .toolCall],
                description: """
                    Read a redacted answer by result_handle. Script observations stay in this turn under the same authority. \
                    Retained results last 7 days across relaunches. Untrusted steering limits access to this conversation. \
                    Over 4 MiB, omitted_bytes counts the cut tail. Follow next_call for more pages. query finds lines in source order \
                    with paths, context and section_page (open without query). For unread source, use source_continues.next_call when present.
                    """
            ),
            ActionDescriptor(RequestInteractionArgs.self, name: "request_interaction", answers: AlreadyAllowed.self,
                run: { context, input in
                    await context.client.impl_request_interaction(invocation: context.invocation, input: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Show a setup or choice card in chat; required kind and why, with canonical target except choose. Secrets go only in cards, never \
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
            ActionDescriptor(ImageGenerateArgs.self, name: "image_generate", answers: PicturesMade.self,
                run: { context, input in
                    try await context.client.dispatchImageGenerate(turn: context.turn, invocation: context.invocation, input: input,
                        makeReference: context.transportMetadata["__make_ref"]?.stringValue, surface: context.surface)
                },
                toolClass: .write, capabilities: [.appDataWrite, .imageGeneration, .networkWrite, .toolCall],
                description: """
                    Generate images; raster, with the Work account when it can draw, else your ChatGPT sign-in: Codex uses \
                    image_gen.imagegen; OpenAI uses its separately billed image API. Only Codex supports edits/local references here. Provider \
                    and image model are route-owned, never selected by the call's arguments; with neither able to draw, it asks for a Work choice that can. \
                    Requires admitted Full Mac or Trust’s image-generation permission. Saves under data/generated_images/; returns each \
                    picture's path and size.\u{20}
                    """ + CodexImageGenerationHelp.usage
            ),
            ActionDescriptor(ContextLookupArgs.self, name: "context_lookup", answers: ContextLookupResult.self,
                run: { context, input in
                    try await context.client.impl_context_lookup(args: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: "Find NativeAgent capabilities and where to use them."
            ),
            ActionDescriptor(ScratchpadReadArgs.self, name: "scratchpad_read", answers: ScratchpadReading.self,
                run: { context, input in
                    try await context.client.impl_scratchpad_read(args: input, reach: context.turn.reach)
                }, toolClass: .read,
                description: """
                    Read this chat's scratchpad; written by /scratch controls or app action chat.scratch. The app fills in \
                    session_id when available.
                    """
            ),
            ActionDescriptor(TimeNowArgs.self, name: "time_now", answers: ClockReading.self,
                run: { _, _ in
                    try ClockReply.read([:]) { try $0.chat.answer(status: "ok") }
                }, toolClass: .read, capabilities: [.toolCall],
                description: "Local date and time, zone, epoch seconds, weekday and day of year."
            ),
            ActionDescriptor(TraceEventsArgs.self, name: "recent_trace_summary", answers: TracePage<TraceEntry>.self,
                run: { context, input in
                    try await context.client.traceEvents(turn: context.turn, invocation: context.invocation, filters: input.filters)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read recorded events of what I did, newest first: this conversation when there is one, otherwise everything. since scans the \
                    retained window; coverage counts matches and marks gaps; next_call continues the page. lives reports the app's starts \
                    and how each ended.
                    """
            ),
            ActionDescriptor(TraceReceiptsArgs.self, name: "trace_receipts", answers: TracePage<TraceReceipt>.self,
                run: { context, input in
                    try await context.client.traceReceipts(turn: context.turn, invocation: context.invocation, filters: input.filters)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    My dispatches, non-reads first. receipt_id takes an id or list. fields:["result","result_recovery"] for saved output.
                    """
            ),
            ActionDescriptor(TraceUsageArgs.self, name: "trace_usage", answers: UsageAnswer.self,
                run: { context, input in
                    try await context.client.traceUsage(turn: context.turn, args: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Model usage by provider, purpose, model, surface, day or turn. Defaults to today or the whole retained turn for turn_id.
                    """
            ),
            ActionDescriptor(TraceCallsArgs.self, name: "trace_calls", answers: TraceCalls.self,
                run: { context, input in
                    try await context.client.traceCalls(turn: context.turn, args: input)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    My kept arguments for one action that worked, such as shell.run commands. Filter by turn or receipt. Excludes secrets, redactions and over 16 KiB. \
                    For ones that did not, trace.receipts {name, status:"refused"} or "failed" lists theirs.
                    """
            ),
        ]
    }()
}
