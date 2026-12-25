import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `Projects+Landing.swift` | The intended branch, pull and review of a change, with independent evidence for commit reachability and pull membership |

extension Projects {
    struct Destination: DoorAnswer, Equatable {
        let repo: String
        let remote: String
        let branch: String
        let pull: Int?
        let review: Int?

        static let field = DoorFieldDescriptor("destination", .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array(["repo", "remote", "branch"].map(JSONValue.string)),
            "properties": .object([
                "repo": ToolSchema.strSchema("GitHub owner/repo or exact remote address."),
                "remote": ToolSchema.strSchema(), "branch": ToolSchema.strSchema(),
                "pull": ToolSchema.intSchema("Pull number."), "review": ToolSchema.intSchema("Review ID on that pull.")
            ])
        ]), required: false)

        static func read(_ value: JSONValue?) throws -> Self? {
            guard let value, value != .null else { return nil }
            let invalid = JobRefusal("I need destination {repo,remote,branch} with an optional GitHub pull number and review ID.")
            guard let row = value.objectValue, Set(row.keys).isSubset(of: ["repo", "remote", "branch", "pull", "review"]),
                  let repo = row["repo"]?.nonblankString, let remote = row["remote"]?.nonblankString,
                  let branch = row["branch"]?.nonblankString, TurnTraceRedactor.redactValue(value) == value,
                  !branch.contains(where: { $0.isWhitespace || $0.isNewline || "*?[\0".contains($0) }) else { throw invalid }
            let pull = row["pull"]?.exactIntegerValue, review = row["review"]?.exactIntegerValue
            let target = try? GitHub.Target(repo)
            let github = target?.number == nil && target?.commit == nil && target != nil
            guard github || Git.address(repo) == repo,
                  row["pull"] == nil || (github && (pull ?? 0) > 0),
                  row["review"] == nil || (pull != nil && (review ?? 0) > 0) else { throw invalid }
            return Self(repo: github ? target?.repo ?? repo : repo, remote: remote, branch: branch, pull: pull, review: review)
        }

        func address(in place: Place) -> String? {
            guard let address = place.remotes[remote] else { return nil }
            if address == repo { return address }
            guard let actual = try? GitHub.Target(address, remote: true), actual.repo.lowercased() == repo.lowercased() else { return nil }
            return address
        }
    }

    struct Landing: DoorAnswer {
        let destination: Destination
        var tip: String?
        var revisions: [Revision]?
        var targetPull: GitHub.Pull?
        var state: String?
        var readWith: ActionCall?
        var reviews: [GitHub.Remark]?
        var checkedSha: String?
        var checks: [GitHub.Check]?
        var gaps: [String] = []

        struct Revision: DoorAnswer {
            let commit: String
            var onBranch: Bool?
            var inPull: Bool?
        }

        mutating func include(_ read: GitHub.Reading) {
            gaps += read.gaps
            guard let info = read.pull, info.base == destination.branch else {
                gaps.append("I couldn't confirm the pull against this branch.")
                return
            }
            targetPull = info
            state = read.threads?.first?.state
            readWith = ActionCall(action: "github.read", args: ["repo": .string(info.repo), "number": .int(Int64(info.number))])
            checkedSha = read.checkedSha
            checks = read.checks
            let history = read.commits ?? []
            let consistent = history.last?.sha == info.sha && history.count == info.commits
            let members = Set(history.map(\.sha))
            revisions = revisions?.map { revision in
                var result = revision
                if revision.commit == info.sha { result.inPull = true }
                else if consistent, members.count == info.commits { result.inPull = members.contains(revision.commit) }
                return result
            }
            let reviews = (read.talk ?? []).compactMap { note -> GitHub.Remark? in
                if let selected = destination.review, note.reviewID == selected { return note }
                guard note.review != nil, note.revision == "current" || ["standing", "latest", "unknown"].contains(note.disposition ?? "") else { return nil }
                var summary = note
                summary.shorten()
                return summary
            }
            if let id = destination.review, !reviews.contains(where: { $0.reviewID == id && $0.review != nil }) {
                gaps.append("I couldn't verify the named review on this pull.")
            }
            self.reviews = reviews
            if revisions?.contains(where: { $0.inPull == true }) == false {
                gaps.append("I couldn't tie this change to the target pull.")
            }
        }

        mutating func compare(_ commits: Set<String>, with heads: Git.Heads, in path: String, git: Git) async {
            guard let head = heads.branches[destination.branch] else {
                gaps.append("The remote did not advertise this branch.")
                return
            }
            tip = head
            guard !commits.isEmpty else { return }
            let candidates = Dictionary(uniqueKeysWithValues: commits.map { ($0, $0) })
            let proof = try? await git.unpublished(path, branches: candidates, refs: [head], live: true)
            let missing = Set(proof?.names ?? Array(commits))
            revisions = commits.sorted().map { sha in
                if !missing.contains(sha) || sha == head { return Revision(commit: sha, onBranch: true) }
                return Revision(commit: sha, onBranch: proof?.unknown.contains(sha) == false ? false : nil)
            }
            if revisions?.contains(where: { $0.onBranch == nil }) == true {
                gaps.append("I couldn't prove ancestry from the history available here.")
            }
        }
    }

    static func landing(_ destination: Destination, job: AgentJob, root: URL, turn: Turn, surface: String) async throws -> Landing {
        do {
            let catalog = try await catalog(dataRoot: root, turn: turn, name: nil, surface: surface, job: job)
            let matches = catalog.places.filter { destination.address(in: $0) != nil }
            guard matches.count == 1, let place = matches.first else {
                return Landing(destination: destination, gaps: ["I couldn't match this destination to one repository."])
            }
            var commits = Set((job.attempt?.changed?.commits ?? []).filter { Git.validID($0) })
            if let tree = job.worktree, let head = tree.head, head != tree.base, Git.validID(head) { commits.insert(head) }
            let result = await landing(destination, commits: commits, place: place, git: catalog.git, turn: turn)
            try Task.checkCancellation()
            return result
        } catch is CancellationError { throw CancellationError() }
        catch { return Landing(destination: destination, gaps: [error.localizedDescription]) }
    }

    static func landing(_ destination: Destination, commits: Set<String>, place: Place, git: Git, turn: Turn) async -> Landing {
        var result = Landing(destination: destination)
        if commits.isEmpty { result.gaps.append("I have no full commit ID for this change.") }
        else { result.revisions = commits.sorted().map { .init(commit: $0) } }
        guard let address = destination.address(in: place) else {
            result.gaps.append("The configured remote doesn't confirm this repository. Give repo as owner/name.")
            return result
        }
        async let review = pullReading(destination, turn: turn)
        do {
            let heads = try await git.advertised(address, branch: destination.branch)
            await result.compare(commits, with: heads, in: place.path, git: git)
        } catch { result.gaps.append("I couldn't read the remote branches.") }
        if destination.pull != nil {
            do { if let read = try await review { result.include(read) } }
            catch { result.gaps.append("I couldn't read the pull. " + error.localizedDescription) }
        }
        return result
    }

    private static func pullReading(_ destination: Destination, turn: Turn) async throws -> GitHub.Reading? {
        guard let number = destination.pull else { return nil }
        var target = try GitHub.Target(destination.repo)
        target.number = number
        let account = try await GitHub.CLI.signedIn(life: turn.enclosingCall)
        let github = GitHub.connection(repo: target.repo, account: account, life: turn.enclosingCall)
        defer { github.session?.finishTasksAndInvalidate() }
        return try await github.reading(target, input: [:], newest: turn.reach.ranked(nil, usual: 15, most: 100))
    }
}

extension AgentJob {
    var sessionFolder: String? {
        if case .claude(_, let boundary)? = send { return boundary?.inbox.cwd }
        return checkout
    }
}
