import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import UniformTypeIdentifiers
import ImageIO
// Blueprint: | `TelegramPollLoop+Transport.swift` | Checked Bot API calls; one send per admission; server-prescribed pacing and per-chat serialization |

extension TelegramPollLoop {
    func answerRecordedCallback(
        _ callbackId: String,
        text: String,
        context: String,
        update: TelegramUpdate
    ) async {
        do {
            try await Self.answerCallbackQuery(token, callbackId, text)
        } catch {
            await recordError(
                context: context,
                error: String(describing: error),
                update: update,
                message: nil,
                text: nil
            )
        }
    }

    static func _tgDestinationFields(_ destination: TelegramDestination) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["chat_id": .int(Int64(destination.chatId))]
        if let threadId = destination.threadId {
            fields["message_thread_id"] = .int(Int64(threadId))
        }
        return fields
    }

    static func _tgDestinationBody(_ destination: TelegramDestination) -> [String: Any] {
        var body: [String: Any] = ["chat_id": destination.chatId]
        if let threadId = destination.threadId {
            body["message_thread_id"] = threadId
        }
        return body
    }

    public static let defaultSendRichMessageDraft: @Sendable (
        String, TelegramDestination, Int, TelegramInputRichMessage
    ) async throws -> Void = {
        token, destination, draftId, richMessage in
        try await _tgSendInChatLane(chatId: destination.chatId) {
            _ = try await _tgPostJSON(
                token: token,
                method: "sendRichMessageDraft",
                resultType: Bool.self,
                validateResult: { $0 }
            ) {
                var draftFields = _tgDestinationFields(destination)
                draftFields["draft_id"] = .int(Int64(draftId))
                draftFields["rich_message"] = richMessage.jsonValue
                return try JSONValue.object(draftFields).serializedData(pretty: false)
            }
        }
    }

    public static let defaultSendRichMessage: @Sendable (
        String, TelegramDestination, TelegramInputRichMessage
    ) async throws -> Int = {
        token, destination, richMessage in
        return try await _tgSendInChatLane(chatId: destination.chatId) {
            let result = try await _tgPostJSON(
                token: token,
                method: "sendRichMessage",
                resultType: TelegramAPIMessageResult.self
            ) {
                var richFields = _tgDestinationFields(destination)
                richFields["rich_message"] = richMessage.jsonValue
                return try JSONValue.object(richFields).serializedData(pretty: false)
            }
            return try result.value.messageId
        }
    }

    public static let defaultSendSilentRichMessage: @Sendable (
        String, TelegramDestination, TelegramInputRichMessage
    ) async throws -> Int = { token, destination, richMessage in
        return try await _tgSendInChatLane(chatId: destination.chatId) {
            let result = try await _tgPostJSON(token: token, method: "sendRichMessage", resultType: TelegramAPIMessageResult.self) {
                var fields = _tgDestinationFields(destination)
                fields["rich_message"] = richMessage.jsonValue
                fields["disable_notification"] = .bool(true)
                return try JSONValue.object(fields).serializedData(pretty: false)
            }
            return try result.value.messageId
        }
    }

    static let defaultEditRichMessage: @Sendable (
        String, TelegramDestination, Int, TelegramInputRichMessage
    ) async throws -> Void = { token, destination, messageId, richMessage in
        try await _tgSendInChatLane(chatId: destination.chatId) {
            _ = try await _tgPostJSON(token: token, method: "editMessageText",
                resultType: TelegramAPIMessageResult.self, allowMessageNotModified: true) {
                try JSONValue.object([
                    "chat_id": .int(Int64(destination.chatId)),
                    "message_id": .int(Int64(messageId)),
                    "rich_message": richMessage.jsonValue,
                ]).serializedData(pretty: false)
            }
        }
    }

    public static let defaultSendMessageWithReplyMarkupReturningId:
        @Sendable (String, TelegramDestination, String, JSONValue) async throws -> Int = {
            token, destination, text, replyMarkup in
            return try await _tgSendInChatLane(chatId: destination.chatId) {
                let result = try await _tgPostJSON(
                    token: token,
                    method: "sendMessage",
                    resultType: TelegramAPIMessageResult.self
                ) {
                    var cardFields = _tgDestinationFields(destination)
                    cardFields["text"] = .string(text)
                    cardFields["reply_markup"] = replyMarkup
                    return try JSONValue.object(cardFields).serializedData(pretty: false)
                }
                return try result.value.messageId
            }
        }

    public static let defaultSendConsentWithReplyMarkupReturningId:
        @Sendable (String, TelegramDestination, String, JSONValue) async throws -> Int = {
            token, destination, text, replyMarkup in
            let parts = try _tgChunkMessage(text, limit: 4000)
            var lastMessageID: Int?
            for (index, part) in parts.enumerated() {
                do {
                    lastMessageID = try await defaultSendMessageWithReplyMarkupReturningId(token, destination, part,
                        index == parts.count - 1 ? replyMarkup : .object([:]))
                } catch {
                    if lastMessageID != nil {
                        throw TelegramBotError.underlying(
                            "Some consent text reached Telegram, but the complete prompt is unconfirmed. Inspect the destination before resending: "
                                + error.localizedDescription)
                    }
                    throw error
                }
            }
            guard let lastMessageID else { throw TelegramBotError.invalidRequest }
            return lastMessageID
        }

    public static let defaultEditMessageTextWithReplyMarkup:
        @Sendable (String, Int, Int, String, JSONValue?) async throws -> Void = { token, chatId, messageId, text, replyMarkup in
        try await _tgSendInChatLane(chatId: chatId) {
            _ = try await _tgPostJSON(
                token: token,
                method: "editMessageText",
                resultType: TelegramAPIMessageResult.self,
                allowMessageNotModified: true
            ) {
                var body: [String: JSONValue] = [
                    "chat_id": .int(Int64(chatId)),
                    "message_id": .int(Int64(messageId)),
                    "text": .string(text),
                ]
                if let replyMarkup {
                    body["reply_markup"] = replyMarkup
                }
                return try JSONValue.object(body).serializedData(pretty: false)
            }
        }
    }

    public static let defaultDeleteMessage: @Sendable (String, Int, Int) async throws -> Void = { token, chatId, messageId in
        do {
            try await _tgSendInChatLane(chatId: chatId) {
                _ = try await _tgPostJSON(
                    token: token,
                    method: "deleteMessage",
                    resultType: Bool.self,
                    validateResult: { $0 }
                ) {
                    let body: [String: Any] = ["chat_id": chatId, "message_id": messageId]
                    return try JSONSerialization.data(withJSONObject: body)
                }
            }
        } catch let failure as TelegramAPIFailure where failure.messageIsGone {}
    }

    public static let defaultSendMessage: @Sendable (String, TelegramDestination, String) async throws -> Void = { token, destination, text in
        try await sendMessage(
            token: token,
            chatId: destination.chatId,
            text: text,
            threadId: destination.threadId
        )
    }

    static func sendMessage(
        token: String,
        chatId: Int,
        text: String,
        threadId: Int? = nil,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async throws {
        for chunk in try _tgChunkMessage(text, limit: 4000) {
            try await _tgSendInChatLane(chatId: chatId, sleep: sleep) {
                _ = try await _tgPostJSON(
                    token: token,
                    method: "sendMessage",
                    resultType: TelegramAPIMessageResult.self,
                    session: replySendSession
                ) {
                    var body = _tgDestinationBody(
                        TelegramDestination(chatId: chatId, threadId: threadId)
                    )
                    body["text"] = chunk
                    return try JSONSerialization.data(withJSONObject: body)
                }
            }
        }
    }

    enum SentFile: String {
        case photo = "sendPhoto", video = "sendVideo", document = "sendDocument"

        init(_ path: String, _ bytes: Data) {
            let type = (path as NSString).pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "webp", "bmp"].contains(type), bytes.count <= 10_000_000, Self.fitsPhoto(bytes) { self = .photo }
            else { self = type == "mp4" || type == "m4v" ? .video : .document }
        }

        private static func fitsPhoto(_ bytes: Data) -> Bool {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { return false }
            return width + height <= 10_000 && max(width, height) <= 20 * min(width, height)
        }

        var field: String { switch self { case .photo: "photo"; case .video: "video"; case .document: "document" } }
        var action: String { "upload_" + field }
    }

    static func sendFile(
        token: String, destination: TelegramDestination, path: String,
        data fileData: Data, silent: Bool = false
    ) async throws -> Int {
        let kind = SentFile(path, fileData)
        return try await _tgSendInChatLane(chatId: destination.chatId) {
            guard let url = _tgBuildBotURL(token: token, method: kind.rawValue) else {
                throw TelegramBotError.invalidRequest
            }
            let fileURL = URL(fileURLWithPath: path)
            guard !fileData.isEmpty else {
                throw TelegramBotError.underlying("\(kind.rawValue) file empty")
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 60
            let boundary = "NativeAgentTelegramBoundary-\(UUID().uuidString)"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

            var body = Data()
            _tgAppendMultipartField(name: "chat_id", value: String(destination.chatId), boundary: boundary, to: &body)
            if silent {
                _tgAppendMultipartField(name: "disable_notification", value: "true", boundary: boundary, to: &body)
            }
            if let threadId = destination.threadId {
                _tgAppendMultipartField(
                    name: "message_thread_id",
                    value: String(threadId),
                    boundary: boundary,
                    to: &body
                )
            }
            _tgAppendMultipartFile(
                name: kind.field,
                filename: String(fileURL.lastPathComponent.map { $0 == "\"" || $0 == "\\" || $0.isNewline ? "_" : $0 }),
                mimeType: UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
                data: fileData,
                boundary: boundary,
                to: &body
            )
            _tgAppendString("--\(boundary)--\r\n", to: &body)
            req.httpBody = body

            let (data, resp) = try await fileSendSession.data(for: req)
            return try _tgValidateResponse(
                data,
                response: resp,
                operation: kind.rawValue,
                resultType: TelegramAPIMessageResult.self
            ).value.messageId
        }
    }

    private static let deliverySession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    private static let replySendSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    private static let fileSendSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    static func _tgPostJSON<Result: Decodable & Sendable>(
        token: String,
        method: String,
        resultType: Result.Type,
        allowMessageNotModified: Bool = false,
        validateResult: (Result) -> Bool = { _ in true },
        session: URLSession = deliverySession,
        timeoutInterval: TimeInterval? = nil,
        body: () throws -> Data
    ) async throws -> TelegramValidatedResult<Result> {
        guard let url = _tgBuildBotURL(token: token, method: method) else {
            throw TelegramBotError.invalidRequest
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let timeoutInterval { request.timeoutInterval = timeoutInterval }
        request.httpBody = try body()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        return try _tgValidateResponse(
            data,
            response: response,
            operation: method,
            resultType: resultType,
            allowMessageNotModified: allowMessageNotModified,
            validateResult: validateResult
        )
    }

    enum TelegramValidatedResult<Result: Sendable>: Sendable {
        case value(Result)
        case notModified

        var value: Result {
            get throws {
                switch self {
                case .value(let result): return result
                case .notModified:
                    throw TelegramBotError.underlying("Telegram returned not-modified where a decoded result is required")
                }
            }
        }
    }

    static func _tgValidateResponse<Result: Decodable & Sendable>(
        _ data: Data,
        response: URLResponse,
        operation: String,
        resultType: Result.Type,
        allowMessageNotModified: Bool = false,
        validateResult: (Result) -> Bool = { _ in true }
    ) throws -> TelegramValidatedResult<Result> {
        guard let http = response as? HTTPURLResponse else {
            throw TelegramAPIFailure(
                kind: .malformedResponse,
                operation: operation,
                telegramDescription: "missing HTTP response"
            )
        }
        return try _tgValidateResponse(
            data,
            httpStatus: http.statusCode,
            operation: operation,
            resultType: resultType,
            allowMessageNotModified: allowMessageNotModified,
            validateResult: validateResult
        )
    }

    static func _tgValidateResponse<Result: Decodable & Sendable>(
        _ data: Data,
        httpStatus: Int,
        operation: String,
        resultType: Result.Type,
        allowMessageNotModified: Bool = false,
        validateResult: (Result) -> Bool = { _ in true }
    ) throws -> TelegramValidatedResult<Result> {
        let envelope: TelegramAPIResponse<Result>
        do { envelope = try JSONDecoder().decode(TelegramAPIResponse<Result>.self, from: data) }
        catch {
            throw TelegramAPIFailure(kind: (200..<300).contains(httpStatus) ? .malformedResponse : .httpStatus,
                operation: operation, httpStatus: httpStatus,
                telegramDescription: "Telegram API envelope could not be decoded: " + TurnSecretRedactor.redactText(error.localizedDescription))
        }
        let sanitizedDescription = envelope.description.map(TurnSecretRedactor.redactText)
        let isNotModified = sanitizedDescription?
            .localizedCaseInsensitiveContains("message is not modified") == true

        guard (200..<300).contains(httpStatus) else {
            if allowMessageNotModified, isNotModified { return .notModified }
            throw TelegramAPIFailure(
                kind: .httpStatus,
                operation: operation,
                httpStatus: httpStatus,
                errorCode: envelope.errorCode,
                telegramDescription: sanitizedDescription,
                parameters: envelope.parameters
            )
        }

        guard envelope.ok else {
            if allowMessageNotModified, isNotModified { return .notModified }
            throw TelegramAPIFailure(
                kind: .rejected,
                operation: operation,
                httpStatus: httpStatus,
                errorCode: envelope.errorCode,
                telegramDescription: sanitizedDescription,
                parameters: envelope.parameters
            )
        }
        guard let result = envelope.result,
              validateResult(result) else {
            throw TelegramAPIFailure(
                kind: .malformedResult,
                operation: operation,
                httpStatus: httpStatus,
                errorCode: envelope.errorCode,
                telegramDescription: sanitizedDescription ?? "response result had an unexpected shape",
                parameters: envelope.parameters
            )
        }
        return .value(result)
    }

    static func _tgChunkMessage(_ text: String, limit: Int) throws -> [String] {
        guard limit >= 2 else {
            throw TelegramBotError.underlying("Telegram chunk budget must fit a Unicode scalar (at least two UTF-16 units)")
        }
        guard text.utf16.count > limit else { return [text] }
        var chunks: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty { chunks.append(current); current = "" }
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for lineSub in lines {
            var line = String(lineSub)
            while line.utf16.count > limit {
                var head = ""
                var units = 0
                for ch in line {
                    let u = String(ch).utf16.count
                    if units + u > limit { break }
                    head.append(ch)
                    units += u
                }
                if head.isEmpty {
                    for scalar in line.unicodeScalars {
                        let u = scalar.utf16.count
                        if units + u > limit { break }
                        head.unicodeScalars.append(scalar)
                        units += u
                    }
                }
                flush()
                chunks.append(head)
                line = String(line.unicodeScalars.dropFirst(head.unicodeScalars.count))
            }
            let sepUnits = current.isEmpty ? 0 : 1
            if current.utf16.count + sepUnits + line.utf16.count > limit {
                flush()
                current = line
            } else {
                current += (sepUnits == 1 ? "\n" : "") + line
            }
        }
        flush()
        return chunks.isEmpty ? [text] : chunks
    }

    public static let defaultFetchBotUsername: @Sendable (String) async throws -> String = { token in
        try await _tgSendInChatLane {
            let result = try await _tgPostJSON(token: token, method: "getMe",
                resultType: TelegramAPIBotIdentity.self, validateResult: { !$0.username.isEmpty }) { Data("{}".utf8) }
            return try result.value.username
        }
    }

    public static let defaultSendChatAction: @Sendable (String, TelegramDestination, String) async throws -> Void = { token, destination, action in
        try await _tgSendInChatLane(chatId: destination.chatId) {
            _ = try await _tgPostJSON(
                token: token,
                method: "sendChatAction",
                resultType: Bool.self,
                validateResult: { $0 },
                timeoutInterval: 5
            ) {
                var body = _tgDestinationBody(destination)
                body["action"] = action
                return try JSONSerialization.data(withJSONObject: body)
            }
        }
    }

    static func answerCallbackQuery(_ token: String, _ callbackId: String, _ text: String) async throws {
        try await _tgSendInChatLane {
            _ = try await _tgPostJSON(
                token: token,
                method: "answerCallbackQuery",
                resultType: Bool.self,
                validateResult: { $0 }
            ) {
                let body: [String: Any] = [
                    "callback_query_id": callbackId,
                    "text": String(text.prefix(180)),
                    "show_alert": false,
                ]
                return try JSONSerialization.data(withJSONObject: body)
            }
        }
    }

    public static let defaultSendMessageWithReplyMarkup:
        @Sendable (String, TelegramDestination, String, JSONValue) async throws -> Void = { token, destination, text, replyMarkup in
        _ = try await defaultSendMessageWithReplyMarkupReturningId(token, destination, text, replyMarkup)
    }

    static func syncCommandMenu(_ token: String, _ commands: [TelegramBotCommand]) async throws -> TelegramCommandMenuStatus {
        try await _tgSendInChatLane {
            _ = try await _tgPostJSON(
                token: token,
                method: "setMyCommands",
                resultType: Bool.self,
                validateResult: { $0 },
                timeoutInterval: 20
            ) {
                let payload: [String: Any] = [
                    "commands": commands.map { command in
                        [
                            "command": command.command,
                            "description": command.description,
                        ]
                    },
                ]
                return try JSONSerialization.data(withJSONObject: payload)
            }
            return TelegramCommandMenuStatus(
                commandCount: commands.count,
                registryVersion: TelegramCommandRegistry.version,
                syncedAt: NativeTimestampFormat.fractionalZulu(Date())
            )
        }
    }
}

actor TelegramChatSendLane {
    static let shared = TelegramChatSendLane()

    private struct Waiter {
        let id: UUID
        let done: ScopedWaiter
    }

    private var busy: Set<Int> = []
    private var waiting: [Int: [Waiter]] = [:]
    private var cooldownUntil: [Int: Date] = [:]

    func run<T: Sendable>(
        chatId: Int,
        sleep: @escaping @Sendable (UInt64) async throws -> Void,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire(chatId)
        defer { release(chatId) }
        try Task.checkCancellation()
        if let wait = try cooldownNanoseconds(chatId) {
            try await sleep(wait)
        }
        do {
            return try await operation()
        } catch let error as TelegramAPIFailure {
            if error.httpStatus == 429 || error.errorCode == 429,
               let seconds = error.parameters?.retryAfter, seconds > 0 {
                try noteRetryAfter(chatId, seconds: seconds)
            }
            throw error
        }
    }

    private func acquire(_ chatId: Int) async throws {
        guard busy.contains(chatId) else {
            busy.insert(chatId)
            return
        }
        let waiterId = UUID()
        let done = ScopedWaiter()
        waiting[chatId, default: []].append(Waiter(id: waiterId, done: done))
        await done.park()
        if let index = waiting[chatId]?.firstIndex(where: { $0.id == waiterId }) {
            waiting[chatId]?.remove(at: index)
            if waiting[chatId]?.isEmpty == true { waiting[chatId] = nil }
            throw CancellationError()
        }
    }

    private func release(_ chatId: Int) {
        guard var queue = waiting[chatId], !queue.isEmpty else {
            waiting[chatId] = nil
            busy.remove(chatId)
            return
        }
        let next = queue.removeFirst()
        waiting[chatId] = queue.isEmpty ? nil : queue
        next.done.resume()
    }

    private func cooldownNanoseconds(_ chatId: Int) throws -> UInt64? {
        guard let until = cooldownUntil[chatId] else { return nil }
        let remaining = until.timeIntervalSinceNow
        guard remaining > 0 else {
            cooldownUntil[chatId] = nil
            return nil
        }
        return try _tgDurationNanoseconds(remaining)
    }

    private func noteRetryAfter(_ chatId: Int, seconds: Int) throws {
        _ = try _tgDurationNanoseconds(TimeInterval(seconds))
        let until = Date().addingTimeInterval(TimeInterval(seconds))
        guard cooldownUntil[chatId].map({ $0 < until }) ?? true else { return }
        cooldownUntil[chatId] = until
    }
}

func _tgSendInChatLane<T: Sendable>(
    chatId: Int? = nil,
    sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    guard let chatId else { return try await operation() }
    return try await TelegramChatSendLane.shared.run(chatId: chatId, sleep: sleep, operation: operation)
}

private func _tgDurationNanoseconds(_ seconds: TimeInterval) throws -> UInt64 {
    guard seconds.isFinite, seconds >= 0,
          let value = UInt64(exactly: (seconds * 1_000_000_000).rounded(.up)) else {
        throw TelegramAPIFailure(kind: .invalidDuration, operation: "retry_after",
                                 telegramDescription: "Server retry duration cannot be represented by the transport timer")
    }
    return value
}

private func _tgAppendMultipartField(
    name: String,
    value: String,
    boundary: String,
    to body: inout Data
) {
    _tgAppendString("--\(boundary)\r\n", to: &body)
    _tgAppendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n", to: &body)
    _tgAppendString(value, to: &body)
    _tgAppendString("\r\n", to: &body)
}

private func _tgAppendMultipartFile(
    name: String,
    filename: String,
    mimeType: String,
    data: Data,
    boundary: String,
    to body: inout Data
) {
    _tgAppendString("--\(boundary)\r\n", to: &body)
    _tgAppendString("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n", to: &body)
    _tgAppendString("Content-Type: \(mimeType)\r\n\r\n", to: &body)
    body.append(data)
    _tgAppendString("\r\n", to: &body)
}

private func _tgAppendString(_ value: String, to body: inout Data) {
    body.append(Data(value.utf8))
}
