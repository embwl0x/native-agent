import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `MemoryStoreCheck.swift` | Check canonical SQLite memory and graph counts |

public struct MemoryStoreCheck: DoctorCheck {
    public let id: String = "memory_store"
    public let title: String = "MemoryV2 and Knowledge Graph Store"
    private let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let memoryDir = root.appendingPathComponent("memory", isDirectory: true)
        let sqlite = memoryDir.appendingPathComponent("memory.sqlite")
        do {
            try FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true)
        } catch {
            return CheckResult(source: "memory/memory.sqlite",
                id: id,
                title: title,
                status: "fail",
                detail: "Could not prepare memory directory: \(error.localizedDescription)",
                harm: "The agent's memories cannot be saved.",
                human_action: StorageCheck.accessStep(memoryDir.path),
                ask: .permission
            )
        }

        var warnings: [String] = []
        if !FileManager.default.fileExists(atPath: sqlite.path) {
            warnings.append("memory.sqlite missing")
        } else {
            do {
                guard let size = try FileManager.default.attributesOfItem(atPath: sqlite.path)[.size] as? NSNumber else {
                    throw CocoaError(.fileReadUnknown)
                }
                if size.int64Value <= 0 { warnings.append("memory.sqlite is empty") }
            } catch {
                return CheckResult(source: sqlite.path, id: id, title: title, status: "fail",
                    detail: "The size of \(sqlite.path) could not be read.",
                    human_action: StorageCheck.accessStep(sqlite.path), ask: .permission)
            }
        }

        var kgSummary: String?
        if warnings.isEmpty {
            let reader = makeKnowledgeGraphReader(
                graphPath: memoryDir.appendingPathComponent("memory.sqlite")
            )
            do {
                let envelope = try await reader.allEntitiesChecked(page: 0)
                guard case .object(let obj) = envelope,
                      case .int(let entities)? = obj["total_entities"],
                      case .int(let relationships)? = obj["total_edges"] else {
                    throw DoctorChecksError.underlying("knowledge graph envelope malformed")
                }
                kgSummary = "knowledge graph: \(entities) entities, \(relationships) relationships"
            } catch {
                return CheckResult(source: "memory/memory.sqlite",
                    id: id,
                    title: title,
                    status: "fail",
                    detail: "Knowledge graph tables in memory.sqlite could not be read: \(error.localizedDescription)",
                    harm: "The agent cannot recall connections between its saved memories."
                )
            }
        }

        if !warnings.isEmpty {
            return CheckResult(source: "memory/memory.sqlite",
                id: id,
                title: title,
                status: "fail",
                detail: "Memory store warning(s): \(warnings.joined(separator: ", ")).",
                human_action: """
                    Open Trust → Advanced → Backups, select a verified backup containing memory/memory.sqlite, then choose Restore → Restore \
                    backup.
                    """,
                ask: .permission
            )
        }
        return CheckResult(source: "memory/memory.sqlite",
            id: id,
            title: title,
            status: "ok",
            detail: "memory.sqlite is present and readable (\(kgSummary ?? "knowledge graph readable"))."
        )
    }
}
