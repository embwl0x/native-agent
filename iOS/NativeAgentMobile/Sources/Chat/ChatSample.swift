import Foundation
import NativeAgentShared
// Blueprint: | `ChatSample.swift` | The made-up conversation a debug build shows when it is launched with `-chatSample`: its messages, records, approvals and queue |

@MainActor
enum ChatSample {
    #if DEBUG
    static let isOn = ProcessInfo.processInfo.arguments.contains("-chatSample")

    static func wants(_ part: String) -> Bool { isOn && ProcessInfo.processInfo.arguments.contains(part) }

    static func words(after part: String) -> String? {
        let said = ProcessInfo.processInfo.arguments
        guard let index = said.firstIndex(of: part), said.indices.contains(index + 1) else { return nil }
        return said[index + 1]
    }

    static var isStreaming: Bool { wants("-chatSampleStreaming") }

    static var messages: [ChatMessage] {
        let words: [(ChatMessage.Role, String)] = [
            (.user, "What does tomorrow look like?"),
            (.assistant, "Two meetings, both before noon. The afternoon is open."),
            (.user, "Can you plan around the rain?"),
            (.assistant, "It clears by two. Write in the morning, then take your walk."),
            (.user, "Good. Give me a short plan."),
            (.assistant, """
                Here’s tomorrow:

                1. **Finish the outline** by 11
                2. **Call Sam** before lunch
                3. **Walk the river path** at 2

                Your draft is open on the Mac, right where you stopped.
                """)
        ]
        var messages = words.enumerated().map { index, said in
            ChatMessage(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index + 1))), role: said.0, text: said.1)
        }
        if wants("-chatSampleStreaming") {
            messages.append(ChatMessage(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7)),
                                        role: .assistant, text: wants("-chatSampleExtras") ? "" : "Writing the next step…", isStreaming: true))
        }
        return messages
    }

    static var records: [ChatMessageRecord] {
        let extras = wants("-chatSampleExtras")
        var records: [ChatMessageRecord] = []
        func add(_ id: String, _ role: String, _ content: String, minute: Int, face: TranscriptRowFace? = nil, approvalId: String? = nil) {
            var metadata: ChatMessageMetadata?
            if let approvalId {
                metadata = ChatMessageMetadata()
                metadata?.approvalId = approvalId
            }
            var record = ChatMessageRecord(id: id, sessionId: nil, role: role, content: content,
                                           createdAt: String(format: "2026-11-04T09:%02d:00Z", minute), runId: nil, source: nil,
                                           metadata: metadata)
            record.face = face
            records.append(record)
        }
        for (index, message) in messages.prefix(6).enumerated() {
            if extras, index == 3 {
                add("sample-tool-1", "tool", "", minute: 5, face: .init(seat: .left, line: "Checked tomorrow's calendar"))
                add("sample-tool-2", "tool", "", minute: 5, face: .init(seat: .left, line: "Checked the weather"))
                add("sample-approval", "tool", "", minute: 6, face: .init(seat: .left, asks: true), approvalId: "sample-approval")
            }
            add(message.id.uuidString, message.role.rawValue, message.text, minute: index * 2,
                face: .init(seat: message.role == .user ? .right : .left))
        }
        return records
    }

    static var approvals: [ApprovalRequest] {
        guard wants("-chatSampleExtras") else { return [] }
        return [ApprovalRequest(id: "sample-approval", title: "Add a calendar block",
                                action: "calendar_create", risk: "medium",
                                reason: "Tomorrow 9–11 AM, “Outline”, on your personal calendar.",
                                status: "pending",
                                payloadPreview: #"{"input":{"calendar":"Personal","title":"Outline","eventId":"evt_77"}}"#,
                                localOnly: false, remoteResolvable: true),
                ApprovalRequest(id: "sample-approval-hygiene", title: "",
                                action: "self_improvement.apply", risk: "medium",
                                reason: """
                                    [run_memory_hygiene] Run memory hygiene to consolidate duplicates and clear test-derived noise before it settles into \
                                    long-term memory.
                                    """,
                                status: "pending", localOnly: true, remoteResolvable: false)]
    }

    static var queue: [OutgoingSend] {
        guard wants("-chatSampleExtras") else { return [] }
        return ["Also remind me to call Sam", "And pick a walking route"].map {
            OutgoingSend(id: UUID(), sessionID: nil, text: $0, controls: .phone,
                         attachments: [], createdAt: Date(), pairingFingerprint: "chat-sample")
        }
    }
    #else
    static let isOn = false
    static let isStreaming = false
    static let messages: [ChatMessage] = []
    static let records: [ChatMessageRecord] = []
    static let approvals: [ApprovalRequest] = []
    static let queue: [OutgoingSend] = []
    #endif
}
