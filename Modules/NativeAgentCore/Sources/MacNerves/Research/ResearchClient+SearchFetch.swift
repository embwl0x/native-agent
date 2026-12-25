import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResearchClient+SearchFetch.swift` | Checked web search, HTTP fetch and document extraction |

extension ResearchClient {
    public nonisolated static func checkedSearxngBaseURL(root: URL) throws -> String? {
        let path = root.appendingPathComponent("research", isDirectory: true)
            .appendingPathComponent("config.json")
        do {
            let object = try Self.checkedSearchConfiguration(Self.searchConfigurationBytes(at: path))
            return object["searxng_base_url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw ToolFailureError(
                "Search configuration is unreadable or malformed. Use setting.set for research.search_url with the SearXNG address.",
                effects: .none, owner: path.path, recovery: .repair)
        }
    }

    static func localServerIsDown(_ error: Error, url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "")
            && (error as? URLError)?.code == .cannotConnectToHost
    }

    public func search(query: String, categories: String? = nil, timeRange: String? = nil) async throws -> ResearchSearchResponse {
        guard let configured = try Self.checkedSearxngBaseURL(root: receiptsDir.deletingLastPathComponent()),
              !configured.isEmpty else { throw ResearchClientError.notConfigured }
        let base = try Self.normalizedSearXNGBaseURL(configured)

        var parameters = [("q", query), ("format", "json")]
        if let categories, !categories.isEmpty { parameters.append(("categories", categories)) }
        if let timeRange, ["day", "week", "month", "year"].contains(timeRange) {
            parameters.append(("time_range", timeRange))
        }
        guard let url = makeURL(base: base, path: "/search", query: parameters) else {
            throw ResearchClientError.malformedResponse("could not build SearXNG /search URL")
        }
        let response: ResearchHTTPResponse
        do {
            do { response = try await http.getBounded(url: url, timeout: 25, maxBytes: 1_000_000) }
            catch let error as URLError where error.code == .networkConnectionLost {
                response = try await http.getBounded(url: url, timeout: 25, maxBytes: 1_000_000)
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if Self.localServerIsDown(error, url: url) {
                throw ResearchClientError.localServerNotRunning(url.absoluteString)
            }
            throw ResearchClientError.transportFailure(error, url: url)
        }
        try Task.checkCancellation()
        if response.status == 206 {
            throw ResearchClientError.malformedResponse("SearXNG returned only part of its response (HTTP 206)")
        }
        if !(200...299).contains(response.status) {
            throw ResearchClientError.httpStatus(response.status)
        }
        guard !response.truncated else {
            throw ResearchClientError.malformedResponse("SearXNG response exceeds 1,000,000 bytes")
        }
        return try ResearchSearchResponse(data: response.body)
    }


    public func fetchURL(_ url: String, turn: Turn) async throws -> ResearchFetchRecord {
        try Task.checkCancellation()
        guard let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ResearchClientError.malformedResponse("Only http/https URLs are allowed")
        }
        let publicOrigin = try await BoundedResearchDownload.resolving { try BoundedResearchDownload.publicAddress(parsed) }
        func get(_ asked: URL) async throws -> ResearchHTTPResponse {
            let target = try BoundedResearchDownload.fetchAddress(asked)
            let response: ResearchHTTPResponse
            do {
                response = try await http.getBounded(url: target, timeout: 30, maxBytes: MacDocumentRead.maxFileBytes,
                                                     publicOrigin: publicOrigin, resourceTimeout: .infinity)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw ResearchClientError.transportFailure(error, url: target)
            }
            try Task.checkCancellation()
            guard (200...299).contains(response.status) else {
                throw ResearchClientError.httpStatus(response.status)
            }
            return response
        }
        func mimeOf(_ response: ResearchHTTPResponse) -> String {
            response.contentType?.split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        }
        func read(_ response: ResearchHTTPResponse, base: URL) throws
            -> (pdf: Bool, supported: Bool, decoding: ResearchTextDecoding, html: ResearchHTMLExtraction.Evidence?) {
            let mime = mimeOf(response)
            let pdf = mime == "application/pdf" || response.body.starts(with: Data("%PDF-".utf8))
            let supported = mime.isEmpty || mime.hasPrefix("text/") || mime == "application/json"
                || mime.hasSuffix("+json") || mime == "application/xml" || mime.hasSuffix("+xml")
            let decoding = supported && !pdf
                ? ResearchTextDecoding.decode(response.body, contentType: response.contentType, mime: mime, truncated: response.partial)
                : ResearchTextDecoding(text: nil, declaredCharset: nil, encoding: nil, source: "not_applicable", discardedTerminalBytes: 0, error: nil)
            try Task.checkCancellation()
            let html = mime.contains("html") ? try decoding.text.map { try ResearchHTMLExtraction($0, base: base).extract() } : nil
            return (pdf, supported, decoding, html)
        }
        var response = try await get(parsed)
        var finalURL = response.finalURL
        var document = try read(response, base: finalURL ?? parsed)
        if !response.partial, let next = document.html?.refresh, next.absoluteString != (finalURL ?? parsed).absoluteString {
            try await BoundedResearchDownload.resolving { try BoundedResearchDownload.checkRedirect(next, publicOrigin: publicOrigin) }
            response = try await get(next)
            finalURL = response.finalURL ?? next
            document = try read(response, base: finalURL ?? next)
        }
        let (looksLikePDF, supported, decoding, htmlEvidence) = document
        var pdfPages: Int?
        var textTruncated = false
        var extracted = false
        let status: String
        let text: String
        if looksLikePDF, response.partial {
            status = response.observedBytes > response.body.count ? MacDocumentRead.ExtractionFailure.fileTooLarge.rawValue : "transfer_interrupted"
            text = ""
        } else if looksLikePDF {
            switch MacDocumentRead.extract(data: response.body, kind: .pdf) {
            case .success(let document):
                extracted = true
                status = "pdf_text"; text = document.text
                pdfPages = document.pages; textTruncated = document.truncated
            case .failure(let failure):
                status = failure.rawValue; text = ""
            }
        } else if !supported {
            status = "unsupported_content_type"; text = ""
        } else if let decoded = decoding.text {
            extracted = true
            text = htmlEvidence?.text ?? decoded
            status = text.isEmpty ? "empty_text" : (htmlEvidence == nil ? "plain_text" : "html_text")
        } else {
            status = "unsupported_text_encoding"; text = ""
        }
        try Task.checkCancellation()
        let thinPage = !response.partial && extracted && (response.status == 203
            || (htmlEvidence.map { evidence in
                evidence.bodyCharacters == 0
                    || (evidence.bodyCharacters < 400 && evidence.scripts > 0)
                    || (evidence.scripts > 0 && evidence.bodyCharacters < 8_000
                        && evidence.bodyCharacters * 50 < response.body.count)
                    || evidence.requiresJavaScript
            } ?? false))
        let complete = !response.partial && extracted && !thinPage && !textTruncated
        let hint: JSONValue = thinPage ? .string("Thin HTTP text. Only a URL read also asks Chrome.") : .null
        var verdict: [String: JSONValue] = ["status": .string(extracted ? (complete ? "completed" : (text.isEmpty ? "failed" : "partial")) : "failed")]
        if !extracted { verdict["reason"] = .string(status) }
        else if response.partial {
            let interrupted = response.status == 206 ? "partial_response" : "transfer_interrupted"
            verdict["reason"] = .string(response.observedBytes > response.body.count ? "body_byte_limit" : interrupted)
        } else if thinPage { verdict["reason"] = .string("thin_page"); verdict["hint"] = hint }
        else if !complete && text.isEmpty { verdict["reason"] = .string("incomplete_empty_extraction") }
        let coverage: JSONValue = .object([
            "requested_url": .string(url),
            "final_url": finalURL.map { .string($0.absoluteString) } ?? .null,
            "content_type": response.contentType.map(JSONValue.string) ?? .null,
            "http_status": .int(Int64(response.status)),
            "retained_body_bytes": .int(Int64(response.body.count)),
            "observed_body_bytes": .int(Int64(response.observedBytes)),
            "body_byte_limit": .int(Int64(MacDocumentRead.maxFileBytes)),
            "body_truncated": .bool(response.partial),
            "response_complete": .bool(!response.partial),
            "extraction_status": .string(status),
            "declared_charset": decoding.declaredCharset.map(JSONValue.string) ?? .null,
            "decoded_encoding": decoding.encoding.map(JSONValue.string) ?? .null,
            "encoding_source": .string(decoding.source),
            "discarded_terminal_bytes": .int(Int64(decoding.discardedTerminalBytes)),
            "encoding_error": decoding.error.map(JSONValue.string) ?? .null,
            "extracted_characters": .int(Int64(text.count)),
            "html_script_characters": .int(Int64(htmlEvidence?.scriptCharacters ?? 0)),
            "html_canvas_elements": .int(Int64(htmlEvidence?.canvases ?? 0)),
            "html_script_elements": .int(Int64(htmlEvidence?.scripts ?? 0)),
            "html_body_characters": htmlEvidence.map { .int(Int64($0.bodyCharacters)) } ?? .null,
            "reading_order": htmlEvidence.map { evidence in
                JSONValue.array(evidence.readingOrder.map { .object(["part": .string($0.part), "characters": .int(Int64($0.characters))]) })
            } ?? .null,
            "pdf_pages": pdfPages.map { .int(Int64($0)) } ?? .null,
            "thin_page": .bool(thinPage),
            "hint": hint,
            "text_truncated": .bool(textTruncated),
            "complete": .bool(complete),
            "note": .string(extracted
                ? "I omit scripts, navigation, footers and hidden HTML. Paging cannot recover a cut transfer."
                : "I couldn’t extract text. The page may still have content. Check the content type and encoding."),
        ])
        let sourceID = UUID().uuidString.lowercased()
        let receiptPath = receiptURL(sourceID)
        let sourceReceipt: JSONValue = .object([
            "path": .string(receiptPath.path),
            "purpose": .string("web.read takes source_id with find during the original turn."),
            "source_id": .string(sourceID),
            "contents": .string("Retained text and coverage only. Unread content is unknown."),
            "retention": .string("Newest \(Self.receiptRetentionLimit) search and fetch receipts. May be removed sooner."),
            "read_tool": .string("app"),
            "access": .string("I can use files.read with path under normal file permissions."),
        ])
        let record = ResearchFetchRecord(
            id: sourceID, url: url, text: text, createdAt: NativeTimestampFormat.fractionalUTCOffset(Date()), verdict: verdict,
            retentionDirectory: receiptsDir, coverage: coverage, sourceReceipt: sourceReceipt, title: htmlEvidence?.title
        )
        try Task.checkCancellation()
        let data = try await DurableFiles.writeJSONReturningBytes(record.toJSON(), to: receiptPath)
        turn.rememberWebReceipt(sourceID, bytes: data.count, digest: SHA256Hex.of(data))
        pruneReceiptsIfNeeded()
        return record
    }


    private static let namedHTMLEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}",
        "hellip": "\u{2026}", "mdash": "\u{2014}", "ndash": "\u{2013}", "rsquo": "\u{2019}",
        "lsquo": "\u{2018}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "deg": "\u{00B0}",
        "euro": "\u{20AC}", "pound": "\u{00A3}", "cent": "\u{00A2}", "yen": "\u{00A5}",
        "bull": "\u{2022}", "middot": "\u{00B7}", "sect": "\u{00A7}", "para": "\u{00B6}",
        "laquo": "\u{00AB}", "raquo": "\u{00BB}", "times": "\u{00D7}", "divide": "\u{00F7}",
        "plusmn": "\u{00B1}", "frac12": "\u{00BD}", "frac14": "\u{00BC}", "frac34": "\u{00BE}",
        "dagger": "\u{2020}", "Dagger": "\u{2021}", "permil": "\u{2030}",
        "prime": "\u{2032}", "Prime": "\u{2033}", "infin": "\u{221E}",
        "larr": "\u{2190}", "uarr": "\u{2191}", "rarr": "\u{2192}", "darr": "\u{2193}",
        "harr": "\u{2194}", "hearts": "\u{2665}", "spades": "\u{2660}",
        "clubs": "\u{2663}", "diams": "\u{2666}", "ensp": "\u{2002}", "emsp": "\u{2003}",
        "thinsp": "\u{2009}", "shy": "\u{00AD}", "macr": "\u{00AF}", "micro": "\u{00B5}",
        "sup1": "\u{00B9}", "sup2": "\u{00B2}", "sup3": "\u{00B3}", "ordm": "\u{00BA}",
        "ordf": "\u{00AA}", "iexcl": "\u{00A1}", "iquest": "\u{00BF}",
        "agrave": "\u{00E0}", "aacute": "\u{00E1}", "acirc": "\u{00E2}",
        "atilde": "\u{00E3}", "auml": "\u{00E4}", "aring": "\u{00E5}",
        "aelig": "\u{00E6}", "ccedil": "\u{00E7}", "egrave": "\u{00E8}",
        "eacute": "\u{00E9}", "ecirc": "\u{00EA}", "euml": "\u{00EB}",
        "iacute": "\u{00ED}", "ntilde": "\u{00F1}", "oacute": "\u{00F3}",
        "ouml": "\u{00F6}", "uacute": "\u{00FA}", "uuml": "\u{00FC}",
        "szlig": "\u{00DF}",
    ]

    static func decodeHTMLEntities(_ s: String) throws -> String {
        try Task.checkCancellation()
        let bytes = s.utf8
        guard bytes.contains(38) else { return s }
        var out = "", start = bytes.startIndex, i = start, steps = 0
        while i < bytes.endIndex {
            if steps.isMultiple(of: 8192) { try Task.checkCancellation() }
            steps += 1
            let next = bytes.index(after: i)
            if bytes[i] == 38, let semi = bytes[next...].prefix(32).firstIndex(of: 59) {
                let entity = String(decoding: bytes[next..<semi], as: UTF8.self)
                let replacement: String?
                if entity.hasPrefix("#") {
                    let hex = entity.hasPrefix("#x") || entity.hasPrefix("#X")
                    let number = UInt32(entity.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                    replacement = number.flatMap { Unicode.Scalar($0) }.map { String($0) }
                } else { replacement = namedHTMLEntities[entity] }
                if let replacement {
                    out += String(decoding: bytes[start..<i], as: UTF8.self)
                    out += replacement
                    i = bytes.index(after: semi)
                    start = i
                    continue
                }
            }
            i = next
        }
        out += String(decoding: bytes[start...], as: UTF8.self)
        return out
    }
}
