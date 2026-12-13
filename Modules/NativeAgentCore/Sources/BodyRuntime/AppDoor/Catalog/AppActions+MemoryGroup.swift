import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+MemoryGroup.swift` | Memory action declarations |

extension AppActions {
    private static let memoryRootsResultSchema = resultArray(resultObject([
        "line": ToolSchema.strSchema(), "how": ToolSchema.nullable(ToolSchema.strSchema()),
        "by": ToolSchema.nullable(ToolSchema.strSchema()), "at": ToolSchema.nullable(ToolSchema.strSchema()), "steered": ToolSchema.boolSchema(),
    ]))

    static let memoryListResultSchema: JSONValue = {
        let string = ToolSchema.strSchema(), count = ToolSchema.intSchema()
        return nestedResultReceipt(resultObject([
            "status": string, "sort": ToolSchema.enumStringSchema(MemoryCuration.ListSort.values),
            "memories": resultArray(resultObject(["id": string, "text": string, "created_at": string, "kind": string,
                "status": string, "pinned": ToolSchema.boolSchema(), "roots": memoryRootsResultSchema,
                "replaced_by": string, "superseded_by": string, "archived_because": string, "archived_at": string])),
            "count": count, "offset": count, "total": count, "remaining": count, "has_more": ToolSchema.boolSchema(), "next_offset": count,
            "next_after_id": ToolSchema.strSchema("Present when has_more is true. Pass as after_id with the same sort."),
            "next_call": resultObject(["tool": .object(["const": .string("app")]), "input": resultObject([
                "action": .object(["const": .string("memory.list")]), "args": resultObject([:]),
            ])]),
        ]))
    }()

    private static let memoryCommitResultSchema: JSONValue = {
        let string = ToolSchema.strSchema()
        return resultReceipt([
            "action": string, "status": string, "effects": string, "id": string, "kind": string, "layer": string,
            "since": ToolSchema.nullable(string), "since_note": string,
            "provenance": ToolSchema.strSchema("The provenance as stored."), "roots": memoryRootsResultSchema,
            "correction": resultObject(["corrected_id": string, "applied": ToolSchema.nullable(ToolSchema.boolSchema()),
                "pending_admission": ToolSchema.boolSchema(), "read_error": string, "note": string]),
            "superseded": resultArray(string), "supersedes_once_admitted": resultArray(string),
            "comes_to_mind_for": resultArray(string), "scope_note": string, "kind_note": string,
        ])
    }()

    private static let graphSearchResultSchema = nestedResultReceipt(resultObject([
        "status": ToolSchema.strSchema(),
        "reason": ToolSchema.strSchema(),
        "entity_kinds": resultArray(resultObject(["type": ToolSchema.strSchema(), "count": ToolSchema.intSchema()])),
        "results": resultArray(resultObject(["id": ToolSchema.strSchema(), "name": ToolSchema.strSchema(),
            "type": ToolSchema.strSchema(), "mention_count": ToolSchema.intSchema()])),
        "entity": resultObject(["id": ToolSchema.strSchema(), "name": ToolSchema.strSchema(), "type": ToolSchema.strSchema()]),
        "edges": resultArray(resultObject(["from": ToolSchema.strSchema(), "to": ToolSchema.strSchema(), "kind": ToolSchema.strSchema()])),
        "neighbors": resultArray(resultObject(["id": ToolSchema.strSchema(), "name": ToolSchema.strSchema(), "type": ToolSchema.strSchema()])),
        "total_edges": ToolSchema.intSchema(),
        "neighbors_total": ToolSchema.intSchema("An entity read: every neighbor across all its edges, past the ones shown."),
        "results_total": ToolSchema.intSchema("The overview: every entity this surface may see."),
        "results_has_more": ToolSchema.boolSchema("Filtered browsing: more entities match past limit."),
        "has_more": ToolSchema.boolSchema("A query search: more matches ranked past limit."),
        "coverage": resultObject(["complete": ToolSchema.boolSchema("False when a search lane reached its cap or was unavailable, so more matches may exist."),
            "capped_lanes": resultArray(ToolSchema.strSchema())]),
    ]))

    static func memoryGroup() throws -> [AppAction] {
        try [
        .fold("recall_memory", "memories", "Recall saved facts, decisions and preferences; use studio.recall for journal entries",
              subject: ["memory_id"], read: true, advisory: true),
        .fold("commit_memory", "memories", versionExempt: true, resultSchema: memoryCommitResultSchema),
        .fold("memory_proposals_pending", "memories", read: true),
        .fold("memory_proposal_review", "memories"),
        .fold("forget_memory", "memories", irreversible: true),
        .fold("search_kg", "memories", read: true, resultSchema: graphSearchResultSchema),
        .fold("scratchpad_read", "chat", read: true),
        ]
    }
}
