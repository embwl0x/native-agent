import DeskCore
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
                    try await context.client.impl_get_persona_doc(input: input)
                }, toolClass: .read,
                description: """
                    Read a document of the self as I hold it in mind: SOUL, USER, AGENTS, VOICE, GROWTH, MEMORY, or surface:<surface> for that \
                    surface's guidance. Documents above 64 KiB report truncation; not a complete turn-context readout.
                    """
            ),
            ActionDescriptor(PersonaReadArgs.self, name: "persona_read",
                run: { context, input in
                    try await context.client.impl_persona_read(input: input)
                }, toolClass: .read,
                description: """
                    Read a document of the self as I hold it in mind, by kind: \(PersonaEngine.personaReadKinds.joined(separator: ", ")). \
                    content_digest is the SHA-256 of the words read.
                    """
            ),
            ActionDescriptor(PersonaWriteArgs.self, name: "persona_write",
                run: { context, input in
                    try await context.client.impl_persona_write(input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Replace a document of my own self, in mind, in one change. USER is not mine to write: it is the user's picture, its \
                    generated part kept from pinned memories; use memory.commit for durable user facts. content_digest is the SHA-256 of the \
                    words now held.
                    """
            ),
            ActionDescriptor(PersonaAppendSectionArgs.self, name: "persona_append_section",
                run: { context, input in
                    try await context.client.impl_persona_append_section(turn: context.turn, invocation: context.invocation, input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .memoryWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Append a titled markdown section to a document of my own self, in mind. USER is not mine to write; use memory.commit for \
                    durable user facts.
                    """
            ),
            ActionDescriptor(PersonaRestArgs.self, name: "persona_rest",
                run: { context, input in
                    try await context.client.impl_persona_rest(turn: context.turn, invocation: context.invocation, input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .memoryWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Rest a passage of a document of my own self: it leaves what I hold in mind and becomes a memory I recall when it matters. \
                    Different from removing it.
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
