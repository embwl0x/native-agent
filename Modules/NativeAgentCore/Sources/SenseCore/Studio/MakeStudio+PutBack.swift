import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+PutBack.swift` | Restore a removed piece as one folder under the shelf lock, keeping the current piece's links on a name collision |

extension MakeStudio {
    package static func returnRef(_ step: UndoStep) -> String { String(step.id.suffix(8)) }

    package func checkReturn(_ step: UndoStep, at directory: URL) throws -> Meta {
        let file = directory.appendingPathComponent("meta.json")
        guard Self.isRef(step.subject), step.subject != Self.tableRef, step.identity != nil,
              try VerifiedPath.identity(at: directory) == step.identity else {
            throw Refusal(reason: "piece_changed", message: "I can't confirm the original piece.")
        }
        try VerifiedPath.confirmNoSymlink(file)
        let meta = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: file))
        guard [step.subject, Self.returnRef(step)].contains(meta.ref), meta.versions.count == step.versions else {
            throw Refusal(reason: "piece_changed", message: "The piece or its versions changed.")
        }
        try validate(meta) { name in
            guard !name.contains("/"), !name.contains("\0"), !name.contains("\\") else {
                throw Refusal(reason: "invalid_metadata", message: "I can't verify the files in this piece.")
            }
            try VerifiedPath.confirmNoSymlink(directory.appendingPathComponent(name))
        }
        return meta
    }

    package func putBack<T>(_ step: UndoStep, from source: URL, to target: URL, move: () throws -> T) throws -> T {
        try CredentialFileLock.withLock(root) {
            let ref = target.lastPathComponent
            guard [step.subject, Self.returnRef(step)].contains(ref), Self.isRef(ref), folder(ref).path == target.path,
                  folder(step.subject).path == step.before else {
                throw Refusal(reason: "piece_changed", message: "I can't confirm the destination in Make.")
            }
            var meta = try checkReturn(step, at: source)
            if meta.ref != ref {
                meta.ref = ref
                try write(meta, to: source.appendingPathComponent("meta.json"))
            }
            let moved = try move()
            guard try readMeta(ref) == meta else {
                throw Refusal(reason: "piece_changed", message: "I couldn't confirm the piece in Make.")
            }
            return moved
        }
    }
}
