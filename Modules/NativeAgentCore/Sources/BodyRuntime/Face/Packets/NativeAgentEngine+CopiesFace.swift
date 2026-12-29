import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+CopiesFace.swift` | Copies of me on Trust: the one row with when the last was made and where it stands, a life being made ready or waiting for a restart, and every copy opened with what it holds and Go back to this |

extension NativeAgentEngine {
    static let copiesItem = "copies"

    static func isCopyItem(_ item: String) -> Bool {
        item == copiesItem || CopyPlace.isCopyFolderName(item) || item.hasPrefix(EarlierLives.id(""))
            || UUID(uuidString: item)?.uuidString.lowercased() == item
    }

    @concurrent func trustDataSection() async throws -> PartFace.Section {
        let privacy = PartFace.Row(id: "privacy", title: "Privacy map", detail: "Where I keep your data and how to take it with you or remove it.", expands: true)
        return .init(id: "data", rows: [privacy, try await copiesRow()])
    }

    func arrivalRows() async throws -> [PartFace.Row] {
        let read: CopyKeeper.Reading
        do { read = try await copies.reading() } catch is CancellationError { throw CancellationError() } catch {
            return [.init(id: "arrival.trouble", title: "I couldn’t check what’s ready", detail: error.localizedDescription, tone: .failed)]
        }
        let leave = PartFace.Action(id: "leave", label: "Stop", call: .init("onboarding.leave_copy"))
        if let copy = read.preparing {
            let name = copy.summary?.agent ?? "your agent"
            return [.init(id: OnboardingFace.arrivingItem, title: "Bringing \(name) here", detail: Self.moving(read.progress) + ". I open as \(name) when it is done.",
                          tone: .live, actions: [leave], running: true, meter: Self.meter(read.progress))]
        }
        if let ready = read.ready {
            return [.init(id: OnboardingFace.arrivingItem, title: ready.trouble == nil ? "\(ready.agent ?? "Your agent") is ready" : "I couldn’t finish", detail: ready.restart, tone: .attention,
                          actions: [.init(id: "bring", label: "Restart now", role: .primary, call: .init("onboarding.bring", ["id": .string(ready.copy)])), leave])]
        }
        var rows: [PartFace.Row] = []
        if let trouble = read.trouble {
            rows.append(.init(id: "arrival.trouble", title: "I couldn’t finish", detail: trouble, tone: .failed))
        }
        if !read.shelf.driveIsOn {
            rows.append(.init(id: "arrival.drive", title: "I can’t reach iCloud Drive", detail: "To bring a copy here, turn on iCloud Drive in System Settings, then come back.", tone: .quiet))
        } else if !read.shelf.troubles.isEmpty {
            rows.append(.init(id: "arrival.drive", title: "I couldn’t check every folder", detail: Self.checkDrive, tone: .attention))
        }
        let root = dataRoot
        let offers = try await VolumeIO.run(on: .copies) {
            let local = try? CopyHistory.complete(in: root)
            return read.shelf.others.compactMap { Self.arrival($0, shelf: read.shelf, local: local) }
        }
        return rows + offers
    }

    private static let checkDrive = "Check that the copy has finished uploading in iCloud Drive, then come back here."
    private static let movingMacs = "I’ll bring my chats, memories and files. Move projects outside my files separately. Watches and scheduled helpers can run on both Macs and may still look in the old folders."

    private static func arrival(_ folder: CopyShelf.Folder, shelf: CopyShelf, local: CopyHistory?) -> PartFace.Row? {
        let row = "arrival.copy." + folder.id
        let candidates = folder.copies.filter { $0.summary?.emptyHistory != true || $0.receipt?.isByItself == false }
        if candidates.isEmpty && !folder.copies.isEmpty { return nil }
        for (index, copy) in candidates.enumerated() {
            let standing = CopyShelf.standing(of: copy)
            guard standing.isSound || standing.isUnknown else { continue }
            let name = copy.summary?.agent ?? folder.agent ?? "your agent"
            let mac = (copy.summary?.mac ?? folder.mac).map { " on " + $0 } ?? ""
            let moment = CopyWords.moment(copy.at)
            var details = ["Copy from \(moment)."]
            if index > 0 { details.append("I can’t use the newer \(index == 1 ? "copy" : "copies") yet.") }
            if let summary = copy.summary {
                details.append(CopyWords.holds(summary) + ".")
                if summary.withheld > 0 {
                    details.append("I left out \(summary.withheld.formatted()) \(summary.withheld == 1 ? "file or folder" : "files or folders").")
                }
            }
            if standing.isUnknown { details.append("I’ll check the rest as iCloud brings it down.") }
            else { details.append(shelf.dates(for: copy, local: local)) }
            let ask = "Bring \(name) here from the copy\(mac) as of \(moment)?\n\n\(movingMacs)\n\nSign-ins, permissions and phone pairing stay as they are. Work in progress won’t resume here. If you’re moving, quit me on the old Mac."
            return .init(id: row, title: (copy.summary?.agent ?? folder.agent ?? (folder.id.isEmpty ? "Your agent" : folder.id)) + mac,
                         detail: details.filter { !$0.isEmpty }.joined(separator: " "),
                         actions: [.init(id: "bring", label: "Bring \(name) here", role: .primary,
                                         call: .init("onboarding.bring", ["id": .string(copy.id)]), confirm: ask)])
        }
        return .init(id: row, title: folder.title, detail: "I can’t read a complete copy yet. " + checkDrive, tone: .attention)
    }

    private static func moving(_ progress: GoingBack.Progress?) -> String {
        guard let progress else { return "Starting" }
        guard progress.total > 0 else { return progress.words }
        return progress.words + ", \(Int((Double(progress.done) / Double(progress.total) * 100).rounded(.down)))%"
    }

    private static func meter(_ progress: GoingBack.Progress?) -> PartFace.Row.Meter? {
        progress.flatMap { $0.total > 0 ? .init(value: Double($0.done), max: Double($0.total)) : nil }
    }

    private func copiesRow() async throws -> PartFace.Row {
        let read: CopyKeeper.Reading
        do { read = try await copies.reading() } catch is CancellationError { throw CancellationError() } catch {
            return .init(id: Self.copiesItem, title: "Copies of me", detail: "I couldn't read these. " + error.localizedDescription, tone: .failed,
                         actions: [PartFaces.tryAgain("data")])
        }
        let restore = { (id: String) in PartFace.Call("backup.restore", ["id": .string(id)]) }
        let withdraw = PartFace.Call("backup.withdraw")
        if let copy = read.preparing {
            return .init(id: Self.copiesItem, title: "Copies of me",
                detail: "Getting ready to go back to how I was \(CopyWords.moment(copy.at)). \(Self.moving(read.progress)). Nothing changes until you restart me.",
                actions: [.init(id: "withdraw", label: "Stop", call: withdraw)], expands: true, running: true,
                meter: Self.meter(read.progress))
        }
        if let ready = read.ready {
            return .init(id: Self.copiesItem, title: "Copies of me",
                detail: ready.restart + " Not now deletes what I prepared.",
                tone: .attention, actions: [.init(id: "restart", label: "Restart now", role: .primary, call: restore(ready.copy)),
                                            .init(id: "withdraw", label: "Not now", call: withdraw)], expands: true)
        }
        let making = read.making
        let (line, tone) = Self.copiesLine(read)
        return .init(id: Self.copiesItem, title: "Copies of me",
            detail: making ? "Making a copy now. " + line : read.trouble.map { $0 + " " + line } ?? line,
            tone: read.trouble == nil || making ? tone : .failed,
            actions: making ? nil : [.init(id: "create", label: "Back up now", call: PartFace.Call("backup.now"))], expands: true, running: making ? true : nil)
    }

    private static func copiesLine(_ read: CopyKeeper.Reading) -> (String, PartFace.Tone?) {
        let shelf = read.shelf
        let off = shelf.driveIsOn ? "" : " " + CopyWords.driveOff
        guard let latest = read.latest, let standing = read.latestStanding else {
            if !shelf.troubles.isEmpty { return ("I couldn't check all your backups. Open the list to see why.", .failed) }
            if !shelf.mine.isEmpty { return ("I found earlier backups on this Mac." + off, .attention) }
            if !shelf.others.isEmpty { return ("I found backups in iCloud Drive. Open the list to see them.", .attention) }
            return (shelf.driveIsOn ? "I’ll start monthly iCloud Drive copies once I have a chat or a memory." : "No local copy yet." + off, .attention)
        }
        let line = "Last copy \(CopyWords.moment(latest.at)), \(standing.isUnknown ? Self.recordAway : standing.words)."
        return (line + off, !standing.failures.isEmpty || (!standing.isSound && !standing.isUnknown) ? .failed : off.isEmpty ? nil : .attention)
    }

    private static let recordAway = "and iCloud has not brought its record to this Mac yet"

    private static let stays = "Permissions, approvals, sign-ins, keys, paired phones and logs stay on this Mac."

    func copiesFace(_ item: String) async throws -> PartFace {
        let read = try await copies.reading()
        guard item == Self.copiesItem else {
            guard let copy = read.shelf.copy(item) else {
                throw PartCallError(code: "item_unavailable", message: "That copy is not here any more. Copies of me shows the ones that are.")
            }
            let from = read.shelf.others.first { $0.copies.contains { $0.url == copy.url } }
            return .init(sections: [.init(id: "copy", footer: Self.stays, rows: try await copyRows([copy], from: from, read: read, whole: true))])
        }
        let kept = 5
        var sections: [PartFace.Section] = [.init(id: "copies.mine", title: "Mine", style: .list,
            footer: "With iCloud Drive on, I keep the latest \(CopyMaker.keepCount) uploaded monthly copies, their parts and any you request. " + Self.stays,
            rows: try await copyRows(Array(read.shelf.mine.prefix(kept)), from: nil, read: read)
                + (read.shelf.mine.isEmpty && read.shelf.others.isEmpty && read.shelf.troubles.isEmpty
                    ? [.init(id: "copies.none", title: "No copies here yet", tone: .quiet)] : []))]
        if read.shelf.mine.count > kept {
            sections.append(.init(id: "copies.earlier", title: "Earlier", style: .list,
                rows: try await copyRows(Array(read.shelf.mine.dropFirst(kept)), from: nil, read: read), folded: true))
        }
        for folder in read.shelf.others {
            sections.append(.init(id: "copies.folder." + folder.id, title: folder.title, style: .list,
                rows: try await copyRows(folder.copies, from: folder, read: read), folded: !folder.id.isEmpty || read.latest != nil))
        }
        if !read.shelf.troubles.isEmpty {
            sections.append(.init(id: "copies.troubles", title: "I couldn't read", style: .list, rows: read.shelf.troubles.enumerated().map {
                .init(id: "copies.trouble.\($0.offset)", title: $0.element, tone: .failed)
            }))
        }
        return .init(sections: sections)
    }

    private func copyRows(_ copies: [LifeCopy], from folder: CopyShelf.Folder?, read: CopyKeeper.Reading, whole: Bool = false) async throws -> [PartFace.Row] {
        let root = dataRoot
        return try await VolumeIO.run(on: .copies) {
            let local = try? CopyHistory.complete(in: root)
            return copies.map { copy in
                Self.copyRow(copy, standing: CopyShelf.standing(of: copy), from: folder, busy: read.busyWords,
                             dates: read.shelf.dates(for: copy, local: local), whole: whole)
            }
        }
    }

    private static func copyRow(_ copy: LifeCopy, standing: CopyStanding, from folder: CopyShelf.Folder?, busy: String?, dates: String,
                                whole: Bool) -> PartFace.Row {
        let moment = copy.at == .distantPast ? "Date unknown" : CopyWords.moment(copy.at)
        let away = standing.isUnknown
        var inside: [PartFace.Row] = []
        func add(_ id: String, _ title: String, _ detail: String, rows: [PartFace.Row]? = nil) {
            inside.append(.init(id: copy.id + "." + id, title: title, detail: detail, rows: rows))
        }
        if let summary = copy.summary {
            let made = [summary.version.map { "NativeAgent " + $0 }, summary.mac.map { "on " + $0 }].compactMap { $0 }
            add("holds", CopyWords.holds(summary), made.joined(separator: " "))
            if summary.withheld > 0 {
                add("withheld", "Left out", "\(summary.withheld) \(summary.withheld == 1 ? "file or folder" : "files and folders")."
                    + (summary.withheldNames.count < summary.withheld ? " The first \(summary.withheldNames.count) are here; the copy lists them all." : ""),
                    rows: leftOut(summary.withheldNames.map { ($0.path, $0.reason) }, of: copy, whole: whole))
            }
        } else if copy.form == .earlier {
            add("holds", "My earlier life", "Set aside whole.")
        }
        if let covers = copy.covers {
            add("partial", "Restore point", CopyWords.includesMemory(covers) ? "Includes memories" : "Leaves memories unchanged")
        }
        let refusal = standing.isSound || away ? busy : "I can't go back to it: it \(standing.words)."
        let stands = away ? "Its record is still in iCloud." : copy.form == .earlier ? "Set aside on this Mac." : "\(standing.words)."
        let location = stands.prefix(1).uppercased() + String(stands.dropFirst())
        let detail = dates.isEmpty ? location : dates + " " + location
        return .init(id: copy.id, title: copy.form == .earlier ? "As I was until " + moment : moment, detail: detail,
            tone: (standing.isSound || away) && standing.failures.isEmpty ? nil : .failed,
            actions: [.init(id: "restore", label: "Go back to this", call: PartFace.Call("backup.restore", ["id": .string(copy.id)]), unavailable: refusal,
                            confirm: question(copy, moment: moment, from: folder))],
            rows: inside)
    }

    private static func leftOut(_ names: [(path: String, reason: String)], of copy: LifeCopy, whole: Bool) -> [PartFace.Row] {
        let shown = 3
        return Dictionary(grouping: names, by: \.reason).sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.enumerated().map { at, group in
            let paths = group.value.map(\.path), more = paths.count - shown
            return .init(id: copy.id + ".withheld.\(at)", title: group.key.prefix(1).uppercased() + String(group.key.dropFirst()),
                detail: (whole ? paths : Array(paths.prefix(shown))).joined(separator: ", ") + (whole || more <= 0 ? "" : " and \(more) more"))
        }
    }

    private static func question(_ copy: LifeCopy, moment: String, from folder: CopyShelf.Folder?) -> String {
        if let covers = copy.covers {
            let memory = CopyWords.includesMemory(covers) ? "My memories go back too." : "My memories stay as they are."
            return "Go back to \(moment)? \(memory) I keep my activity history, permissions and sign-ins. I’ll set aside what came after and stop work at restart."
        }
        let other = folder.flatMap { $0.id.isEmpty ? nil : $0 }
        let asks = other.map { "Open \($0.title) here, as of \(moment)? \(movingMacs)" }
            ?? "Go back to \(moment)?"
        return asks + "\n\nI'll set aside my current life so you can return to it. Permissions, sign-ins and phone pairing stay. Work stops at restart. I'll ask when ready."
    }
}

extension CopyShelf.Folder {
    var title: String {
        guard !id.isEmpty else { return "Earlier backups in iCloud Drive" }
        return (agent ?? id) + (mac.map { " on " + $0 } ?? "")
    }
}

private extension CopyKeeper.Reading {
    var busyWords: String? {
        preparing != nil ? "I am already getting ready to go back. Stop that first."
            : ready != nil ? "I am ready to go back to another copy. Restart me, or choose Not now first." : nil
    }
}

private extension NextLife {
    var restart: String {
        if let trouble {
            let staged = stagedBytes.map { " I prepared about \(CopyWords.size($0))." } ?? ""
            return trouble + staged
        }
        if arriving { return "I’ll open here with chats through \(CopyWords.moment(at)) when I restart." }
        let local = localBytes.map { " I'll bring about \(CopyWords.size($0)) across from this Mac." } ?? ""
        return "Ready to go back to \(CopyWords.moment(at)) at the next restart." + local
    }
}
