import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `Projects+Standing.swift` | One reading across projects, separating working changes, unpublished branch tips, unproved ancestry and unreachable remotes |

extension Projects {
    struct Answer: DoorAnswer {
        var projects: [Row]
        var unread: [String]?
        var comparedWith: String?
    }

    struct Row: DoorAnswer {
        let name: String
        let path: String
        let worked: String
        let by: String
        var recent: [Change]?
        var remote: String?
        var branch: String?
        var last: String?
        var head: String?
        var changes: [String]?
        var worktrees: [Tree]?
        var unpublished: [String]?
        var unconfirmed: [String]?
        var tips: [Tip]?
        var landing: Landing?
        var unreachable: [String]?
        var more: [String: Int]?
        var unavailable: String?
    }

    struct Tip: DoorAnswer {
        let remote: String
        let branch: String
        let sha: String
        let primary: Bool?
        let otherBranches: Int?
    }

    struct Change: DoorAnswer {
        let name: String
        let modified: String
    }

    struct Tree: DoorAnswer {
        let path: String
        let branch: String?
        let head: String?
        let changed: Int?
        let unavailable: Bool?
    }

    struct Checkout: Sendable {
        var path: String
        var branch: String?
        var head: String?
        var changes: [String]?
        var unavailable: Bool?
    }

    static func summary(_ name: String, pushed: Bool, destination: Destination?, commit: String?, context: ActionContext) async throws -> JSONValue {
        let catalog = try await catalog(dataRoot: context.runtime.dataRoot, turn: context.turn,
            name: name == "*" ? nil : name, surface: context.surface)
        if let destination {
            guard name != "*", catalog.places.count == 1, let place = catalog.places.first, place.repository else {
                throw JobRefusal("I need one known Git project for a destination.")
            }
            let selected = place.checkouts.contains(name) ? name : place.path
            let traced: String? = if let commit { try await catalog.git.commit(commit, in: selected) } else { nil }
            async let checkout = catalog.git.checkout(selected)
            var row = Row(name: place.name, path: selected, worked: NativeTimestampFormat.plainZulu(place.lastWorked), by: place.by)
            let result = await landing(destination, commits: Set([traced].compactMap { $0 }), place: place, git: catalog.git, turn: context.turn)
            let current = await checkout
            try Task.checkCancellation()
            row.branch = current.branch
            row.head = current.head
            row.changes = current.changes
            row.landing = result
            if current.unavailable == true { row.unavailable = "I couldn't read this checkout." }
            let answer = Answer(projects: [row], comparedWith: "live destination")
            return try TurnTraceRedactor.redactValue(answer.answer(status: result.gaps.isEmpty && row.unavailable == nil ? "ok" : "partial",
                ["effects": .string("none"), "untrusted_remote_data": .bool(true)]))
        }
        let shown = context.turn.reach.rows(nil, usual: name == "*" ? 5 : 30, most: 30)
        let places = pushed && name == "*" ? catalog.places.filter(\.repository) : catalog.places
        let rows = await withTaskGroup(of: (Int, Row).self, returning: [Row].self) { group in
            for (index, place) in places.enumerated() {
                group.addTask {
                    let place = place.repository
                        ? await registered(place, git: catalog.git, dataRoot: context.runtime.dataRoot, turn: context.turn) : place
                    return (index, await standing(place, git: catalog.git, pushed: pushed, shown: shown, focus: name))
                }
            }
            var results = [(Int, Row)]()
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        let partial = !catalog.gaps.isEmpty || rows.contains {
            $0.unavailable != nil || $0.unreachable != nil || $0.unconfirmed != nil || $0.worktrees?.contains { $0.unavailable == true } == true
        }
        let compared = rows.contains { $0.branch != nil } ? (pushed ? "live remote branches" : "local remote-tracking branches") : nil
        let answer = Answer(projects: rows, unread: catalog.gaps.isEmpty ? nil : catalog.gaps.sorted(), comparedWith: compared)
        return try answer.answer(status: partial ? "partial" : "ok", ["effects": .string("none"), "untrusted_remote_data": .bool(true)])
    }

    private static func standing(_ place: Place, git: Git, pushed: Bool, shown: Int, focus: String) async -> Row {
        var row = Row(name: place.name, path: place.path, worked: NativeTimestampFormat.plainZulu(place.lastWorked), by: place.by)
        func first<Item>(_ items: [Item], _ kind: String) -> [Item] {
            if items.count > shown { row.more = (row.more ?? [:]).merging([kind: items.count - shown]) { $1 } }
            return Array(items.prefix(shown))
        }
        guard place.repository else {
            do { row.recent = try first(recent(place), "recent") }
            catch { row.unavailable = "I couldn't read recent changes." }
            return row
        }
        row.remote = place.remote
        row.unavailable = place.unavailable
        async let main = git.checkout(place.path)
        async let others = git.checkouts(place.checkouts)
        async let advertised = git.branches(place, pushed: pushed)
        let current = await main
        row.branch = current.branch
        if focus != "*" { row.head = current.head }
        row.changes = current.changes.map { first($0, "changes") }
        if current.unavailable == true { row.unavailable = "I couldn't read the main checkout." }
        let trees = await others
        let visible = trees.filter { $0.changes?.isEmpty != true || $0.branch == "(detached)" || focus != "*" }
        let shownTrees = visible.filter { $0.path == focus } + visible.filter { $0.path != focus }
        if !shownTrees.isEmpty {
            row.worktrees = first(shownTrees, "worktrees").map { .init(path: $0.path, branch: $0.branch, head: focus == "*" ? nil : $0.head, changed: $0.changes?.count, unavailable: $0.unavailable) }
        }
        let comparison = await advertised
        if !comparison.failed.isEmpty { row.unreachable = comparison.failed.sorted() }
        do {
            var branches = [String: String](), order = [String]()
            let listing = try await git.local(place.path, ["for-each-ref", "--sort=-committerdate", "--format=%(objectname)%09%(refname)%09%(subject)", "refs/heads", "refs/remotes"])
            var remotes = comparison.remotes
            var refs = Set(remotes.values.flatMap { $0.branches.values })
            for tree in trees where tree.branch == "(detached)" {
                if let head = tree.head { branches["HEAD at " + tree.path] = head; order.append("HEAD at " + tree.path) }
            }
            for line in listing.split(separator: "\n") {
                let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard fields.count == 3, Git.validID(fields[0]) else { throw CocoaError(.fileReadCorruptFile) }
                let sha = String(fields[0])
                if fields[1].hasPrefix("refs/heads/") {
                    let branch = String(fields[1].dropFirst(11))
                    branches[branch] = sha
                    order.append(branch)
                    if branch == current.branch, sha == current.head { row.last = String(sha.prefix(12)) + " " + String(fields[2]) }
                } else if !pushed {
                    let full = String(fields[1].dropFirst(13))
                    refs.insert(sha)
                    if let remote = place.remotes.keys.filter({ full.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
                        remotes[remote, default: .init()].branches[String(full.dropFirst(remote.count + 1))] = sha
                    }
                }
            }
            if let head = current.head, row.last == nil {
                if current.branch == "(detached)" { branches["HEAD"] = head; order.insert("HEAD", at: 0) }
                else { throw CocoaError(.fileReadUnknown) }
                let subject = try await git.local(place.path, ["show", "-s", "--format=%s", head])
                row.last = String(head.prefix(12)) + " " + subject.trimmingCharacters(in: .newlines)
            }
            var tips = [Tip]()
            let defaults = Set(remotes.values.compactMap(\.primary))
            for name in remotes.keys.sorted() {
                guard let heads = remotes[name] else { continue }
                let checkout: String? = current.branch.flatMap { $0 == "(detached)" ? nil : $0 }
                let shown = [heads.primary, checkout == heads.primary ? nil : checkout].compactMap { $0 }
                let side = heads.branches.keys.filter { !shown.contains($0) }.count
                for branch in shown {
                    let sha = heads.branches[branch]
                    if !pushed && sha == nil { continue }
                    tips.append(Tip(remote: name, branch: branch, sha: sha ?? "absent", primary: heads.primary.map { $0 == branch },
                                    otherBranches: branch == shown.first && side > 0 && pushed ? side : nil))
                }
            }
            if !tips.isEmpty { row.tips = tips.filter { $0.primary == true } + tips.filter { $0.primary != true } }
            let proof = try await git.unpublished(place.path, branches: branches, refs: refs, live: pushed)
            let missing = Set(proof.names)
            let names = order.filter(missing.contains)
            let uncertain = !proof.unknown.isEmpty || !comparison.failed.isEmpty || place.unavailable != nil
            let kind = uncertain ? "unconfirmed" : "unpublished"
            let important = names.filter { defaults.contains($0) || $0 == current.branch || $0 == "HEAD" }
            let listed: [String]
            if pushed && names.count > shown && important.count < names.count {
                listed = important
                row.more = (row.more ?? [:]).merging([kind: names.count - listed.count]) { $1 }
            } else { listed = first(names, kind) }
            if uncertain {
                if !names.isEmpty { row.unconfirmed = listed }
            } else { row.unpublished = listed }
        } catch { row.unavailable = "I couldn't verify the branch history." }
        return row
    }

    private static func recent(_ place: Place) throws -> [Change] {
        let path = URL(fileURLWithPath: place.path, isDirectory: true)
        try VerifiedPath.confirmNoSymlink(path)
        let entries = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
                                                                   options: .skipsHiddenFiles)
        let since = Date().addingTimeInterval(-7 * 86400)
        var changes = [Change]()
        for entry in entries {
            try Task.checkCancellation()
            let values = try entry.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            guard let date = values.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
            if date >= since { changes.append(Change(name: entry.lastPathComponent, modified: NativeTimestampFormat.plainZulu(date))) }
        }
        return changes.sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
    }
}

extension Projects.Git {
    func checkout(_ path: String) async -> Projects.Checkout {
        do {
            let status = try await local(path, ["status", "--porcelain=v2", "--branch", "--no-ahead-behind", "--untracked-files=normal"])
            var tree = Projects.Checkout(path: path)
            var changes = [String]()
            for line in status.split(separator: "\n") {
                if line.hasPrefix("# branch.head ") { tree.branch = String(line.dropFirst("# branch.head ".count)) }
                else if line.hasPrefix("# branch.oid ") {
                    let sha = String(line.dropFirst("# branch.oid ".count))
                    guard sha == "(initial)" || Self.validID(sha) else { throw CocoaError(.fileReadCorruptFile) }
                    if sha != "(initial)" { tree.head = sha }
                } else if line.hasPrefix("# ") { continue }
                else if line.hasPrefix("? ") { changes.append(String(line)) }
                else {
                    let count: Int
                    switch line.first {
                    case "1": count = 8
                    case "2": count = 9
                    case "u": count = 10
                    default: throw CocoaError(.fileReadCorruptFile)
                    }
                    let fields = line.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
                    guard fields.count == count + 1 else { throw CocoaError(.fileReadCorruptFile) }
                    changes.append(String(fields[1]) + " " + String(fields[count]))
                }
            }
            guard tree.branch != nil else { throw CocoaError(.fileReadCorruptFile) }
            tree.changes = changes
            return tree
        } catch { return Projects.Checkout(path: path, unavailable: true) }
    }

    func checkouts(_ paths: Set<String>) async -> [Projects.Checkout] {
        await withTaskGroup(of: Projects.Checkout.self) { group in
            for path in paths { group.addTask { await self.checkout(path) } }
            var results = [Projects.Checkout]()
            for await tree in group { results.append(tree) }
            return results.sorted { $0.path < $1.path }
        }
    }

    func branches(_ place: Projects.Place, pushed: Bool) async -> (remotes: [String: Heads], failed: Set<String>) {
        guard pushed else { return ([:], []) }
        return await withTaskGroup(of: (String, Heads?).self) { group in
            for (name, url) in place.remotes {
                group.addTask { (name, try? await self.advertised(url)) }
            }
            var remotes = [String: Heads](), failed = Set<String>()
            for await (name, read) in group {
                if let read { remotes[name] = read } else { failed.insert(name) }
            }
            return (remotes, failed)
        }
    }

    func unpublished(_ path: String, branches: [String: String], refs: Set<String>, live: Bool) async throws -> (names: [String], unknown: Set<String>) {
        let candidates = branches.filter { !refs.contains($0.value) }
        guard !candidates.isEmpty, !refs.isEmpty else { return (candidates.keys.sorted(), []) }
        let tips = Set(candidates.values)
        var known = refs.union(tips)
        if live {
            let input = known.sorted().joined(separator: "\n") + "\n"
            let objects = try await local(path, ["cat-file", "--batch-check=%(objectname) %(objecttype)"], input: input)
            known = Set(objects.split(separator: "\n").compactMap { $0.hasSuffix(" commit") ? String($0.dropLast(7)) : nil })
        }
        let heads = refs.intersection(known)
        let available = tips.intersection(known)
        guard !heads.isEmpty, !available.isEmpty else { return (candidates.keys.sorted(), tips) }
        let input = (Array(available) + heads.map { "^" + $0 }).joined(separator: "\n") + "\n"
        let commits = try await local(path, ["rev-list", "--stdin"], input: input)
        var unknown = tips.subtracting(known)
        let missing = Set(commits.split(separator: "\n").map(String.init)).intersection(tips).union(unknown)
        let names = candidates.filter { missing.contains($0.value) }.keys.sorted()
        let shallow = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".git/shallow")
        if heads != refs || SnapshotTailOpLog.fileStamp(shallow) != .absent { unknown = missing }
        return (names, unknown)
    }
}
