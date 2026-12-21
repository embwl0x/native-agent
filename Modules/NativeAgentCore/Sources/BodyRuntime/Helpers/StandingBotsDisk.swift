import Foundation
import NativeAgentCore
import Darwin
import PersistenceCore
import DeskCore
// Blueprint: | `StandingBotsDisk.swift` | `StandingBotsDisk` struct; `validatePath`, `locked` |

struct StandingBotsDisk: Sendable {
    let root: URL
    private let dataRoot: URL
    init(dataRoot: URL) {
        self.dataRoot = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        root = self.dataRoot.appendingPathComponent("bots", isDirectory: true)
    }

    func validatePath(_ path: URL) throws {
        guard let relative = NativeAgentWorkspaceRoot.relativePath(path.standardizedFileURL.path, under: dataRoot.path), !relative.isEmpty else {
            throw StandingBotsError.corruptStore("bot storage outside data root")
        }
        var current = dataRoot
        for component in relative.split(separator: "/") {
            current.appendPathComponent(String(component))
            var info = stat()
            if unsafe lstat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT != S_IFLNK else {
                    throw StandingBotsError.corruptStore("symlink in bot storage")
                }
            } else if errno != ENOENT {
                throw StandingBotsError.corruptStore("bot storage path unavailable")
            }
        }
    }

    func locked<T>(_ body: () throws -> T) throws -> T {
        try validatePath(root.appendingPathComponent("store.lock"))
        return try CredentialFileLock.withLock(root.appendingPathComponent("store"), body)
    }

    func read<T: Decodable>(_ type: T.Type, at path: URL) throws -> T? {
        guard let data = try bytes(at: path) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    func bytes(at path: URL) throws -> Data? {
        try validatePath(path)
        do { return try Data(contentsOf: path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func write<T: Encodable>(_ value: T, at path: URL) throws {
        try validatePath(path)
        try DurableFiles.writeDataAtomicDurable(encode(value), to: path)
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    func files(at directory: URL, extension suffix: String) throws -> [URL] {
        try validatePath(directory)
        do {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == suffix }.sorted { $0.path < $1.path }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    func definitionPath(_ id: UUID) -> URL {
        root.appendingPathComponent("definitions").appendingPathComponent(id.uuidString + ".json")
    }

    func definition(_ id: UUID) throws -> BotDefinitionDocument {
        guard let document = try read(BotDefinitionDocument.self, at: definitionPath(id)) else {
            throw StandingBotsError.notFound(id)
        }
        guard document.definition.id == id, document.audit.last?.definition == document.definition.authored else {
            throw StandingBotsError.corruptStore("definition/audit mismatch")
        }
        try validate(document.definition)
        return document
    }

    func validate(_ bot: BotDefinition, validateCron: Bool = false) throws {
        guard !bot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !bot.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              bot.briefAgentWhen == nil || bot.notificationCondition == nil,
              bot.automaticUntil == nil || (bot.hasAutomaticWork && bot.automaticUntil?.timeIntervalSince1970.isFinite == true),
              bot.briefVersion > 0, bot.budget.tokens > 0, (bot.dailyTokenCeiling ?? 1) > 0,
              bot.createdAt.timeIntervalSince1970.isFinite, bot.updatedAt.timeIntervalSince1970.isFinite else {
            throw StandingBotsError.invalidValue("definition")
        }
        if let trigger = bot.eventTrigger {
            guard !trigger.filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw StandingBotsError.invalidValue("An event trigger needs a channel ID.")
            }
            if !BotEventTrigger.isChannelID(trigger.filter) {
                throw StandingBotsError.invalidValue("A Slack trigger needs the channel ID, such as C0123ABCD.")
            }
        }
        switch bot.cadence {
        case .manual: return
        case .interval(let seconds):
            let floor = validateCron ? try BotRunLimits.checkedMinimumInterval() : 60
            guard seconds.isFinite, seconds >= floor else {
                throw ToolFailureError("The agent's bot cadence must be at least \(floor / 60) minutes.",
                    argumentPath: "$.cadence.interval.seconds", accepted: "A finite number of seconds at least \(floor).", effects: .none)
            }
        case .cron(let expression):
            guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StandingBotsError.invalidValue("cron") }
            if validateCron { _ = try Self.nextOccurrence(bot, after: bot.updatedAt) }
        }
    }

    static func cronFields(_ expression: String) -> [String: JSONValue] {
        ["type": .string("cron"), "expression": .string(expression)]
    }

    static func intervalFields(_ seconds: TimeInterval) -> [String: JSONValue] {
        ["type": .string("every"), "seconds": Int64(exactly: seconds).map(JSONValue.int) ?? .double(seconds)]
    }

    static func nextOccurrence(_ bot: BotDefinition, after date: Date, zone: TimeZone = .current) throws -> Date {
        let minimumInterval = try BotRunLimits.checkedMinimumInterval()
        switch bot.cadence {
        case .manual: return .distantFuture
        case .interval(let seconds):
            return try OneClock.nextOccurrence(Self.intervalFields(seconds), after: date, zone: zone, intervalFloor: minimumInterval)
        case .cron(let expression):
            do {
                return try OneClock.nextOccurrence(Self.cronFields(expression), after: date, zone: zone)
            } catch { throw StandingBotsError.invalidValue("cron: \(error)") }
        }
    }
}

struct BotDefinitionDocument: Codable {
    var definition: BotDefinition
    var audit: [BotAuditRow]
}
