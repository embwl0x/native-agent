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
            ActionDescriptor(GetPersonaDocArgs.self, name: "get_persona_doc", answers: SelfDocument.self,
                run: { context, input in
                    try await context.client.impl_get_persona_doc(turn: context.turn, surface: context.surface, input: input)
                }, toolClass: .read,
                description: """
                    Read my SOUL, USER (with pins carried here), AGENTS, VOICE, GROWTH, MEMORY, or surface:<surface> for that \
                    surface's guidance. A document above 64 KiB comes cut short, truncated; not a complete turn-context readout.
                    """
            ),
            ActionDescriptor(PersonaReadArgs.self, name: "persona_read", answers: SelfDocument.self,
                run: { context, input in
                    try await context.client.impl_persona_read(turn: context.turn, surface: context.surface, input: input)
                }, toolClass: .read,
                description: """
                    Read by kind (USER includes pins carried here): \(PersonaEngine.personaReadKinds.joined(separator: ", ")). \
                    content_digest is the SHA-256 of the words read.
                    """
            ),
            ActionDescriptor(PersonaWriteArgs.self, name: "persona_write", answers: SelfDocument.self,
                run: { context, input in
                    try await context.client.impl_persona_write(turn: context.turn, input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Rewrite part of who I am; replaces a document of my own self, in mind, in one change. USER is not mine to write: it is the user's picture, its \
                    facts read from pins here; use memory.commit for durable user facts. content_digest is the SHA-256 of the \
                    words now held.
                    """
            ),
            ActionDescriptor(PersonaAppendSectionArgs.self, name: "persona_append_section", answers: SelfDocument.self,
                run: { context, input in
                    try await context.client.impl_persona_append_section(turn: context.turn, invocation: context.invocation, input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .memoryWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Add to who I am; a titled markdown section in a document of my own self, in mind. USER is not mine to write; use memory.commit for \
                    durable user facts.
                    """
            ),
            ActionDescriptor(PersonaRestArgs.self, name: "persona_rest", answers: SelfDocument.self,
                run: { context, input in
                    try await context.client.impl_persona_rest(turn: context.turn, invocation: context.invocation, input: input)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .memoryWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Set aside a passage of who I am; it rests, from a document of my own self: it leaves what I hold in mind and becomes a memory I recall when it matters. \
                    Different from removing it.
                    """
            ),
            ActionDescriptor(AgentIntrospectArgs.self, name: "agent_introspect", answers: Introspection.self,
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
