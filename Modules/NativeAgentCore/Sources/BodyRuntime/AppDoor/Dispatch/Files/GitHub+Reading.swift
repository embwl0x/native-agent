import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `GitHub+Reading.swift` | Repository activity and one issue, pull request or commit, with authorship and gaps by source |

extension GitHub {
    struct Reading: DoorAnswer {
        let repo: String
        let access: String
        var since: String?
        var about: Repository?
        var threads: [Thread]?
        var talk: [Remark]?
        var pull: Pull?
        var files: [Change]?
        var commits: [Commit]?
        var releases: [Release]?
        var runs: [Run]?
        var checks: [Check]?
        var checksState: String?
        var checkedSha: String?
        var more: [String]?
        var gaps: [String] = []
        var coverage: String?
    }

    struct Repository: DoorAnswer {
        let name: String
        let visibility: String
        let defaultBranch: String
        let pushedAt: String?
        let stars: Int
        let forks: Int
        let subscribers: Int
        let openIssuesAndPulls: Int

        init(_ row: Row) throws {
            name = try row.text("full_name")
            visibility = try row.text("visibility")
            defaultBranch = try row.text("default_branch")
            pushedAt = row["pushed_at"]?.stringValue
            stars = try row.countOf("stargazers_count")
            forks = try row.countOf("forks_count")
            subscribers = try row.countOf("subscribers_count")
            openIssuesAndPulls = try row.countOf("open_issues_count")
        }
    }

    struct Check: DoorAnswer {
        let name: String
        let status: String
        let conclusion: String?
        let url: String?

        init(_ row: Row, run: Bool) throws {
            name = try row.text(run ? "name" : "context")
            status = try row.text(run ? "status" : "state")
            conclusion = row["conclusion"]?.stringValue
            url = row[run ? "html_url" : "target_url"]?.stringValue
        }

        fileprivate static func state(_ batch: Batch<Check>) -> String? {
            let ends = batch.rows.map { $0.status == "completed" ? $0.conclusion ?? "failure" : $0.status }
            let running = ["queued", "in_progress", "waiting", "requested", "pending"]
            if ends.contains(where: { !["success", "neutral", "skipped"].contains($0) && !running.contains($0) }) { return "failed" }
            guard batch.received, batch.gaps.isEmpty else { return nil }
            return ends.isEmpty || ends.contains(where: running.contains) ? "waiting" : "passed"
        }
    }

    struct Thread: DoorThing {
        static let kind = "github_thread"
        static let seen = ["updated_at", "node"]
        let id: String
        let node: String
        let number: Int
        let type: String
        let title: String
        let state: String
        let by: String?
        let opened: String
        let updatedAt: String
        let comments: Int
        let draft: Bool?
        let mergedAt: String?
        let body: String?

        init(_ row: Row, full: Bool) throws {
            id = try row.text("html_url")
            node = try row.text("node_id")
            number = try row.countOf("number")
            let pr = row["pull_request"]?.objectValue
            type = pr == nil ? "issue" : "pull"
            title = try row.text("title")
            state = try row.text("state")
            by = row.login("user")
            opened = try row.text("created_at")
            updatedAt = try row.text("updated_at")
            comments = try row.countOf("comments")
            draft = row["draft"]?.boolValue
            mergedAt = pr?["merged_at"]?.stringValue
            body = full ? row["body"]?.nonemptyString : nil
        }
    }

    struct Remark: DoorAnswer {
        let number: Int
        let by: String?
        let at: String?
        var body: String?
        let url: String
        let review: String?
        let reviewID: Int?
        let commit: String?
        let originalCommit: String?
        var revision: String?
        var disposition: String?
        var shortened: Bool?
        let path: String?
        let line: Int?
        let replyTo: Int?

        init(_ row: Row, number: Int? = nil) throws {
            if let number { self.number = number }
            else {
                let link = row["issue_url"] ?? row["pull_request_url"]
                guard let n = link?.stringValue?.split(separator: "/").last, let value = Int(n) else { throw GitHub.malformed }
                self.number = value
            }
            by = row.login("user")
            at = row["submitted_at"]?.stringValue ?? row["created_at"]?.stringValue
            guard at != nil || row["state"] == .string("PENDING") else { throw GitHub.malformed }
            body = row["body"]?.nonemptyString
            url = try row.text("html_url")
            review = row["state"]?.stringValue
            reviewID = row[review == nil ? "pull_request_review_id" : "id"]?.exactIntegerValue
            commit = row["commit_id"]?.nonblankString
            originalCommit = row["original_commit_id"]?.nonblankString
            path = row["path"]?.stringValue
            line = row["line"]?.exactIntegerValue
            replyTo = row["in_reply_to_id"]?.exactIntegerValue
            if number == nil, row["user"]?.objectValue?["type"] == .string("Bot") { shorten() }
        }

        mutating func shorten() {
            guard let body, body.count > 240 else { return }
            self.body = String(body.prefix(239)) + "…"
            shortened = true
        }
    }

    struct Pull: DoorAnswer {
        let base: String
        let head: String
        let sha: String
        let repo: String
        let number: Int
        let merged: Bool
        let requestedReviewers: [String]?
        let requestedTeams: [String]?
        let mergedBy: String?
        let mergeCommit: String?
        let additions: Int
        let deletions: Int
        let changedFiles: Int
        let commits: Int
        let inlineComments: Int

        init(_ row: Row) throws {
            let target = try row.nested("base")
            base = try target.text("ref")
            repo = try target.nested("repo").text("full_name")
            number = try row.countOf("number")
            guard let merged = row["merged"]?.boolValue else { throw GitHub.malformed }
            self.merged = merged
            requestedReviewers = try row["requested_reviewers"]?.arrayValue?.map { try ($0.objectValue ?? [:]).text("login") }
            requestedTeams = try row["requested_teams"]?.arrayValue?.map { try ($0.objectValue ?? [:]).text("slug") }
            let head = try row.nested("head")
            self.head = try head.text("label")
            sha = try head.text("sha")
            mergedBy = row.login("merged_by")
            mergeCommit = merged ? row["merge_commit_sha"]?.stringValue : nil
            additions = try row.countOf("additions")
            deletions = try row.countOf("deletions")
            changedFiles = try row.countOf("changed_files")
            commits = try row.countOf("commits")
            inlineComments = try row.countOf("review_comments")
        }
    }

    struct Change: DoorAnswer {
        let path: String
        let previous: String?
        let status: String
        let additions: Int
        let deletions: Int
        let patch: String?

        init(_ row: Row, patch: Bool) throws {
            path = try row.text("filename")
            previous = row["previous_filename"]?.stringValue
            status = try row.text("status")
            additions = try row.countOf("additions")
            deletions = try row.countOf("deletions")
            self.patch = patch ? row["patch"]?.stringValue : nil
        }
    }

    struct Commit: DoorAnswer {
        let sha: String
        let at: String
        let author: String
        let login: String?
        let committer: String?
        let committerLogin: String?
        let message: String

        init(_ row: Row, full: Bool) throws {
            sha = try row.text("sha")
            let git = try row.nested("commit")
            let written = try git.nested("author")
            let landed = try git.nested("committer")
            at = try landed.text("date")
            author = try written.text("name")
            let writer = row.login("author")
            login = writer
            let name = try landed.text("name")
            let same = author == name && writer == row.login("committer") && written["email"] == landed["email"]
            committer = same ? nil : name
            committerLogin = same ? nil : row.login("committer")
            let text = try git.text("message")
            message = full ? text : String(text.prefix { !$0.isNewline })
        }
    }

    struct Release: DoorAnswer {
        let tag: String
        let name: String?
        let by: String?
        let at: String
        let draft: Bool?
        let prerelease: Bool?
        let assetDownloads: Int
        let url: String

        init(_ row: Row) throws {
            tag = try row.text("tag_name")
            name = row["name"]?.nonblankString == tag ? nil : row["name"]?.nonblankString
            by = row.login("author")
            at = try row["published_at"]?.stringValue ?? row.text("created_at")
            draft = row["draft"] == .bool(true) ? true : nil
            prerelease = row["prerelease"] == .bool(true) ? true : nil
            guard let assets = row["assets"]?.arrayValue else { throw GitHub.malformed }
            assetDownloads = try assets.reduce(0) { try $0 + ($1.objectValue ?? [:]).countOf("download_count") }
            url = try row.text("html_url")
        }
    }

    struct Run: DoorAnswer {
        let name: String?
        let branch: String?
        let sha: String
        let by: String?
        let at: String
        let outcome: String
        let url: String

        init(_ row: Row) throws {
            name = row["name"]?.stringValue
            branch = row["head_branch"]?.stringValue
            sha = try row.text("head_sha")
            by = row.login("actor")
            at = try row.text("created_at")
            outcome = try row["conclusion"]?.stringValue ?? row.text("status")
            url = try row.text("html_url")
        }
    }

    typealias Row = [String: JSONValue]
    static var malformed: ToolFailureError { ToolFailureError("I couldn't read a GitHub record.", effects: .none) }

    func thread(_ number: Int) async throws -> Thread {
        guard let row = try await request("issues/\(number)").json.objectValue else { throw Self.malformed }
        let item = try Thread(row, full: true)
        let section = item.type == "pull" ? "pull" : "issues"
        let expected = "https://github.com/\(repo)/\(section)/\(number)"
        guard item.id.lowercased() == expected.lowercased(), item.number == number else {
            throw ToolFailureError("GitHub returned another thread at \(item.id). Check its address first.", effects: .none)
        }
        return item
    }

    fileprivate struct Batch<Element: Sendable>: Sendable {
        var rows: [Element] = []
        var gaps: [String] = []
        var received = false
        var more = false
    }

    private func pages<T: Sendable>(_ path: String, list: String? = nil, newest: Int? = nil,
                                    _ project: @Sendable (Row) throws -> T) async -> Batch<T> {
        var batch = Batch<T>()
        var page = 1
        let separator = path.contains("?") ? "&" : "?"
        do {
            while true {
                let response = try await request("\(path)\(separator)per_page=\(newest ?? 100)&page=\(page)")
                let json = response.json
                let value: JSONValue? = if let list { json.objectValue?[list] } else { json }
                guard let rows = value?.arrayValue else { throw Self.malformed }
                batch.received = true
                var unreadable = 0
                for row in rows {
                    do {
                        guard let fields = row.objectValue else { throw Self.malformed }
                        batch.rows.append(try project(fields))
                    } catch { unreadable += 1 }
                }
                if unreadable > 0 { batch.gaps.append("\(path) page \(page). I couldn't read \(unreadable) records.") }
                if newest != nil {
                    batch.more = response.more
                    break
                }
                if !response.more {
                    if let total = json.objectValue?["total_count"]?.exactIntegerValue, total != batch.rows.count {
                        batch.gaps.append("\(path) returned \(batch.rows.count) of \(total).")
                    }
                    if list == "workflow_runs", batch.rows.count >= 1_000 {
                        batch.gaps.append("GitHub limits filtered runs to 1,000. Earlier runs may be missing.")
                    }
                    break
                }
                guard !rows.isEmpty else { throw Self.malformed }
                page += 1
            }
        } catch {
            batch.gaps.append("\(path) page \(page). \(error.localizedDescription)")
        }
        return batch
    }

    private func checks(_ sha: String) async -> Batch<Check> {
        guard sha.wholeMatch(of: /[0-9a-fA-F]+/) != nil else { return Batch(gaps: ["Invalid commit SHA."]) }
        async let runs = pages("commits/\(sha)/check-runs", list: "check_runs") { try Check($0, run: true) }
        async let statuses = pages("commits/\(sha)/status", list: "statuses") { try Check($0, run: false) }
        let (checks, states) = await (runs, statuses)
        return Batch(rows: checks.rows + states.rows, gaps: checks.gaps + states.gaps, received: checks.received || states.received)
    }

    func reading(_ target: Target, input: Row, newest: Int) async throws -> Reading {
        var result = Reading(repo: repo, access: login.map { "@\($0)" } ?? "public")
        let patch = input["patch"] == .bool(true)
        if let number = target.number {
            let item = try await thread(number)
            result.threads = [item]
            async let discussion = pages("issues/\(number)/comments") { try Remark($0, number: number) }
            if item.type == "pull" {
                let path = "pulls/\(number)"
                async let reviews = pages(path + "/reviews") { try Remark($0, number: number) }
                async let notes = pages(path + "/comments") { try Remark($0, number: number) }
                async let changes = pages(path + "/files") { try Change($0, patch: patch) }
                async let history = pages(path + "/commits") { try Commit($0, full: true) }
                do {
                    guard let row = try await request(path).json.objectValue else { throw Self.malformed }
                    let pull = try Pull(row)
                    guard pull.repo.lowercased() == repo.lowercased(), pull.number == number,
                          Projects.Git.validID(pull.sha) else { throw Self.malformed }
                    result.pull = pull
                } catch { result.gaps.append("\(path). \(error.localizedDescription)") }
                if let head = result.pull?.sha {
                    let latest = await checks(head)
                    if latest.received { result.checks = latest.rows; result.checksState = Check.state(latest); result.checkedSha = head }
                    result.gaps += latest.gaps
                }
                let (review, inline, files, commits) = await (reviews, notes, changes, history)
                result.gaps += review.gaps + inline.gaps
                result.gaps += files.gaps + commits.gaps
                if review.received || inline.received {
                    result.talk = Self.reviewed(review.rows, head: result.pull?.sha, complete: review.gaps.isEmpty) + inline.rows
                }
                if files.received { result.files = files.rows }
                if commits.received { result.commits = commits.rows }
                if let pull = result.pull {
                    result.check("files", files.rows.count, pull.changedFiles)
                    result.check("commits", commits.rows.count, pull.commits)
                    if commits.rows.count == pull.commits, commits.rows.last?.sha != pull.sha {
                        result.gaps.append("The pull head and commit list disagree.")
                    }
                    result.check("inline comments", inline.rows.count, pull.inlineComments)
                }
            } else if patch {
                throw ToolFailureError("This issue has no pull request patch.", effects: .none)
            }
            let comments = await discussion
            result.gaps += comments.gaps
            result.check("comments", comments.rows.count, item.comments)
            if comments.received || result.talk != nil {
                result.talk = ((result.talk ?? []) + comments.rows).sorted { ($0.at ?? "~") < ($1.at ?? "~") }
            }
        } else if let sha = target.commit {
            let path = "commits/\(sha)"
            var next = try await request(path + "?per_page=100")
            guard let row = next.json.objectValue else { throw Self.malformed }
            let commit = try Commit(row, full: true)
            async let latest = checks(commit.sha)
            result.commits = [commit]
            result.files = []
            var page = 1
            do {
                while true {
                    guard let files = next.json.objectValue?["files"]?.arrayValue else { throw Self.malformed }
                    for file in files {
                        do { result.files?.append(try Change(file.objectValue ?? [:], patch: patch)) }
                        catch { result.gaps.append("Unreadable file on \(path) page \(page).") }
                    }
                    if !next.more { break }
                    guard !files.isEmpty else { throw Self.malformed }
                    page += 1
                    next = try await request("\(path)?per_page=100&page=\(page)")
                    guard next.json.objectValue?["sha"]?.stringValue == commit.sha else { throw Self.malformed }
                }
                if let files = result.files, files.count >= 3_000 {
                    result.gaps.append("GitHub limits a commit to 3,000 files. More may be missing.")
                }
                let stats = try row.nested("stats")
                result.check("added lines", result.files?.reduce(0) { $0 + $1.additions } ?? 0, try stats.countOf("additions"))
                result.check("deleted lines", result.files?.reduce(0) { $0 + $1.deletions } ?? 0, try stats.countOf("deletions"))
            } catch { result.gaps.append("\(path) files page \(page). \(error.localizedDescription)") }
            let checked = await latest
            if checked.received { result.checks = checked.rows; result.checksState = Check.state(checked); result.checkedSha = commit.sha }
            result.gaps += checked.gaps
        } else {
            let since: Date
            if let given = input["since"] {
                guard let date = given.stringValue.flatMap({ NativeTimestampFormat.parseISO8601($0) }) else {
                    throw ToolFailureError("I need a date or an ISO 8601 instant for since.", effects: .none)
                }
                since = date
            } else { since = Date().addingTimeInterval(-7 * 86400) }
            result = await overview(since: NativeTimestampFormat.plainZulu(since), newest: input["since"] == nil ? newest : nil)
        }
        try Task.checkCancellation()
        if patch, let missing = result.files?.filter({ $0.patch == nil }).count, missing > 0 {
            result.gaps.append("GitHub supplied no hunks for \(missing) files.")
        }
        if result.about == nil, result.threads == nil, result.commits == nil, result.talk == nil, result.releases == nil, result.runs == nil {
            throw ToolFailureError(result.gaps.joined(separator: " "), effects: .none)
        }
        if !result.gaps.isEmpty { result.coverage = "partial" }
        return result
    }

    private static func reviewed(_ rows: [Remark], head: String?, complete: Bool) -> [Remark] {
        var later = Set<String>()
        var reviews = rows
        for index in rows.indices.reversed() {
            let row = rows[index]
            if let commit = row.commit, let head { reviews[index].revision = commit == head ? "current" : "historical" }
            if row.review == "DISMISSED" {
                reviews[index].disposition = "dismissed"
            } else if row.review == "APPROVED" || row.review == "CHANGES_REQUESTED" {
                if let user = row.by?.lowercased(), !later.insert(user).inserted {
                    reviews[index].disposition = "superseded"
                } else {
                    let active = row.review == "CHANGES_REQUESTED" ? "standing" : "latest"
                    reviews[index].disposition = complete && row.by != nil ? active : "unknown"
                }
            }
        }
        return reviews
    }

    func read(_ target: Target, input: Row, newest: Int) async throws -> JSONValue {
        let result = try await reading(target, input: input, newest: newest)
        var markers: Row = ["effects": .string("none")]
        for name in result.more ?? [] {
            let list = name.hasSuffix(" threads") ? "threads" : name
            markers[list + "_has_more"] = .bool(true)
        }
        return try result.answer(status: result.gaps.isEmpty ? "completed" : "partial", markers)
    }

    private func overview(since: String, newest: Int?) async -> Reading {
        async let open = pages("issues?state=open&sort=updated", newest: newest) { try Thread($0, full: false) }
        async let closed = pages("issues?state=closed&sort=updated&since=\(since)", newest: newest) { try Thread($0, full: false) }
        async let discussion = pages("issues/comments?sort=created&direction=desc&since=\(since)", newest: newest) { try Remark($0) }
        async let inline = pages("pulls/comments?sort=created&direction=desc&since=\(since)", newest: newest) { try Remark($0) }
        async let releases = pages("releases", newest: newest) { try Release($0) }
        async let runs = pages("actions/runs?created=%3E%3D\(since)", list: "workflow_runs", newest: newest) { try Run($0) }
        async let history = pages("commits?since=\(since)", newest: newest) { try Commit($0, full: false) }
        var result = Reading(repo: repo, access: login.map { "@\($0)" } ?? "public", since: since)
        do {
            guard let row = try await request("").json.objectValue else { throw Self.malformed }
            result.about = try Repository(row)
        } catch { result.gaps.append("Repository. \(error.localizedDescription)") }
        let (active, recent, replies, notes) = await (open, closed, discussion, inline)
        let (tags, builds, commits) = await (releases, runs, history)
        let more = [("open threads", active.more), ("closed threads", recent.more), ("talk", replies.more || notes.more),
                    ("commits", commits.more), ("releases", tags.more && tags.rows.allSatisfy { $0.at >= since }), ("runs", builds.more)].filter(\.1).map(\.0)
        if !more.isEmpty { result.more = more }
        if newest == nil, let about = result.about { result.check("open issues and pulls", active.rows.count, about.openIssuesAndPulls) }
        let threads = (active.rows + recent.rows).sorted { $0.updatedAt > $1.updatedAt }
        var nodes = Set<String>()
        if active.received || recent.received {
            result.threads = threads.filter { nodes.insert($0.node).inserted }
            if threads.count != nodes.count { result.gaps.append("Threads moved during the read. I saw a thread twice.") }
        }
        if replies.received || notes.received {
            result.talk = (replies.rows + notes.rows).sorted { ($0.at ?? "") > ($1.at ?? "") }
        }
        if commits.received { result.commits = commits.rows }
        if tags.received { result.releases = tags.rows.filter { $0.at >= since }.sorted { $0.at > $1.at } }
        if builds.received { result.runs = builds.rows }
        result.gaps += active.gaps + recent.gaps
        result.gaps += replies.gaps + notes.gaps
        result.gaps += tags.gaps + builds.gaps + commits.gaps
        return result
    }
}

private extension GitHub.Reading {
    mutating func check(_ name: String, _ count: Int, _ expected: Int) {
        if count != expected { gaps.append("I read \(count) \(name). GitHub reports \(expected).") }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    func text(_ key: String) throws -> String {
        guard let text = self[key]?.stringValue else { throw GitHub.malformed }
        return text
    }

    func countOf(_ key: String) throws -> Int {
        guard let count = self[key]?.exactIntegerValue, count >= 0 else { throw GitHub.malformed }
        return count
    }

    func nested(_ key: String) throws -> Self {
        guard let row = self[key]?.objectValue else { throw GitHub.malformed }
        return row
    }

    func login(_ key: String) -> String? { self[key]?.objectValue?["login"]?.stringValue }
}
