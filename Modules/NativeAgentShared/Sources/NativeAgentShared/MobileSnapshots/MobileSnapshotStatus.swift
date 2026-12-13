import Foundation
import Compression
// Blueprint: | `MobileSnapshotStatus.swift` | `NAMobileSnapshotGroup`, `groups`: live phone snapshot input declarations |

public enum NAMobileSnapshotGroup: String, CaseIterable, Codable, Sendable {
    case core
    case catalog
    case chat
    case desk
    case activity
    case advanced
    case work
    case faces

    public var statusKey: String {
        "mobile_snapshot_\(rawValue)_v1"
    }

    public var filenames: [String] {
        switch self {
        case .core:
            [
                "trust_policy.json",
                "mac_integration_permissions.json",
                "personality.json",
                "voice_preference.json",
                "health.json",
                "organism_living_status.json",
                "sessions.json",
                "pinned_chat_sessions.json",
                "connectors.json",
                "telegram.json",
                "providers.json",
                "model_preferences.json",
                "approvals.json",
                "ui_layout.json",
                "snapshot_staleness.json",
            ]
        case .catalog:
            [
                "tools_snapshot.json",
            ]
        case .chat:
            [
                "chat_transcripts.json",
            ]
        case .desk:
            ["work_overview.json"]
        case .work:
            ["work_activity.json"]
        case .faces:
            ["faces.json"]
        case .activity:
            [
                "memory_proposals.json",
                "inbox.json",
            ]
        case .advanced:
            [
                "turn_summaries.json",
                "knowledge_graph.json",
                "runs.json",
                "helpers_agents.json",
            ]
        }
    }

    public static let retiredFilenames: Set<String> = [
        "desk.json", "desk_bounds.json", "desk_details.json", "memories.json", "skills_snapshot.json", "training_proposals.json",
    ]

    public static func groups(containingAny filenames: Set<String>) -> Set<Self> {
        Set(allCases.filter { !filenames.isDisjoint(with: $0.filenames) })
    }

    public static func stalePageMessage(_ group: String, recovery: String? = nil) -> String {
        return "\(snapshotPageName(group)) hasn’t updated; the last received data is still available. "
            + (recovery ?? "Open Connection in Settings to check the Mac link.")
    }

    public static func snapshotPageName(_ filename: String) -> String {
        let group = filename.replacingOccurrences(of: ".json", with: "")
        let known = [
            "desk": "Desk", "work_overview": "Desk", "inbox": "Inbox",
            "approvals": "Approvals", "work_activity": "Activity",
            "providers": "Providers", "connectors": "Connectors", "health": "Health", "trust_policy": "Trust",
            "sessions": "Chat", "chat_sessions": "Chat", "chat_transcripts": "Chat",
            "pinned_chat_sessions": "Chat", "memory_proposals": "Memory proposals",
            "organism_living_status": "Status", "helpers_agents": "Helpers and Agents", "telegram": "Telegram",
            "tools_snapshot": "Skills & Tools", "model_preferences": "Providers",
            "ui_layout": "Layout",
        ]
        return known[group] ?? group.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public static func stalenessMessages(_ markers: [String: String]) -> [String: String] {
        markers.filter { !$0.key.hasPrefix("_") }.reduce(into: [:]) { messages, entry in
            messages[entry.key] = markers["_message.\(entry.key)"] ?? stalePageMessage(entry.key)
        }
    }
}

private struct NAMobileSnapshotPayload: Codable {
    var files: [String: Data]
}

private struct NAMobileSnapshotEnvelope: Codable {
    var version: Int
    var group: NAMobileSnapshotGroup
    var encoding: String
    var uncompressedBytes: Int
    var payloadSHA256: String
    var payloadBase64: String
}

public enum NAMobileSnapshotStatusCodec {
    public static let currentVersion = 1
    public static let maximumStatusBytes = 800 * 1024
    public static let maximumUncompressedBytes = 8 * 1024 * 1024

    public static func encode(
        group: NAMobileSnapshotGroup,
        files: [String: Data]
    ) throws -> String {
        let allowed = Set(group.filenames)
        guard !files.isEmpty,
              files.keys.allSatisfy({ allowed.contains($0) }) else {
            throw DeviceSyncError.underlying(
                message: "mobile snapshot \(group.rawValue) contained an unsupported or empty file set"
            )
        }
        let payloadEncoder = JSONEncoder()
        payloadEncoder.outputFormatting = [.sortedKeys]
        let payload = try payloadEncoder.encode(NAMobileSnapshotPayload(files: files))
        guard payload.count <= maximumUncompressedBytes else {
            throw DeviceSyncError.payloadTooLarge(
                actualBytes: payload.count,
                maximumBytes: maximumUncompressedBytes
            )
        }
        let compressed = try zlibCompress(payload)
        let envelope = NAMobileSnapshotEnvelope(
            version: currentVersion,
            group: group,
            encoding: "zlib+base64",
            uncompressedBytes: payload.count,
            payloadSHA256: SHA256Hex.of(payload),
            payloadBase64: compressed.base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(envelope)
        guard encoded.count <= maximumStatusBytes else {
            throw DeviceSyncError.payloadTooLarge(
                actualBytes: encoded.count,
                maximumBytes: maximumStatusBytes
            )
        }
        guard let value = String(data: encoded, encoding: .utf8) else {
            throw DeviceSyncError.underlying(
                message: "mobile snapshot status was not UTF-8 encodable"
            )
        }
        return value
    }

    public static func decode(
        _ value: String,
        expectedGroup: NAMobileSnapshotGroup
    ) throws -> [String: Data] {
        let encoded = Data(value.utf8)
        guard encoded.count <= maximumStatusBytes else {
            throw DeviceSyncError.payloadTooLarge(
                actualBytes: encoded.count,
                maximumBytes: maximumStatusBytes
            )
        }
        let envelope = try JSONDecoder().decode(NAMobileSnapshotEnvelope.self, from: encoded)
        guard envelope.version == currentVersion,
              envelope.group == expectedGroup,
              envelope.encoding == "zlib+base64",
              envelope.uncompressedBytes >= 0,
              envelope.uncompressedBytes <= maximumUncompressedBytes,
              let compressed = Data(base64Encoded: envelope.payloadBase64) else {
            throw DeviceSyncError.underlying(message: "invalid mobile snapshot envelope")
        }
        let payload = try zlibDecompress(
            compressed,
            expectedByteCount: envelope.uncompressedBytes
        )
        guard SHA256Hex.of(payload) == envelope.payloadSHA256 else {
            throw DeviceSyncError.underlying(message: "mobile snapshot payload digest mismatch")
        }
        let decoded = try JSONDecoder().decode(NAMobileSnapshotPayload.self, from: payload)
        let files = decoded.files.filter { !NAMobileSnapshotGroup.retiredFilenames.contains($0.key) }
        let accepted = Set(expectedGroup.filenames)
        guard !decoded.files.isEmpty,
              files.keys.allSatisfy({ accepted.contains($0) && URL(fileURLWithPath: $0).lastPathComponent == $0 }) else {
            throw DeviceSyncError.underlying(message: "mobile snapshot contained an unsupported filename")
        }
        return files
    }

    private static func zlibCompress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        let destinationCapacity = max(data.count + 64 * 1024, 1024)
        var destination = Data(count: destinationCapacity)
        let encodedCount = unsafe data.withUnsafeBytes { source in
            unsafe destination.withUnsafeMutableBytes { output in
                unsafe compression_encode_buffer(
                    output.bindMemory(to: UInt8.self).baseAddress!,
                    destinationCapacity,
                    source.bindMemory(to: UInt8.self).baseAddress!,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0 else {
            throw DeviceSyncError.underlying(message: "mobile snapshot compression failed")
        }
        destination.count = encodedCount
        return destination
    }

    private static func zlibDecompress(
        _ data: Data,
        expectedByteCount: Int
    ) throws -> Data {
        guard expectedByteCount > 0 else {
            guard data.isEmpty else {
                throw DeviceSyncError.underlying(message: "invalid empty mobile snapshot payload")
            }
            return Data()
        }
        var destination = Data(count: expectedByteCount)
        let decodedCount = unsafe data.withUnsafeBytes { source in
            unsafe destination.withUnsafeMutableBytes { output in
                unsafe compression_decode_buffer(
                    output.bindMemory(to: UInt8.self).baseAddress!,
                    expectedByteCount,
                    source.bindMemory(to: UInt8.self).baseAddress!,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedByteCount else {
            throw DeviceSyncError.underlying(message: "mobile snapshot decompression failed")
        }
        return destination
    }
}
