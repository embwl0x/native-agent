import Foundation
// Blueprint: | `FaceDoor.swift` | Drawn acts, held document and page reads (a coded refusal from either device's wire is a `PartCallError` again here, once) and navigation shared by native page doors, and the conversation an ask or Send through one speaks in, by its hand (`FaceHandPlace`) |

public struct FaceActSubmission: Sendable {
    public let id: UUID
    public let row: String
    public let action: String
    public let value: String?
    public let values: [String: PartFace.Value]?
    public let formRevision: String?
    public let expectedCall: PartFace.Call
    public let undoOf: UUID?
    public let checking: Bool
    public let inHand: InHand?
    public init(id: UUID, row: String, action: String, value: String?, expectedCall: PartFace.Call, undoOf: UUID? = nil,
                checking: Bool = false, values: [String: PartFace.Value]? = nil, formRevision: String? = nil,
                inHand: InHand? = nil) {
        self.id = id; self.row = row; self.action = action; self.value = value; self.expectedCall = expectedCall
        self.undoOf = undoOf
        self.checking = checking
        self.values = values; self.formRevision = formRevision
        self.inHand = inHand
    }
}

public struct FaceActOutcome: Codable, Sendable, Equatable {
    public var words: String?
    public var failure: WireFailure?
    public var effects: FaceEffects
    public var accepted: Bool
    public var committed: [FaceCommittedField]?
    public var undo: PartFace.Call?
    public var revision: String?
    public var decision: Decision?
    public enum Decision: String, Codable, Sendable { case recorded, waiting, otherwise }
    public init(words: String? = nil, failure: WireFailure? = nil, effects: FaceEffects, accepted: Bool = false,
                committed: [FaceCommittedField]? = nil, undo: PartFace.Call? = nil, revision: String? = nil) {
        self.words = words; self.failure = failure; self.effects = effects; self.committed = committed; self.undo = undo
        self.accepted = accepted
        self.revision = revision
    }
    public var unresolved: Bool { effects == .unknown || failure?.effects == .unknown || (failure == nil && !accepted) }

    public static func interrupted(_ error: any Error) -> Self {
        let failure: WireFailure
        if let known = error as? WireFailure { failure = known }
        else {
            failure = WireFailure(code: "page_reply_unconfirmed", message: "Not sure that went through.",
                                  cause: error.localizedDescription, effects: .unknown)
        }
        return Self(failure: failure, effects: failure.effects, committed: failure.committed)
    }

    public func wireValue() throws -> PartFace.Value { try JSONDecoder().decode(PartFace.Value.self, from: JSONEncoder().encode(self)) }
    public static func reply(_ reply: FaceActReply) throws -> Self {
        switch reply {
        case .pageOutcome(let outcome): return outcome
        case .result(let value): return try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
        case .failed(let failure), .refused(let failure): return .interrupted(failure)
        default:
            throw WireFailure(code: "page_reply_unconfirmed", message: "Not sure that went through.",
                              cause: nil, effects: .unknown)
        }
    }
}

public struct FaceCommittedField: Codable, Sendable, Equatable {
    public let id: String
    public let value: PartFace.Value?
    public init(id: String, value: PartFace.Value? = nil) { self.id = id; self.value = value }
}

public struct FaceActSettlement: Codable, Sendable {
    public let committed: [FaceCommittedField]?
    public let undo: PartFace.Call?
    public init(committed: [FaceCommittedField]? = nil, undo: PartFace.Call? = nil) { self.committed = committed; self.undo = undo }
}

public typealias FaceHandPlace = @MainActor () -> (hand: ConversationHand, page: String)?

@MainActor public protocol FaceDoor: Sendable {
    var hand: FaceHandPlace? { get }
    var cancellationLabel: String { get }
    var waitingOn: String { get }
    func open(_ link: String)
    func act(_ submission: FaceActSubmission) async -> FaceActOutcome
    func read(_ request: FaceReadRequest) async throws -> String
    func readFace(_ request: FaceReadRequest) async throws -> PartFace
    func releaseFace(_ request: FaceReadRequest) async
    func scoped(to item: String) -> any FaceDoor
}

extension FaceDoor {
    public var hand: FaceHandPlace? { nil }
    public func scoped(to item: String) -> any FaceDoor { self }
    public func releaseFace(_ request: FaceReadRequest) async {}
    public func readFace(_ request: FaceReadRequest) async throws -> PartFace {
        throw PartCallError(code: "page_read_unavailable", message: "This page cannot open more of itself here.")
    }
}

public struct ReadOnlyFaceDoor: FaceDoor {
    private let opening: (String) -> Void
    public let cancellationLabel = "Cancel"
    public let waitingOn = "the page"
    public init(open: @escaping (String) -> Void = { _ in }) { opening = open }
    public func open(_ link: String) { opening(link) }
    public func act(_ submission: FaceActSubmission) async -> FaceActOutcome {
        .interrupted(WireFailure(code: "read_only_page", message: "This page is only for reading, so nothing was sent.", cause: nil, effects: .none))
    }
    public func read(_ request: FaceReadRequest) async throws -> String {
        throw PartCallError(code: "read_unavailable", message: "This readout has no document reader.")
    }
}

public struct ClosureFaceDoor: FaceDoor {
    public let cancellationLabel: String
    public let waitingOn: String
    public let hand: FaceHandPlace?
    private let opening: (String) -> Void
    private let acting: (FaceActSubmission) async -> FaceActOutcome
    private let reading: (FaceReadRequest) async throws -> String
    private let pageReading: (FaceReadRequest) async throws -> PartFace
    private let pageReleasing: (FaceReadRequest) async -> Void
    private let scoping: ((String) -> any FaceDoor)?

    public init(open: @escaping (String) -> Void, cancellationLabel: String = "Cancel", waitingOn: String = "the document",
                read: @escaping (FaceReadRequest) async throws -> String = { _ in
                    throw PartCallError(code: "read_unavailable", message: "This page cannot open documents here.")
                },
                pageRead: @escaping (FaceReadRequest) async throws -> PartFace = { _ in
                    throw PartCallError(code: "page_read_unavailable", message: "This page cannot open more of itself here.")
                }, releaseFace: @escaping (FaceReadRequest) async -> Void = { _ in },
                scope: ((String) -> any FaceDoor)? = nil, hand: FaceHandPlace? = nil,
                perform: @escaping (FaceActSubmission) async -> FaceActOutcome) {
        opening = open
        acting = perform
        self.cancellationLabel = cancellationLabel
        self.waitingOn = waitingOn
        reading = read
        pageReading = pageRead
        pageReleasing = releaseFace
        scoping = scope
        self.hand = hand
    }

    public func open(_ link: String) { opening(link) }
    public func act(_ submission: FaceActSubmission) async -> FaceActOutcome { await acting(submission) }
    public func read(_ request: FaceReadRequest) async throws -> String { try await reading(request) }
    public func readFace(_ request: FaceReadRequest) async throws -> PartFace {
        do { return try await pageReading(request) }
        catch {
            guard let coded = PartCallError(coded: error) else { throw error }
            throw coded
        }
    }
    public func releaseFace(_ request: FaceReadRequest) async { await pageReleasing(request) }
    public func scoped(to item: String) -> any FaceDoor { scoping?(item) ?? self }
}
public struct FaceReadRequest: Codable, Sendable, Equatable {
    public var phoneDetail: Bool?
    public var scope: String {
        key + "/request:" + id.uuidString + (cursor.map { "/cursor:" + String($0.utf8.count) + ":" + $0 } ?? "")
    }
    public let id: UUID
    public let key: String
    public let expectedCall: PartFace.Call?
    public let revision: String?
    public let cursor: String?
    public let anchor: String?
    public let query: String?
    public init(id: UUID, key: String, expectedCall: PartFace.Call?, revision: String? = nil,
                cursor: String? = nil, anchor: String? = nil, query: String? = nil) {
        self.id = id; self.key = key; self.expectedCall = expectedCall; self.revision = revision
        self.cursor = cursor; self.anchor = anchor; self.query = query
    }
}
