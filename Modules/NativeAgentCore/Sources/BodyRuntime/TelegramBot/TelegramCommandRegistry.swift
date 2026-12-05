import Foundation
// Blueprint: | `TelegramCommandRegistry.swift` | Telegram command identity, registry and slash parsing. |

public struct TelegramBotCommand: Sendable, Codable, Equatable {
    public let command: String
    public let description: String

    public init(command: String, description: String) {
        self.command = command
        self.description = description
    }
}

public enum TelegramSlashCommand: String, Sendable, Codable, Equatable {
    case status
    case new
    case session
    case stop
    case retry
    case sessions
    case resume
    case provider
    case model
    case think
    case fast
    case brain
    case persona
    case remember
    case note
    case scratch
    case tools
    case approve
    case deny
    case restart
    case help
}

public struct TelegramSlashCommandDefinition: Sendable, Equatable {
    public let name: String
    public let aliases: [String]
    public let args: String?
    public let handler: TelegramSlashCommand
    public let showInMenu: Bool

    public init(
        name: String,
        aliases: [String] = [],
        args: String? = nil,
        handler: TelegramSlashCommand,
        showInMenu: Bool = true
    ) {
        self.name = name
        self.aliases = aliases
        self.args = args
        self.handler = handler
        self.showInMenu = showInMenu
    }

    public var usage: String {
        if let args, !args.isEmpty {
            return "/\(name) \(args)"
        }
        return "/\(name)"
    }

}

public struct TelegramParsedSlashCommand: Sendable, Equatable {
    public let definition: TelegramSlashCommandDefinition
    public let rawName: String
    public let args: [String]

    public init(
        definition: TelegramSlashCommandDefinition,
        rawName: String,
        args: [String]
    ) {
        self.definition = definition
        self.rawName = rawName
        self.args = args
    }
}

public enum TelegramCommandRegistry {
    public static let version = "2026-09-01-telegram-command-registry-v5"

    /// Only the first six controls appear in the menu and /help; hidden spellings remain dispatchable.
    public static let definitions: [TelegramSlashCommandDefinition] = [
        .init(name: "stop", aliases: ["cancel"], handler: .stop),
        // `/reset` and `/clear` start a new conversation without wiping the shared transcript.
        .init(name: "new", aliases: ["start", "reset", "clear"], handler: .new),
        .init(name: "retry", aliases: ["again"], handler: .retry),
        .init(name: "approve", aliases: ["approved", "allow"], args: "<id>", handler: .approve),
        .init(name: "deny", aliases: ["denied", "reject", "rejected"], args: "<id>", handler: .deny),
        .init(name: "help", aliases: ["h"], handler: .help),

        .init(name: "status", aliases: ["stats"], handler: .status, showInMenu: false),
        .init(name: "model", args: "[number|provider model]", handler: .model, showInMenu: false),
        .init(name: "sessions", aliases: ["recent"], handler: .sessions, showInMenu: false),
        .init(name: "resume", aliases: ["switch"], args: "<id>", handler: .resume, showInMenu: false),
        .init(name: "provider", handler: .provider, showInMenu: false),
        .init(name: "brain", handler: .brain, showInMenu: false),
        .init(name: "think", args: "<low|medium|high|xhigh|max|ultra>", handler: .think, showInMenu: false),
        .init(name: "fast", args: "<on|off>", handler: .fast, showInMenu: false),
        .init(name: "persona", args: "[name]", handler: .persona, showInMenu: false),
        .init(name: "remember", args: "<text>", handler: .remember, showInMenu: false),
        .init(name: "note", args: "<text>", handler: .note, showInMenu: false),
        .init(name: "scratch", args: "<key> <value>", handler: .scratch, showInMenu: false),
        .init(name: "tools", handler: .tools, showInMenu: false),
        .init(name: "session", args: "status|new|reset", handler: .session, showInMenu: false),
        .init(name: "restart", args: "[reason]", handler: .restart, showInMenu: false),
    ]

    public static var menuCommandNames: [String] {
        definitions
            .filter(\.showInMenu)
            .map(\.name)
    }

    public static func parse(text raw: String) -> TelegramParsedSlashCommand? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let parts = trimmed
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map(String.init)
        guard let first = parts.first else { return nil }
        let rawName = normalizeName(first)
        guard let definition = definitions.first(where: {
            $0.name == rawName || $0.aliases.contains(rawName)
        }) else { return nil }
        return TelegramParsedSlashCommand(
            definition: definition,
            rawName: rawName,
            args: Array(parts.dropFirst())
        )
    }

    public static func addressedBotUsername(text raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        guard let first = trimmed
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .first else { return nil }
        guard let atIdx = first.firstIndex(of: "@") else { return nil }
        let suffix = String(first[first.index(after: atIdx)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : suffix
    }

    private static func normalizeName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("/") { name.removeFirst() }
        if let atIdx = name.firstIndex(of: "@") {
            name = String(name[..<atIdx])
        }
        return name.lowercased()
    }
}
