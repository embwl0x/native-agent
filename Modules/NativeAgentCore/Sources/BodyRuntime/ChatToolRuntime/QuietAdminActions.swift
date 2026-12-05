import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `QuietAdminActions.swift` | Register persona and introspection actions |

enum QuietAdminActions {}

extension QuietAdminActions {
    static let personaActions: [ActionDescriptor] = {
        [
            ActionDescriptor(GetPersonaDocArgs.self, name: "get_persona_doc",
                run: { context, input in
                    try await context.client.impl_get_persona_doc(turn: context.turn, input: input)
                }, toolClass: .read,
                description: """
                    Read a canonical persona document on demand: SOUL.md, USER.md, AGENTS.md, VOICE.md, GROWTH.md or MEMORY.md. Documents above 64 \
                    KiB report truncation; not a complete turn-context readout.
                    """
            ),
            ActionDescriptor(PersonaReadArgs.self, name: "persona_read",
                run: { context, input in
                    try await context.client.impl_persona_read(turn: context.turn, input: input)
                }, toolClass: .read,
                description: "Read a canonical persona document by kind: growth=GROWTH.md, user=USER.md, soul=SOUL.md, voice=VOICE.md, agents=AGENTS.md."
            ),
            ActionDescriptor(PersonaWriteArgs.self, name: "persona_write",
                run: { context, input in
                    try await context.client.impl_persona_write(input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: "Replace my own persona document. USER.md is read-only, generated from Memories; use memory.commit for durable user facts."
            ),
            ActionDescriptor(PersonaAppendSectionArgs.self, name: "persona_append_section",
                run: { context, input in
                    try await context.client.impl_persona_append_section(input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Append a titled markdown section to my persona document. USER.md is read-only, generated from Memories; use memory.commit for \
                    durable user facts.
                    """
            ),
            ActionDescriptor(AgentIntrospectArgs.self, name: "agent_introspect",
                run: { context, input in
                    try await context.client.impl_agent_introspect(turn: context.turn, input: input, session: context.transportMetadata["__session_id"]?.trimmedString, surface: context.surface)
                }, toolClass: .read, capabilities: [.toolCall],
                description: """
                    Inspect the live runtime, provider and conversation identity. app {find} finds actions by what you want done. detail=full \
                    includes diagnostic roots and the seven-day outcome population audit.
                    """
            ),
        ]
    }()
}
