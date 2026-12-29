import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `GoingBack+Launch.swift` | Before any owner opens: what the copy does not cover crosses, the two lives are exchanged in one rename, the people the copy knew join the contacts, and the life from before is put away whole; a failure before the exchange leaves this life as it was and says why, and so is a restore an earlier version left unfinished |

extension GoingBack {
    static func takeUpAtLaunch(root: URL) async {
        do {
            if let taken = try NextLife.read(in: root) { await putAway(taken, root: root) }
            guard try !CopyFiles.exists(root.appendingPathComponent(NextLife.marker)) else { return }
        } catch {
            nativeLog("[going-back] the record of the last exchange cannot be read: %@", error.localizedDescription)
            return
        }
        let next = NextLife.folder(beside: root)
        let life: NextLife
        do {
            guard try CopyFiles.exists(next), let read = try NextLife.read(in: next) else { return }
            life = read
        } catch {
            return await say("Going back was prepared, but its record cannot be read: \(error.localizedDescription) Nothing was changed.",
                             key: "unreadable", root: root)
        }
        guard life.whole else {
            var words = "I closed while I was getting ready to go back to how I was \(CopyWords.moment(life.at)). Nothing was changed. Ask me again when you want to."
            do { try NextLife.discard(beside: root) } catch { words += " What I had prepared could not be deleted: " + error.localizedDescription }
            return await say(words, key: life.id.uuidString.lowercased() + ":unfinished", root: root)
        }
        guard life.trouble == nil else { return }
        var taken = life
        do {
            taken = try await LifeCrossing.cross(from: root, into: next, life: life)
            taken.earlier = EarlierLives.name(at: Date())
            try taken.save(in: next)
            sync()
            try NextLife.exchange(next, with: root)
        } catch {
            let cause = error.localizedDescription
            do {
                guard var saved = try NextLife.read(in: next), saved.id == life.id else { throw CocoaError(.fileReadCorruptFile) }
                saved.carrying = true
                saved.trouble = cause
                try saved.save(in: next)
            } catch { nativeLog("[going-back] the reason could not be saved: %@", error.localizedDescription) }
            return await say("I could not go back to how I was \(CopyWords.moment(life.at)): \(error.localizedDescription) I am as I was before; nothing was changed. "
                + "What I prepared is still there: open Copies of me to try again or let it go.", key: life.id.uuidString.lowercased() + ":trouble", root: root)
        }
        do { try DurableFiles.syncDirectory(root.deletingLastPathComponent()) } catch {
            nativeLog("[going-back] the exchange happened; its folder could not be synced: %@", error.localizedDescription)
        }
        await putAway(taken, root: root)
    }

    static func sayUnfinishedRestore(root: URL) async {
        do {
            guard let old = try OldRestore.read(root) else { return }
            let key = old.transactionID.uuidString.lowercased() + ":old"
            let open = old.pointToOpen(in: root)
            if old.state == .staged {
                let step = open == nil ? "I couldn’t verify that restore point. See Copies of me." : "Open the restore point to choose Go back to this."
                return await say("The update interrupted your request to go back before I replaced anything. " + step,
                                 open: open, key: key, root: root)
            }
            var words = "I stopped partway through going back. Some of what I keep may be missing or from different dates. "
            let begun = CopyFiles.scopeNames(for: old.begun ?? []).filter { !$0.contains(".") }
            if !begun.isEmpty { words += "I had started replacing " + begun.formatted(.list(type: .and)) + ". " }
            words += open == nil ? "I couldn’t verify a safety copy. See Copies of me."
                : "Open the safety copy from just before I started and choose Go back to this."
            await say(words, title: "Going back stopped part way", open: open, key: key, root: root)
        } catch {
            nativeLog("[going-back] earlier restore: %@", error.localizedDescription)
            await say("I couldn’t read the record of an earlier restore, so I can’t tell whether I started replacing anything. See Copies of me.",
                      key: "old:unreadable", root: root)
        }
    }

    private static func putAway(_ taken: NextLife, root: URL) async {
        var life = taken
        do {
            if let missed = life.uncheckedBranches?.values.max() {
                life.notes.append("I couldn’t check all later requests to forget and completed tasks through " + CopyWords.moment(missed) + ".")
            }
            life.notes += try AgentPeerStore(dataRoot: root).takePeople(arriving: life.arriving)
            if let name = life.earlier { try EarlierLives.put(NextLife.folder(beside: root), away: name, beside: root) }
            try await tellTaken(life, root: root)
            try FileManager.default.removeItem(at: root.appendingPathComponent(NextLife.marker))
        } catch { nativeLog("[going-back] the exchange is done; what follows it is still owed: %@", error.localizedDescription) }
    }

    private static func tellTaken(_ life: NextLife, root: URL) async throws {
        let id = life.id.uuidString.lowercased()
        let moment = CopyWords.moment(life.at)
        let notes = life.notes.isEmpty ? "" : "\n\n" + life.notes.joined(separator: "\n\n")
        let open = life.earlier.map { "page:trust/" + EarlierLives.id($0) }
        let dates = life.covers == nil ? CopyWords.arrived(life.at, through: life.checkedThrough, earliest: life.checkedBranches?.values.min())
            : "I went back to the restore point from \(moment)."
        let person = dates + (life.arriving
            ? " I kept this Mac’s sign-ins and permissions. Open Providers to connect an account if needed. To move your phone here, open Connectors → iPhone."
            : " I set aside what came after, kept sign-ins and permissions, and stopped work in progress.")
        try await Attention.postChecked(Happening(.body, subject: "copies:back", door: "stem", who: "self",
            words: dates + notes,
            once: "copies:back:" + id, shows: life.arriving ? "Moved" : "Went back", settled: true), dataRoot: root)
        try await ForPerson.at(root).tell(Matter(id: "going-back:" + id, form: life.notes.isEmpty ? .done : .words, from: "copies",
            title: life.arriving ? "I am on this Mac now" : "I went back to \(moment)",
            summary: person, words: person + notes, open: life.arriving ? "page:providers" : open), doors: [])
    }

    private static func say(
        _ words: String, title: String = "I did not go back", open: String? = nil, key: String, root: URL
    ) async {
        do {
            try await Attention.postChecked(Happening(.body, subject: "copies:back", door: "stem", who: "self", words: words,
                once: "copies:back:" + key, settled: true), dataRoot: root)
            try await ForPerson.at(root).tell(Matter(id: "going-back:" + key, form: .wentWrong, from: "copies", title: title,
                summary: words, open: open ?? "page:trust/copies"), doors: [])
        } catch { nativeLog("[going-back] %@ (this could not be put in the Inbox: %@)", words, error.localizedDescription) }
    }
}
