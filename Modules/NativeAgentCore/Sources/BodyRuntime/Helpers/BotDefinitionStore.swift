import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `BotDefinitionStore.swift` | Atomic definition/audit persistence, exact session ownership, typed edits and the helper's notebook beside its audit, every helper that reads listed beside the ids of those that do not; a note learned at work is refused once the helper was deleted or its assignment rewritten |

public struct BotDefinitionStore: Sendable {
    private let disk: StandingBotsDisk
    public init(dataRoot: URL) { disk = StandingBotsDisk(dataRoot: dataRoot) }

    @discardableResult
    public func create(_ definition: BotDefinition) throws -> BotDefinition {
        let result = try disk.locked {
            guard try disk.bytes(at: disk.definitionPath(definition.id)) == nil else {
                throw StandingBotsError.alreadyExists(definition.id)
            }
            try disk.validate(definition, validateCron: true)
            guard definition.briefVersion == 1, definition.updatedAt == definition.createdAt else {
                throw StandingBotsError.invalidValue("new definition version/timestamps")
            }
            let row = BotAuditRow(id: UUID(), at: definition.createdAt, operation: .create, definition: definition)
            try disk.write(BotDefinitionDocument(definition: definition, audit: [row]), at: disk.definitionPath(definition.id))
            return definition
        }
        NotificationCenter.default.post(BotRunQueue.DidChange(root: nil))
        return result
    }

    public func check(_ definition: BotDefinition) throws {
        try disk.validate(definition, validateCron: true)
    }

    public func get(_ id: UUID) throws -> BotDefinition {
        try disk.locked { try disk.definition(id).definition }
    }

    public func definition(forSession sessionID: String?) throws -> BotDefinition? {
        guard let id = BotDefinition.id(forSession: sessionID) else { return nil }
        return try get(id)
    }

    public func list(includeDeleted: Bool = false) throws -> [BotDefinition] {
        try disk.locked { try listUnlocked(includeDeleted: includeDeleted) }
    }

    public func definitionFiles() throws -> [URL] {
        try disk.files(at: disk.root.appendingPathComponent("definitions"), extension: "json")
    }

    public func listUnlocked(includeDeleted: Bool = false) throws -> [BotDefinition] {
        try readUnlocked().definitions.filter { includeDeleted || $0.deleted != true }
    }

    func read() throws -> (definitions: [BotDefinition], unread: Set<UUID>) { try disk.locked { try readUnlocked() } }

    private func readUnlocked() throws -> (definitions: [BotDefinition], unread: Set<UUID>) {
        var definitions: [BotDefinition] = [], unread: Set<UUID> = []
        for id in try definitionFiles().compactMap({ UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }) {
            if let document = try? disk.definition(id) { definitions.append(document.definition) } else { unread.insert(id) }
        }
        return (definitions.sorted { $0.id.uuidString < $1.id.uuidString }, unread)
    }

    @discardableResult
    public func update(_ edited: BotDefinition, at: Date = Date(), notebook edit: BotNotebookEdit? = nil) throws -> BotDefinition {
        let result = try disk.locked {
            var document = try disk.definition(edited.id)
            let old = document.definition
            guard edited.createdAt == old.createdAt, edited.updatedAt == old.updatedAt,
                  edited.briefVersion == old.briefVersion else { throw StandingBotsError.staleDefinition(edited.id) }
            var next = edited
            if !next.hasAutomaticWork { next.automaticUntil = nil }
            next.notebook = old.notebook
            if let edit { next.apply(edit, at: at) }
            if next.brief != old.brief || next.personality != old.personality {
                guard old.briefVersion < Int.max else { throw StandingBotsError.invalidValue("brief version overflow") }
                next.briefVersion += 1
            }
            next.updatedAt = try updatedTime(at, after: old.updatedAt)
            try disk.validate(next, validateCron: true)
            document.definition = next
            document.audit.append(BotAuditRow(id: UUID(), at: at, operation: .update, definition: next))
            try disk.write(document, at: disk.definitionPath(next.id))
            return next
        }
        NotificationCenter.default.post(BotRunQueue.DidChange(root: nil))
        return result
    }

    @discardableResult
    public func notebook(_ id: UUID, _ edit: BotNotebookEdit, at: Date = Date(), learnedUnder assignment: Int? = nil) throws -> BotDefinition {
        let result = try disk.locked {
            var document = try disk.definition(id)
            if let assignment {
                guard document.definition.deleted != true else {
                    throw ToolFailureError("""
                        Nothing was kept: this helper was deleted while this run worked, so it has no notebook to keep the note in.
                        """, effects: .none, code: "helper_deleted")
                }
                guard document.definition.briefVersion == assignment else {
                    throw ToolFailureError("""
                        Nothing was kept: this helper's assignment was rewritten while this run worked, so what this run learned \
                        belongs to the job it had before. A run under the current assignment keeps its own notes.
                        """, effects: .none, code: "assignment_rewritten")
                }
            }
            document.definition.apply(edit, at: at)
            try disk.write(document, at: disk.definitionPath(id))
            return document.definition
        }
        NotificationCenter.default.post(BotRunQueue.DidChange(root: nil))
        return result
    }

    @discardableResult
    public func pause(_ id: UUID, paused: Bool = true, at: Date = Date()) throws -> BotDefinition {
        let result = try disk.locked {
            var document = try disk.definition(id)
            guard document.definition.canPause else {
                throw StandingBotsError.invalidValue("This helper has no schedule to pause or resume. Manual messages and Run once remain available.")
            }
            document.definition.updatedAt = try updatedTime(at, after: document.definition.updatedAt)
            document.definition.paused = paused
            document.audit.append(BotAuditRow(id: UUID(), at: at, operation: paused ? .pause : .resume,
                                             definition: document.definition))
            try disk.write(document, at: disk.definitionPath(id))
            return document.definition
        }
        NotificationCenter.default.post(BotRunQueue.DidChange(root: nil))
        return result
    }

    public func delete(_ id: UUID) throws {
        try disk.locked {
            var document = try disk.definition(id)
            guard document.definition.deleted != true else { return }
            let at = Date()
            document.definition.updatedAt = try updatedTime(at, after: document.definition.updatedAt)
            document.definition.deleted = true
            document.audit.append(BotAuditRow(id: UUID(), at: at, operation: .update,
                                             definition: document.definition))
            try disk.write(document, at: disk.definitionPath(id))
        }
        NotificationCenter.default.post(BotRunQueue.DidChange(root: nil))
    }

    private func updatedTime(_ at: Date, after old: Date) throws -> Date {
        guard at.timeIntervalSinceReferenceDate.isFinite else { throw StandingBotsError.invalidValue("updatedAt") }
        return Date(timeIntervalSinceReferenceDate: max(at.timeIntervalSinceReferenceDate,
                                                       old.timeIntervalSinceReferenceDate.nextUp))
    }
}
