import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
// Blueprint: | `AppToolExecutor+Attach.swift` | What a reply or a message carries: a Make piece as itself or as the file others open, at the version the work here chose unless another is named, a picture the agent was shown, the verified originals of one sheet, or a file inside the Trust fence, copied once as it is admitted; one of the agent's own files goes on the Make shelf as it is shown, as the next version of the piece named or of the one made before at that path, with the files it came from; what could not be kept as asked is refused, never sent as a plain file, and what the file names that could not go with it is named |

extension AppToolExecutor {
    struct Carried {
        var attachment: MultimodalAttachment?
        var ref: String?
        var version: Int?
        var key: String?
        var chosen: String?
        var left: [String] = []
        var refusal: JSONValue?
        var made: TurnCheckpoint.ReplyChoice.Made? {
            guard let ref, let version else { return nil }
            return .init(ref: ref, version: version)
        }
    }

    @MainActor
    func runReplyAttach(input: [String: JSONValue], turn: Turn, surface: String) async throws -> JSONValue {
        guard let choices = turn.replyChoices else {
            return Self.failure("no_reply", "Only a turn answering a conversation has a reply to attach to. Nothing was attached.")
        }
        let requested = input["path"]?.trimmedString
        let sheet: FileSystemActions.PictureSheet?
        if let requested, requested.hasPrefix(FileSystemActions.Original.prefix) {
            sheet = try await turn.execution?.sheet(requested, turn: turn, surface: surface)
        } else { sheet = nil }
        if let sheet, requested == sheet.address || requested == sheet.address + "/all" {
            guard ["image", "ref", "version", "format", "from", "changed"].allSatisfy({ (input[$0] ?? .null) == .null }) else {
                return Self.failure("invalid_input", "Use the sheet path alone for a group of originals. Nothing was attached.")
            }
            guard !turn.untrustedSteering else { return Self.unverifiedReplyImage() }
            return try await attachSheet(sheet, whole: requested == sheet.address, turn: turn, choices: choices)
        }
        let original = requested.flatMap { sheet?.original($0) }
        if requested?.hasPrefix(FileSystemActions.Original.prefix) == true, original == nil {
            return Self.failure("unknown_picture", "I have no original for that number in this turn. Nothing was attached.")
        }
        let admitted = await carried(input: input, turn: turn, original: original)
        guard let kept = admitted.attachment?.path else {
            return admitted.refusal ?? Self.failure("invalid_input", "Nothing was attached.")
        }
        let (path, isNew) = await choices.choose(kept, made: admitted.made, fromTurnImage: input["image"]?.trimmedString.map { turn.execution?.showed($0) == true } ?? false)
        await choices.show(for: turn)
        let behind = Self.leftBehind(admitted.left)
        guard choices.selections(for: turn).contains(where: { $0.path == path }) else { return Self.unverifiedReplyImage() }
        let route = turn.envelope?.replyRoute.surface.lowercased() ?? ""
        let place: String
        switch MyQueue.Door(rawValue: route) {
        case .ios: place = "phone reply"
        case .telegram: place = "Telegram reply"
        case .slack: place = "Slack reply"
        case .chat: place = "Mac reply"
        case nil: place = route == "caller-result" ? "contact reply" : "reply"
        }
        var shown = (isNew ? "Attached to this " : "Already in this ") + place + "."
        if route == "caller-result" { shown += Self.contactFileLimits }
        if route == "chat", let session = turn.session, !InFront.shared.holds(session) {
            shown += " I can't confirm this chat is in view. If asked, page.show {page:\"chat\",item:\"\(session)\"}."
        }
        shown += (admitted.chosen.map { " " + $0 + ($0.hasSuffix(".") ? "" : ".") } ?? "") + (behind.map { " " + $0.words } ?? "")
        return try ReplyAttached(attached: path, ref: admitted.ref, version: admitted.version, leftOut: behind?.named, detail: shown)
            .answer(status: "ok", ["effects": .string("occurred")])
    }

    private static let contactFileLimits = " If a file exceeds the reply limit, the contact gets its name and size."

    @MainActor
    private func attachSheet(_ sheet: FileSystemActions.PictureSheet, whole: Bool, turn: Turn, choices: ReplyChoices) async throws -> JSONValue {
        var pictures: [ReplyAttached.Picture] = []
        var left: [String] = []
        let page = sheet.page
        for index in 0..<(whole ? sheet.members.count : page.count) {
            if Task.isCancelled { break }
            let number = whole ? index + 1 : page[index].number
            guard let original = whole ? sheet.members[index].original : page[index].original else {
                let refusal = Self.failure("unavailable", sheet.members[index].failure ?? "No original here.")
                pictures.append(.init(number: number, refusal: refusal))
                continue
            }
            let path = original.path
            let admitted = await carried(input: ["path": .string(path)], turn: turn, original: original)
            guard let kept = admitted.attachment?.path else {
                let refusal = admitted.refusal ?? Self.failure("invalid_input", "I couldn't attach this picture.")
                pictures.append(.init(number: number, refusal: refusal))
                continue
            }
            let chosen = await choices.choose(kept, made: admitted.made)
            pictures.append(.init(number: number, attached: chosen.path, ref: admitted.ref, version: admitted.version,
                                  already: chosen.isNew ? nil : true))
            left += admitted.left
        }
        if pictures.contains(where: { $0.attached != nil }) {
            await choices.show(for: turn)
            let standing = Set(choices.selections(for: turn).map(\.path))
            pictures = pictures.map { picture in
                guard let path = picture.attached, !standing.contains(path) else { return picture }
                return .init(number: picture.number, refusal: Self.unverifiedReplyImage())
            }
        }
        let count = pictures.filter { $0.attached != nil }.count
        guard !pictures.isEmpty else {
            try Task.checkCancellation()
            return Self.failure("unknown_picture", "I have no originals for that sheet in this turn. Nothing was attached.")
        }
        let behind = Self.leftBehind(left)
        let status = count == 0 ? "failed" : count == pictures.count && !Task.isCancelled ? "ok" : "partial"
        var detail = "\(count) of \(pictures.count) checked originals in this reply." + (behind.map { " " + $0.words } ?? "")
        if count > 0, turn.envelope?.replyRoute.surface == "caller-result" { detail += Self.contactFileLimits }
        let answer = ReplyAttached(attached: nil, ref: nil, version: nil, leftOut: behind?.named, detail: detail, pictures: pictures)
        var receipt: [String: JSONValue] = ["effects": .string(count == 0 ? "none" : "occurred")]
        if Task.isCancelled { receipt["stopped"] = .bool(true) }
        return try answer.answer(status: status, receipt)
    }

    @MainActor
    func carried(input: [String: JSONValue], turn: Turn, original: FileSystemActions.Original? = nil) async -> Carried {
        let path = original?.path ?? input["path"]?.trimmedString, image = input["image"]?.trimmedString, ref = input["ref"]?.trimmedString?.lowercased()
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        func refused(_ reason: String, _ message: String) -> Carried { Carried(refusal: Self.failure(reason, message)) }
        let given = Set(["from", "changed", "version", "format"].filter { key in
            switch input[key] {
            case nil, .null?: false
            case .string(let words)?: words.trimmedNonEmpty != nil
            case .array(let items)?: !items.isEmpty
            default: true
            }
        })
        guard path != nil || given.isDisjoint(with: ["from", "changed"]) else {
            return refused("invalid_input", "from and changed are said of a file: pass path with them. Nothing was attached.")
        }
        guard path == nil && image == nil || given.isDisjoint(with: path != nil && ref != nil ? ["format"] : ["version", "format"]) else {
            return refused("invalid_input", "version and format choose from a piece that stands: pass ref with them, without path or image. Nothing was attached.")
        }
        let asked = ref != nil || !given.isEmpty
        do {
            switch (ref, path, image) {
            case (let ref?, nil, nil):
                guard !turn.untrustedSteering else { return Carried(refusal: Self.unverifiedReplyImage()) }
                let format = input["format"]?.trimmedString
                let chosen = given.contains("version") ? nil : try await Self.chosen(ref, dataRoot: root, turn: turn)
                let left = try await ToolDispatcher(dataRoot: root, allowProcessGlobalTools: false)
                    .pieceLeaves(ref, version: chosen?.version ?? input["version"]?.integerValue.map { Int(clamping: $0) }, format: format)
                let attachment = ChatGeneratedImageArtifacts.replyAttachment(left.file)
                try ChatGeneratedImageArtifacts.checkReply(left.file)
                return Carried(attachment: attachment, ref: ref, version: left.version, key: "make:\(ref):\(left.version):\(left.file.pathExtension)",
                               chosen: [chosen?.words, left.note].compactMap(\.self).joined(separator: ". ").trimmedNonEmpty, left: left.left)
            case (let ref, let path?, nil):
                guard !turn.untrustedSteering else { return Carried(refusal: Self.unverifiedReplyImage()) }
                let file: URL, coming: MakeStudio.Coming
                switch await SecurityCenter.fencedAttachment(path, dataRoot: root, turn: turn) {
                case .failure(let refusal): return refused(refusal.reason, refusal.detail)
                case .success(let admitted): file = admitted
                }
                switch await Self.coming(input, of: file, at: file, root: root, turn: turn) {
                case .failure(let refusal): return refused(refusal.reason, refusal.detail)
                case .success(let named): coming = named
                }
                let kept = try await Self.kept(file, original: original, as: ref, with: coming, asked: asked, input: input, root: root, turn: turn)
                if let ref = kept.ref, let version = kept.version { turn.seePiece(ref, version: version) }
                let attachment = ChatGeneratedImageArtifacts.replyAttachment(kept.file)
                return Carried(attachment: attachment, ref: kept.ref, version: kept.version, key: attachment?.id, left: kept.left)
            case (nil, nil, let image?):
                guard !turn.untrustedSteering || turn.execution?.showed(image) == true else { return Carried(refusal: Self.unverifiedReplyImage()) }
                guard let picture = ProviderToolResultRecoveryStore.picture(image, dataRoot: root) else {
                    return refused("image_unavailable", """
                        No picture with that ID is kept. One you were shown is kept \(Int(ExperienceStore.detailHorizon / 86_400)) days; look again, \
                        or pass a file path. Nothing was attached.
                        """)
                }
                guard let ext = UTType(mimeType: picture.mediaType)?.preferredFilenameExtension else { throw CocoaError(.fileWriteUnknown) }
                let sheet = ProviderToolResultRecoveryStore.sheet(image, dataRoot: root)
                if let sheet, sheet.digest != SHA256Hex.of(picture.bytes) {
                    return refused("image_changed", "The sheet changed. Nothing was attached.")
                }
                let name = sheet == nil ? "picture" : "sheet-" + image
                let file = try ChatGeneratedImageArtifacts.replyCopy(picture.bytes, named: name + "." + ext, dataRoot: root)
                let attachment = ChatGeneratedImageArtifacts.replyAttachment(file)
                return Carried(attachment: attachment, key: attachment?.id)
            default:
                return refused("invalid_input", "Pass ref (a Make piece), path (a file; with ref it is that piece's next version) or image (an image ID). Nothing was attached.")
            }
        } catch let refusal as PartCallError { return refused(refusal.code, refusal.message) }
        catch let refusal as MakeStudio.Refusal {
            return ref == nil && refusal.newest == nil ? refused(refusal.reason, refusal.message) : Carried(refusal: Self.refused(refusal, ref: ref ?? ""))
        }
        catch { return refused("not_kept", "I couldn't keep a copy to send: \(error.localizedDescription) Nothing was attached.") }
    }

    static func chosen(_ ref: String, dataRoot: URL, turn: Turn) async throws -> DeskChoice.Standing? {
        guard let session = turn.verifiedSessionID ?? turn.session else { return nil }
        let choices = try await DeskStore(dataRoot: dataRoot).liveState().items.compactMap { item -> DeskChoice? in
            guard item.workSession == session || !item.status.isTerminal && item.step?.session == session,
                  let best = item.step?.best, case .made(ref, _) = best else { return nil }
            return best
        }
        guard let first = choices.first else { return nil }
        let chosen = try choices.compactMap { try $0.standing(in: dataRoot) }
        guard choices.allSatisfy({ $0 == first }) else {
            throw MakeStudio.Refusal(reason: "which_version", message: "Work in this conversation chose different versions of \(ref): "
                + chosen.map { String($0.version) }.joined(separator: ", ") + ". Say which with version. Nothing left Make.")
        }
        guard chosen.first?.stands != false else {
            throw MakeStudio.Refusal(reason: "chosen_version_gone", message: "\(chosen.first?.words ?? ref). Choose again with "
                + "queue.update {id, best:{ref, version}}, or pass version. Nothing left Make.")
        }
        return chosen.first
    }

    @concurrent private static func kept(_ file: URL, original: FileSystemActions.Original?, as ref: String?, with coming: MakeStudio.Coming, asked: Bool, input: [String: JSONValue], root: URL,
                                         turn: Turn) async throws -> (file: URL, ref: String?, version: Int?, left: [String]) {
        let verified = try original.map { try ChatGeneratedImageArtifacts.replyCopy($0.attachment(at: file), named: file.lastPathComponent, dataRoot: root) }
        let page = try await whole(verified ?? file, root: root, turn: turn)
        defer { if page.staged { try? FileManager.default.removeItem(at: page.file.deletingLastPathComponent()) } }
        try ChatGeneratedImageArtifacts.checkReply(page.file)
        let studio = MakeStudio(dataRoot: root)
        let isMine = asked || SecurityCenter.isSelfOrAncestor(root: NativeAgentWorkspaceRoot.resolve(dataRoot: root), of: file)
        do {
            let chosen = try await DeskStore(dataRoot: root).chosenVersions()
            if let made = try studio.shelve(page.file, from: file, as: ref, with: coming,
                                            basis: { basis(input, ref: $0, turn: turn) ?? .unread },
                                            keeping: chosen, adding: isMine ? reason(nil, turn: turn) : nil) {
                let version = try studio.readMeta(made.ref)?.versions.first { $0.n == made.version }
                let missing = if let version { await studio.picturesMissing(made.ref, version) } else { [String]() }
                return (made.file, made.ref, made.version, page.left + missing)
            }
            guard !asked else { throw MakeStudio.Refusal(reason: "not_kept", message: "Make did not take this file, so nothing was attached.") }
        } catch let refusal as MakeStudio.Refusal where asked || refusal.newest != nil { throw refusal }
        catch {
            guard !asked else { throw error }
            nativeLog("Make shelf on attach: %@", error.localizedDescription)
        }
        if let verified { return (verified, nil, nil, page.left) }
        return (try await ChatGeneratedImageArtifacts.replyCopy(of: page.file, dataRoot: root), nil, nil, page.left)
    }

    private static func unverifiedReplyImage() -> JSONValue {
        failure("reply_image_scope", "This turn may attach only an image ID from this turn while an untrusted peer steers it. Nothing was attached.")
    }
}
