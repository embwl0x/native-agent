import Foundation
// Blueprint: | `FacePageSessions.swift` | The registry retains a page while it or a descendant still has work and reuses recent drawings |

@MainActor public final class FacePageSessions {
    weak var parent: FacePageSession?
    var hasUnfinishedWork: Bool { sessions.values.contains { $0.hasUnfinishedWork } }
    private static let keptDrawings = 12
    private var sessions: [String: FacePageSession] = [:]
    private var drawings: [String: FaceDrawing] = [:]
    private var shown: [String] = []
    private let column = FaceColumn()
    private let records: FaceRecords
    private let cutsRows: Bool
    public var defaultNotice: ((String) -> Void)? {
        didSet {
            for session in sessions.values {
                session.notice = defaultNotice
                session.children.defaultNotice = defaultNotice
            }
        }
    }
    #if os(macOS)
    public convenience init() { self.init(records: FaceRecords(), cutsRows: false) }
    #else
    public convenience init() { self.init(records: FaceRecords(), cutsRows: true) }
    #endif
    init(records: FaceRecords, cutsRows: Bool) { self.records = records; self.cutsRows = cutsRows }
    public var draftWords: [String] {
        sessions.sorted { $0.key < $1.key }.flatMap { $0.value.drafts.words + $0.value.children.draftWords }
    }
    public func page(_ key: String) -> FacePageSession {
        let session = sessions[key] ?? made(key)
        if shown.last != key {
            shown.removeAll { $0 == key }
            shown.append(key)
            drawings[key] = session.drawing
            if shown.count > Self.keptDrawings { drawings[shown.removeFirst()] = nil }
        }
        return session
    }

    private func made(_ key: String) -> FacePageSession {
        let session = FacePageSession(drawing: drawings[key] ?? FaceDrawing(column: column), record: records.record(key), cutsRows: cutsRows)
        session.notice = defaultNotice
        session.children.defaultNotice = defaultNotice
        sessions[key] = session
        session.released = { [weak self, weak session] in
            guard let self, let session, self.sessions[key] === session else { return }
            self.sessions.removeValue(forKey: key)
            self.parent?.releaseIfIdle()
        }
        return session
    }
}
