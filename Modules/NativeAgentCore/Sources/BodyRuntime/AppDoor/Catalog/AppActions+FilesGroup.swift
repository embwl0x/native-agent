import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+FilesGroup.swift` | Files action declarations |

extension AppActions {
    static func filesGroup() throws -> [AppAction] {
        try [
        .fold("image_generate", "chat"),

        .fold("read_file", "files", """
            Pictures via paths or folder + sheet:true. sheet://id whole, /next, /N original. Sound. at picks second, page from 1 or angle. \
            interval:[start,end] samples seconds. crop:[x,y,w,h] in fractions from top left. query finds lines, PDF pages or Word paragraphs. \
            Check unread and next. tail:true reads last lines. position follows text
            """, read: true, brief: "Read paths together. Pictures compare. query finds text, tail reads last lines",
              answer: ["content", "excerpt", "files", "records", "sense_page"]),
        .fold("list_dir", "files", """
            Folders, /Volumes, ~/Library/CloudStorage. recursive:true with name_contains or pictures:true (read sheet) under ~. \
            sort:newest by creation, added by arrival, size by allocation
            """, read: true, brief: "Search names or pictures under ~, newest by creation, size by allocation", answer: ["entries"]),
        .fold("file_info", "files", "Read a file's details without following the final symbolic link", read: true),
        .fold("file_excerpt", "files", read: true),
        .fold("grep", "files", read: true),
        .fold("mac_spotlight_search", "files", ways: DoorActionArguments.Way.each("query", "q", "name"), read: true),
        .fold("write_file", "files"),
        .fold("move_file", "files"),
        .fold("copy_file", "files"),
        .fold("trash_file", "files"),
        .fold("apply_patch", "files", "Change files with a patch; a unified diff, paths relative to cwd",
              warn: #"Example app {action:"files.patch",args:{cwd:"/absolute/path/to/repo",patch:"--- a/note.txt\n+++ b/note.txt\n@@ -1 +1 @@\n-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n"}}; supply actual content/ranges; the marker is only for missing final newlines"#),
        AppAction("github.read", "shell", "Check GitHub issues, pull requests, talk, commits, releases and runs",
                  [.required("repo", .thing(GitHub.Thread.self)), .optional("number", .integer), .optional("since", .dateTime),
                   .optional("commit"), .optional("patch", .boolean)], answers: GitHub.Reading.self,
                  examples: [["repo": .string("owner/repo")]], subject: ["repo"],
                  capabilities: [.toolCall, .safeRead, .networkRead, .appDataRead, .processSpawn],
                  warn: """
                      Project, owner/repo or GitHub URL. Alone: recent open threads and this week's highlights. since reads all from then and all open. \
                      Read or watch a pull by number or URL for reviews and full comments. Watching checks_state wakes me when its checks pass or fail. Commit SHA for one commit. patch:true for hunks. Full Mac uses gh when signed in. Check gaps.
                      """, brief: "Project or owner/repo, number for changes, reviews and checks", tool: "github_read", read: true).holding(.others("GitHub")),
        AppAction("github.comment", "shell", "Post a comment on a GitHub issue or pull request",
                  [.required("thread", .thing(GitHub.Thread.self)), .required("body")], answers: GitHub.Comment.self,
                  examples: [["thread": .string("owner/repo#1"), "body": .string("<comment>")]], subject: ["thread"], irreversible: true, toolClass: .send,
                  capabilities: [.toolCall, .externalSend, .networkRead, .networkWrite, .processSpawn],
                  warn: "Thread from github.read or owner/repo#number. Full Mac and gh. Check an uncertain send before repeating.",
                  tool: "github_comment").holding(.others("GitHub")),
        .fold("git_status", "shell", """
            Read a repository's status; parsed branch and changes; omitted path uses the app's verified source checkout, or workspace when none exists
            """, read: true),
        .fold("git_diff", "shell", "Read a repository's changes; omitted cwd uses the app's verified source checkout, or workspace when none exists", read: true),
        .fold("git_log", "shell", """
            Read commits and changed files; omitted path uses the app's verified source checkout, or workspace when none exists
            """, read: true),
        .fold("repo_dirty_summary", "shell", """
            Find projects. project:name or * shows changes and branches. pushed:true checks tips. Trace a commit to destination on one project
            """, read: true, capabilities: [.safeRead, .networkRead, .toolCall]),
        .fold("shell", "shell", "Run sh in the workspace or cwd (project://Name). Long runs report back. Use run_id for output or stop:true", ShellArgs.parameters,
              warn: """
                  Full Mac file access. Certified literals like pwd and simple git log/status/diff/show run confined as reads. All else counts as writes. \
                  Pre-launch refusals return execution:not_run, effect:none.
                  """, answer: ["stdout"]),
        .fold("bash", "shell", "Run bash in the workspace or cwd (project://Name). Long runs report back. Use run_id for output or stop:true", ShellArgs.parameters,
              warn: "Full Mac file access. Same confined reads and write rules as shell.run. Pre-launch refusals return execution:not_run, effect:none."),
        .fold("swift_build", "shell"),
        .fold("swift_test", "shell"),
        .fold("remote_node_list", "shell", read: true),
        .fold("remote_node_execute", "shell"),
        .fold("restart_app", "shell"),
        .fold("install_app", "shell"),
        .fold("read_page", "web", ways: ReadPageArgs.ways, read: true,
              warn: """
                  Fresh url with optional find (words or list). Reuse HTTP source_receipt.source_id with find this turn. \
                  selection tags passages and counts hits and omissions per question. raw skips the sense, wrong adds repair guidance. \
                  Thin URLs may open in gated background Chrome, possibly signed in. Consent stays untouched. \
                  Several questions search HTTP only. When Chrome supplies text, http_read holds HTTP evidence.
                  """, answer: ["text", "sense_page"]),
        .fold("web_search", "web", read: true),
        .fold("maps_route", "web", "Read a route, distance and driving time between places", read: true,
              warn: """
                  traffic: not_included; time assumes ideal conditions. Every step is returned; step distance covers its path segment, not just its turn/exit.
                  """),
        .fold("maps_search", "web", "Find nearby places and addresses in Maps", read: true,
              warn: "near is optional when query includes near/in/around plus a place, for example coffee near Tampa airport; the result says what was split."),
        ]
    }
}
