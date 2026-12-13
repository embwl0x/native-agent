import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `TurnRunner+Attachments.swift` | Trust-gated images and bounded document excerpts; audio stays attached |

extension TurnRunner {
    nonisolated static func checkedImages(
        _ attachments: [MultimodalAttachment], dataRoot: URL
    ) throws -> (blocks: [LLMContentBlock], skipped: Int) {
        guard !attachments.isEmpty else { return ([], 0) }
        let allowed = try TrustCenter(dataRoot: dataRoot).loadMultimodalPolicyChecked().vision_api_calls
        var out: [LLMContentBlock] = []
        var skipped = 0
        for a in attachments {
            let type = a.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard type == "image" else { continue }
            guard !a.base64.isEmpty else { continue }
            guard allowed else { skipped += 1; continue }
            out.append(.image(
                mediaType: a.mime,
                base64: a.base64,
                name: a.name,
                byteSize: a.byteSize
            ))
        }
        return (out, skipped)
    }

    static let documentIngestionCharacterCap = 40_000

    static let turnDocumentCharacterBudget = 120_000

    struct TurnAttachmentInput: Sendable {
        let imageBlocks: [LLMContentBlock]
        let userMessage: String
        let queryUserMessage: String
    }

    nonisolated static func turnAttachmentInput(
        message: String,
        attachments: [MultimodalAttachment],
        dataRoot: URL,
        queryUserMessage: String? = nil,
        runId: String? = nil
    ) async throws -> TurnAttachmentInput {
        try Task.checkCancellation()
        let queryMessage = queryUserMessage ?? message
        if attachments.contains(where: {
            $0.mime.lowercased() == "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
                || ($0.name.map { ($0 as NSString).pathExtension.lowercased() } == "docx")
        }) {
            throw ChatOrchestrationError.underlying("DOCX attachments are not supported yet. Attach a PDF or text file instead.")
        }
        guard !attachments.isEmpty else {
            return TurnAttachmentInput(imageBlocks: [], userMessage: message, queryUserMessage: queryMessage)
        }
        var notes: [String] = []
        for (index, attachment) in attachments.enumerated() {
            guard let utterance = attachment.utterance else { continue }
            let reference = attachment.path ?? runId.map {
                attachmentURL(chatRoot: dataRoot.appendingPathComponent("chat"), runId: $0, index: index).path
            } ?? attachment.id
            notes.append(try utterance.evidence(audioReference: reference))
        }

        let (imageBlocks, skipped) = try checkedImages(attachments, dataRoot: dataRoot)
        if skipped > 0 {
            notes.append(
                "\(skipped) attached image(s) were skipped because Image understanding is off in Settings (settings.image_understanding). "
                + "tell the user why you could not view them. guessing would give them a description without image evidence.")
        }

        notes.append(contentsOf: try await documentAttachmentNotes(attachments, dataRoot: dataRoot, query: queryMessage))

        guard !notes.isEmpty else {
            return TurnAttachmentInput(imageBlocks: imageBlocks, userMessage: message, queryUserMessage: queryMessage)
        }
        let composed = ([message] + notes)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
        let composedQuery = ([queryMessage] + notes)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
        return TurnAttachmentInput(imageBlocks: imageBlocks, userMessage: composed, queryUserMessage: composedQuery)
    }

    nonisolated static func documentAttachmentNotes(
        _ attachments: [MultimodalAttachment],
        dataRoot: URL,
        query: String = ""
    ) async throws -> [String] {
        let pdfCount = attachments.filter { isPDFAttachment($0) }.count
        var notes: [String] = []
        let pdfAllowed = try pdfCount == 0
            || TrustCenter(dataRoot: dataRoot).loadMultimodalPolicyChecked().file_ingestion_pdf
        if pdfCount > 0, !pdfAllowed {
            notes.append(
                "\(pdfCount) PDF attachment(s) were skipped because Read PDFs is off in Settings (settings.pdf_reading). "
                + "tell the user why you could not read them. guessing would give them an account without document text.")
        }

        var remainingBudget = turnDocumentCharacterBudget
        var skippedForBudget = 0
        for attachment in attachments {
            let isPDF = isPDFAttachment(attachment)
            if isPDF, !pdfAllowed { continue }
            guard isPDF || isPlainTextAttachment(attachment) else { continue }
            guard remainingBudget > 0 else {
                skippedForBudget += 1
                continue
            }
            let label = isPDF ? "PDF" : "text file"
            let name = attachment.name ?? (isPDF ? "attachment.pdf" : "attachment.txt")
            guard let data = Data(base64Encoded: attachment.base64), !data.isEmpty else {
                notes.append(
                    "the attached \(label) \"\(name)\" was skipped because its bytes could not be read. "
                    + "tell the user what happened. guessing would give them an account without document text.")
                continue
            }
            if !isPDF, !attachmentBytesAreText(data) {
                notes.append(
                    "the attached \(label) \"\(name)\" was skipped because \(textSkipReason(.unreadableDocument)). "
                    + "tell the user what happened. guessing would give them an account without document text.")
                continue
            }
            try Task.checkCancellation()
            let extraction = if isPDF {
                await VisionKitTextRecognizer.withDocumentRequest { MacDocumentRead.extract(data: data, kind: .pdf, emptyPageOCR: $0) }
            } else { MacDocumentRead.extract(data: data, kind: .text, wholeText: true) }
            try Task.checkCancellation()
            switch extraction {
            case .failure(let failure):
                let reason = isPDF ? pdfSkipReason(failure) : textSkipReason(failure)
                notes.append(
                    "the attached \(label) \"\(name)\" was skipped because \(reason). "
                    + "tell the user what happened. guessing would give them an account without document text.")
            case .success(let extracted):
                var text = extracted.text
                if extracted.pages != nil {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let reason = extracted.hasIncompletePageCoverage
                            ? "the page reading was incomplete and recovered no text" : "no text was recognized on any page"
                        notes.append("[The attached PDF \"\(name)\" was skipped: \(reason).]")
                        continue
                    }
                    if extracted.truncated {
                        notes.append("[The attached PDF \"\(name)\" has partial text coverage. Only recovered text is available.]")
                    }
                }
                var cut = extracted.truncated
                let allowance = min(documentIngestionCharacterCap, remainingBudget)
                let fullCount = text.count
                var selected = false
                if text.count > allowance {
                    switch DocumentExcerpt.selected(text: text, query: query, allowance: allowance) {
                    case .passages(let excerpt):
                        text = excerpt
                        selected = true
                    case .noMatch:
                        notes.append(
                            "the attached \(label) \"\(name)\" exceeds this turn's allowance. no passages in the extracted text matched the request. "
                            + "ask for a specific section or location to read. guessing would give the user an account without document text.")
                        continue
                    case .unavailable(let reason):
                        notes.append(
                            "passage selection for the attached \(label) \"\(name)\" was unavailable. \(reason) "
                            + "ask for a specific section or location to read. guessing would give the user an account without document text.")
                        continue
                    }
                    cut = true
                }
                remainingBudget -= text.count
                let subject = isPDF ? "the attached PDF" : "the attached file"
                let header: String
                if selected {
                    header = "[Text of \(subject) \"\(name)\" — the passages of it that match "
                        + "this request, marked with their line numbers. The document is "
                        + "\(fullCount) characters; the passages below are what you were given. "
                        + "If you need a different part, say which and ask for it:]"
                } else if cut, !isPDF {
                    header = "[Text of \(subject) \"\(name)\", cut off after the first "
                        + "\(text.count) characters — there is more you were not given:]"
                } else {
                    header = "[Text of \(subject) \"\(name)\":]"
                }
                notes.append(header + "\n" + text)
            }
        }
        if skippedForBudget > 0 {
            notes.append(
                "\(skippedForBudget) further document attachment(s) were skipped because earlier documents used this turn's "
                + "\(turnDocumentCharacterBudget)-character budget. tell the user what happened and offer to take them one at a time. "
                + "guessing would give them an account without document text.")
        }
        return notes
    }

    nonisolated static func isPDFAttachment(_ attachment: MultimodalAttachment) -> Bool {
        let mime = attachment.mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = (attachment.name ?? "").lowercased()
        return mime == "application/pdf" || name.hasSuffix(".pdf")
    }

    nonisolated static func attachmentBytesAreText(_ data: Data) -> Bool {
        if String(data: data, encoding: .utf8) != nil { return true }
        let bom = [UInt8](data.prefix(2))
        guard bom.count == 2, bom == [0xFF, 0xFE] || bom == [0xFE, 0xFF] else { return false }
        return String(data: data, encoding: .utf16) != nil
    }

    nonisolated static func isPlainTextAttachment(_ attachment: MultimodalAttachment) -> Bool {
        let type = attachment.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard type != "image" else { return false }
        let mime = attachment.mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = (attachment.name ?? "").lowercased()
        guard mime != "application/pdf", !name.hasSuffix(".pdf") else { return false }
        if !name.isEmpty, MacDocumentRead.kind(forPath: name) == .text { return true }
        if mime.hasPrefix("text/") { return true }
        return mime == "application/json" || mime == "application/xml"
    }

    nonisolated static func textSkipReason(_ failure: MacDocumentRead.ExtractionFailure) -> String {
        switch failure {
        case .fileTooLarge: return "it is too large to read in one go"
        case .unreadableDocument, .unreadableTextEncoding: return "its bytes are not readable text"
        case .noTextInDocument: return "it is empty"
        default: return "its text could not be extracted"
        }
    }

    nonisolated static func pdfSkipReason(_ failure: MacDocumentRead.ExtractionFailure) -> String {
        switch failure {
        case .fileTooLarge: return "it is too large to read in one go"
        case .encryptedDocument: return "it is password-protected"
        case .noTextInDocument: return "it has no text layer — it is pictures of pages, not characters"
        default: return "its text could not be extracted"
        }
    }
}
