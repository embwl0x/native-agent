import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore

// Blueprint: | `DreamProvenance.swift` | `DreamEntryProvenance`, `DreamClaimSection`, `DreamSourceRef`. |

public struct DreamClaimSection<Claim: Sendable>: Sendable {
    public let content: String
    public let claims: [Claim]
    public let unavailable: String?
}

public struct DreamSourceRef: Sendable, Equatable {
    public var kind: String
    public var id: String
    public var sessionID: String?
    public var livedDate: String
    public var messageID: String?

    public init(kind: String, id: String, sessionID: String? = nil, livedDate: String, messageID: String? = nil) {
        self.kind = kind
        self.id = id
        self.sessionID = sessionID
        self.livedDate = livedDate
        self.messageID = messageID
    }

    public var reference: String {
        "\(kind):\(sessionID.map { $0 + "/" } ?? "")\(id)\(messageID.map { "#message:" + $0 } ?? "")@\(livedDate)"
    }
}

public struct DreamEntryProvenance: Sendable, Codable, Equatable {
    public var quote: String
    public var sourceRefs: [String]

    private enum CodingKeys: String, CodingKey {
        case quote
        case sourceRefs = "source_refs"
    }

    private static let prefix = "<!-- claim-sources "
    private static let peersPrefix = "<!-- dream-peers "

    static func peerIds(in content: String) -> [String]? {
        let lines = DreamNight.lines(in: content)
        guard !lines.contains(where: { $0.first?.isWhitespace == true && DreamNight.hasReservedHeading($0) }) else {
            return nil
        }
        let markers = lines.filter { $0.hasPrefix(peersPrefix) }
        guard !markers.isEmpty, markers.count >= max(1, DreamNight(content).dreams.count) else { return nil }
        return CognitiveReflectionCause.unionPeerIds(markers.map { line in
            guard line.hasSuffix(" -->") else { return nil }
            return try? JSONDecoder().decode([String].self, from: Data(line.dropFirst(peersPrefix.count).dropLast(4).utf8))
        })
    }

    static func peerBlock(_ peers: [String]?) throws -> String {
        "\(peersPrefix)\(String(decoding: try JSONEncoder().encode(peers), as: UTF8.self)) -->\n"
    }

    static func transcriptCause(_ row: [String: JSONValue]) -> CognitiveReflectionCause? {
        guard case .string(let role)? = row["role"] else { return nil }
        guard ["user", "assistant"].contains(role), case .string(let content)? = row["content"] else { return nil }
        return CognitiveReflectionCause(text: "\(role):\n\(content)", sourcePeerIds: [])
    }

    static func resolveSources(_ refs: Set<String>, dataRoot: URL,
        messages: [String: (session: String, row: [String: JSONValue])]
    ) async throws -> [String: CognitiveReflectionCause] {
        var material: [String: CognitiveReflectionCause] = [:]
        var journal: [StudioJournalEntry]?
        for ref in refs.sorted() {
            if let message = messages[ref] {
                material[ref] = transcriptCause(message.row)
                continue
            }
            let parts = undated(ref).split(separator: ":", maxSplits: 1)
            guard parts.count == 2, String(parts[0]) == CognitiveSubjectReference.studioEntryType else { continue }
            let entryID = String(parts[1])
            if journal == nil { journal = try await StudioStore(dataRoot: dataRoot).journalEntriesIncludingArchive() }
            if let entry = journal?.first(where: { $0.id == entryID }) {
                material[ref] = CognitiveReflectionCause(text: String(decoding: try entry.toJSON().serializedData(pretty: true), as: UTF8.self),
                    sourcePeerIds: [])
            }
        }
        return material
    }

    static func undated(_ reference: String) -> String {
        reference.lastIndex(of: "@").map { String(reference[..<$0]) } ?? reference
    }

    static func plain(_ text: String) -> String {
        let straight = text.map { char -> Character in
            switch char {
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{00AB}", "\u{00BB}": return "\""
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{2032}": return "'"
            default: return char
            }
        }
        return String(straight).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func checkProse(_ content: String) throws {
        guard !content.contains("<!-- claim-sources"), !content.contains("<!-- dream-peers"),
              !content.contains(DreamPendingWork.identityPrefix),
              !DreamNight.lines(in: content).dropFirst().contains(where: DreamNight.hasReservedHeading) else {
            throw NSError(domain: "NativeAgent.DreamEntryProvenance", code: 1, userInfo: [NSLocalizedDescriptionKey:
                """
                    The dream's claim check refused the model's reply: its prose contains reserved dream metadata or a section heading. Nothing was written; \
                    the night stays owed and the next run retries it.
                    """])
        }
    }

    static func renderBlock(_ claims: [DreamClaim], content: String, sources: [DreamSourceRef], dropped: inout [String]) throws -> String {
        try checkProse(content)
        let canonical = Dictionary(sources.map { (undated($0.reference), $0.reference) }, uniquingKeysWith: { first, _ in first })
        let prose = plain(content)
        var result = ""
        for (index, original) in claims.enumerated() {
            let claim = original.provenance
            let quote = "claims[\(index)] \"" + String(DreamPart.redact(claim.quote).prefix(80)) + "\""
            guard !claim.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { dropped.append("claims[\(index)] has an empty quote"); continue }
            guard prose.contains(plain(claim.quote)) else { dropped.append(quote + " is not in the dream's prose"); continue }
            let unbound = claim.sourceRefs.filter { canonical[undated($0)] == nil }
            guard unbound.isEmpty else {
                dropped.append(quote + " cites sources this dream did not read: " + unbound.prefix(5).map(DreamPart.redact).joined(separator: ", "))
                continue
            }
            var admitted = original
            admitted.provenance.sourceRefs = claim.sourceRefs.compactMap { canonical[undated($0)] }
            let data = try JSONEncoder().encode(admitted)
            result += "\(prefix)\(String(decoding: data, as: UTF8.self)) -->\n"
        }
        return result
    }

    static func readClaims(in content: String) -> [DreamClaimSection<DreamClaim>] {
        let decoder = JSONDecoder()
        let lines = DreamNight.lines(in: content)
        let starts = [0] + lines.indices.filter { $0 > 0 && DreamNight.againStamp(in: lines[$0]) != nil }
        return starts.enumerated().map { sectionIndex, start in
            let end = sectionIndex + 1 < starts.count ? starts[sectionIndex + 1] : lines.count
            let body = lines[start..<end].filter { !$0.hasPrefix(DreamPendingWork.identityPrefix) }.joined(separator: "\n")
            var claims: [DreamClaim] = []
            var unavailable: String?
            var blockStarted = false
            for index in start..<end {
                let line = lines[index]
                if line.hasPrefix("<!-- claim-sources") {
                    blockStarted = true
                    do {
                        guard line.hasPrefix(prefix), line.hasSuffix(" -->") else {
                            throw PersistenceCoreError.ioFailure("malformed claim-sources delimiter")
                        }
                        let data = Data(line.dropFirst(prefix.count).dropLast(4).utf8)
                        claims.append(try decoder.decode(DreamClaim.self, from: data))
                    } catch {
                        unavailable = "section \(sectionIndex + 1) (starts at line \(start + 1)), claim line \(index + 1): \(error)"
                        break
                    }
                } else if blockStarted, !line.trimmingCharacters(in: .whitespaces).isEmpty,
                          !(line.hasPrefix("<!-- dream-consumed-through: ") && line.hasSuffix(" -->")),
                          !(line.hasPrefix(DreamPendingWork.identityPrefix) && line.hasSuffix(" -->")) {
                    unavailable = "section \(sectionIndex + 1) (starts at line \(start + 1)), line \(index + 1): claim block is not trailing"
                    break
                }
            }
            return DreamClaimSection(content: body,
                claims: unavailable == nil ? claims : [], unavailable: unavailable)
        }
    }

    public static func dateStem(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
