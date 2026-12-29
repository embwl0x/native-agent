import Foundation
import PersistenceCore
import SenseCore
import MacNerves
import NativeAgentCore
import DeskCore
import ProviderRouting
import MindCore
import NativeAgentShared
// Blueprint: | `QuietSetting.swift` | Checked setting declaration, read and write, with the page that draws its row where that is not its own (`shownOn`) |

public struct QuietSetting: Sendable {
    public enum Kind: String, Sendable {
        case boolean, text, choice, number
        case list
    }

    public let id: String
    public let page: String
    public private(set) var tab: String?
    public private(set) var shownOn: String?
    public let label: String
    public let kind: Kind
    public let choices: [String]
    public let liveChoices: (@MainActor @Sendable (@escaping QuietSettingsHostProvider) async throws -> [String])?
    public let note: String
    public let ownerOnly: Bool
    public private(set) var mindOwned = false
    private var directional = false
    var independentOfTrust: Bool { mindOwned || directional }
    private var canReplaceUnreadableValue = false
    public private(set) var defaultsKey: String?
    public let readsAnotherDevice: Bool
    public let read: @MainActor @Sendable (any SettingsHost) async throws -> JSONValue
    public private(set) var storedRead: StoredRead?
    public private(set) var write: (@MainActor @Sendable (any SettingsHost, JSONValue, QuietSettingWrite) async throws -> Void)?
    public private(set) var check: (@MainActor @Sendable (any SettingsHost, JSONValue, Turn) async -> QuietSettingError?)?

    public init(
        id: String,
        page: String,
        label: String,
        kind: Kind,
        choices: [String] = [],
        liveChoices: (@MainActor @Sendable (@escaping QuietSettingsHostProvider) async throws -> [String])? = nil,
        note: String = "",
        ownerOnly: Bool = false,
        readsAnotherDevice: Bool = false,
        read: @escaping @MainActor @Sendable (any SettingsHost) async throws -> JSONValue,
        write: (@MainActor @Sendable (any SettingsHost, JSONValue, QuietSettingWrite) async throws -> Void)? = nil,
        check: (@MainActor @Sendable (any SettingsHost, JSONValue, Turn) async -> QuietSettingError?)? = nil
    ) {
        self.id = id
        self.page = page
        self.label = label
        self.kind = kind
        self.choices = choices
        self.storedRead = nil
        self.liveChoices = liveChoices
        self.note = note
        self.ownerOnly = ownerOnly
        self.readsAnotherDevice = readsAnotherDevice
        self.read = { host in
            if page == "trust", host.trustPolicy == nil {
                throw QuietSettingError.unavailable("Trust policy is unavailable. Read Trust and repair its reported policy error before reading this control.")
            }
            return try await read(host)
        }
        self.check = check
        if let write {
            self.write = { @MainActor @Sendable host, value, context in
                if page == "trust", host.trustPolicy == nil {
                    throw QuietSettingError.unavailable("""
                        Trust policy is unavailable. Read Trust and repair its reported policy error before changing this control.
                        """)
                }
                if let refused = await check?(host, value, context.turn) { throw refused }
                try await write(host, value, context)
            }
        } else {
            self.write = nil
        }
    }

    public init(
        id: String, page: String, label: String, kind: Kind,
        note: String = "", read: StoredRead,
        write: (@MainActor @Sendable (any SettingsHost, JSONValue, QuietSettingWrite) async throws -> Void)? = nil
    ) {
        self.init(id: id, page: page, label: label, kind: kind, note: note,
                  read: { host in try await read.value(dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot()) },
                  write: write)
        self.storedRead = read
    }

    public struct Descriptor: Sendable {
        public let id: String
        public let label: String
        public let kind: Kind
        public let note: String
        public let editable: Bool
    }

    public var descriptor: Descriptor {
        Descriptor(id: id, label: label, kind: kind, note: note, editable: write != nil && !readsAnotherDevice)
    }

    public struct ReadSnapshot: Sendable {
        public enum Reading: Sendable {
            case value(JSONValue)
            case stored(StoredRead)
            case unavailable(String)
            case unreadable(String)
        }
        public let setting: Descriptor
        public let choices: [String]?
        public let reading: Reading

        public func value(dataRoot: URL) async throws -> JSONValue {
            switch reading {
            case .value(let value): return value
            case .stored(let read): return try await read.value(dataRoot: dataRoot)
            case .unavailable(let problem): throw QuietSettingError.unavailable(problem)
            case .unreadable(let problem): throw QuietSettingError.unreadable(problem)
            }
        }
    }

    @MainActor
    public func snapshot(host: any SettingsHost) async throws -> ReadSnapshot {
        var offered: [String]?
        let reading: ReadSnapshot.Reading
        do {
            if kind == .choice { offered = try await liveChoices?({ host }) ?? choices }
            if let storedRead { reading = .stored(storedRead) }
            else { reading = .value(try await read(host)) }
        } catch is CancellationError { throw CancellationError() }
        catch QuietSettingError.unreadable(let problem) {
            reading = .unreadable(problem)
            if offered == nil, !choices.isEmpty { offered = choices }
        }
        catch { reading = .unavailable(error.localizedDescription) }
        return ReadSnapshot(setting: descriptor, choices: offered, reading: reading)
    }

    public enum StoredRead: Sendable {
        case multimodal(KeyPath<TrustMultimodalPolicy, Bool> & Sendable)
        case memory(KeyPath<TrustMemoryPolicy, Bool> & Sendable)
        case dreams
        case remCycle
        case meaningBasedMemory

        @concurrent public func value(dataRoot: URL) async throws -> JSONValue {
            try Task.checkCancellation()
            switch self {
            case .multimodal(let key):
                let policy = try await SettingsActions.readMindPolicy(root: dataRoot)
                return .bool((policy.multimodalPolicy ?? TrustMultimodalPolicy())[keyPath: key])
            case .memory(let key):
                let policy = try await SettingsActions.readMindPolicy(root: dataRoot)
                return .bool((policy.memoryPolicy ?? TrustMemoryPolicy())[keyPath: key])
            case .dreams:
                let policy = try TrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked()
                return .bool(try DreamREMGatePolicy(policy: policy).dreamSaved)
            case .remCycle:
                let policy = try await SettingsActions.readMindPolicy(root: dataRoot)
                return .bool(policy.trainingPolicy?.rem_cycle_enabled ?? true)
            case .meaningBasedMemory:
                let owner = MemoryStore.resolvedOwner(dataRoot: dataRoot)
                let runtime: ManagedEmbeddingProvider
                do { runtime = try await owner.managedEmbeddingRuntime() }
                catch is CancellationError { throw CancellationError() }
                catch {
                    throw QuietSettingError.unavailable(error.localizedDescription
                        + " Open Memories and repair its reported storage problem before reading this setting.")
                }
                let snapshot = runtime.snapshot()
                guard snapshot.requestedBackend != ManagedEmbeddingProvider.failClosedBackend else {
                    throw QuietSettingError.unavailable((snapshot.lastLoadError ?? "The saved embeddings configuration could not be read.")
                        + " Repair config/embeddings.json in the app data folder before reading or changing meaning-based memory.")
                }
                return .bool(snapshot.requestedBackend != ManagedEmbeddingProvider.mockBackend)
            }
        }
    }

    public func onTab(_ tab: String) -> QuietSetting {
        var row = self
        row.tab = tab
        return row
    }

    func shown(on page: String) -> QuietSetting {
        var row = self
        row.shownOn = page
        return row
    }

    public func watchingDefaults(_ key: String) -> QuietSetting {
        var row = self
        row.defaultsKey = key
        return row
    }

    static func mayRaise(_ id: String, _ value: JSONValue, _ turn: Turn) -> Bool {
        if SettingsActions.personDecided(setting: id, value: value, turn: turn) { return true }
        return userOpened(turn)
    }

    static func userOpened(_ turn: Turn?) -> Bool {
        guard let turn, turn.rows.hiddenInput == nil, turn.rows.questionRunID == nil, let session = turn.session, let surface = turn.envelope?.surface else { return false }
        return TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: turn.dataRoot, turn: turn)
    }

    static func refusal(_ label: String) -> QuietSettingError {
        .badValue("I can raise \(label) only in a turn you started. You can also change it in Settings.")
    }

    private func level(_ value: JSONValue) throws -> Int {
        switch kind {
        case .boolean: return try SettingsActions.boolValue(value, label) ? 1 : 0
        case .number: return try SettingsActions.intValue(value, label)
        case .choice:
            if let raw = value.stringValue, let rank = choices.firstIndex(of: raw) { return rank }
        default: break
        }
        throw QuietSettingError.badValue("Choose one of the levels for \(label).")
    }

    func userRaises() -> QuietSetting {
        var row = self
        row.directional = true
        let verify: @MainActor @Sendable (any SettingsHost, JSONValue, Turn) async -> QuietSettingError? = { host, value, turn in
            if let refusal = await check?(host, value, turn) { return refusal }
            do {
                let wanted = try level(value)
                guard wanted > 0, !Self.mayRaise(id, value, turn) else { return nil }
                guard let saved = try? await read(host), wanted <= (try level(saved)) else { return Self.refusal(label) }
                return nil
            } catch { return .badValue(error.localizedDescription) }
        }
        row.check = verify
        if let write {
            row.write = { host, value, context in
                if let refusal = await verify(host, value, context.turn) { throw refusal }
                try await write(host, value, context)
            }
        }
        return row
    }

    public func ownedByMind() -> QuietSetting {
        var row = self
        row.mindOwned = true
        return row
    }

    func replacingUnreadableValue() -> QuietSetting {
        var setting = self
        setting.canReplaceUnreadableValue = true
        return setting
    }

    public static let keptAsideSuffix = ".unreadable"

    @MainActor
    func readBeforeWrite(_ host: any SettingsHost, repairing: Bool) async throws -> JSONValue? {
        do { return try await read(host) }
        catch let failure as ToolFailureError where repairing && canReplaceUnreadableValue && failure.recovery == .repair {
            return nil
        } catch QuietSettingError.unreadable where repairing && defaultsKey != nil {
            return nil
        }
    }

    @MainActor
    func keepDamagedAside(_ host: any SettingsHost, replacement: JSONValue) async throws -> String? {
        guard let key = defaultsKey else { return nil }
        do { _ = try await read(host); return nil } catch QuietSettingError.unreadable {}
        _ = try await normalized(replacement, host: host)
        return try Self.keepAside(key: key)
    }

    public static func keepAside(key: String) throws -> String? {
        guard let damaged = UserDefaults.standard.object(forKey: key) else { return nil }
        let aside = key + keptAsideSuffix
        UserDefaults.standard.set(damaged, forKey: aside)
        guard UserDefaults.standard.object(forKey: aside) != nil else {
            throw QuietSettingError.unavailable("The unreadable \(key) could not be kept aside as \(aside), so nothing was written.")
        }
        return aside
    }

    @MainActor
    func normalized(_ value: JSONValue, host: any SettingsHost) async throws -> JSONValue {
        switch kind {
        case .boolean: return .bool(try SettingsActions.boolValue(value, label))
        case .number: return .int(Int64(try SettingsActions.intValue(value, label)))
        case .choice:
            let offered = try await liveChoices?({ host }) ?? choices
            guard let picked = value.scalarText, offered.contains(picked) else {
                throw QuietSettingError.badValue("\(label) takes one of: \(offered.joined(separator: ", ")).")
            }
            return .string(picked)
        case .text, .list: return value
        }
    }

    public func writable(dataRoot: URL, turn: Turn) async throws -> Bool {
        guard write != nil else { return false }
        if !ownerOnly { return true }
        return try await TrustCenter(dataRoot: dataRoot).agentOwnsLevers(turn: turn)
    }

    public func catalogRow(host: @escaping QuietSettingsHostProvider, dataRoot: URL, turn: Turn) async throws -> JSONValue {
        let writable = try await writable(dataRoot: dataRoot, turn: turn)
        var row: [String: JSONValue] = [
            "id": .string(id),
            "page": .string(page),
            "label": .string(label),
            "type": .string(kind.rawValue),
            "writable": .bool(writable),
        ]
        let offered = try await (liveChoices?(host) ?? choices)
        if !offered.isEmpty { row["choices"] = .array(offered.map { .string($0) }) }
        let guidance = directional ? "Raise only in the user’s turn." : mindOwned ? "Yours to set in either direction; no request needed." : ""
        let notes = [guidance, note].filter { !$0.isEmpty }
        if !notes.isEmpty { row["note"] = .string(notes.joined(separator: " ")) }
        if ownerOnly && !writable { row["owner_only"] = .bool(true) }
        if write == nil { row["refusal"] = .string("Read only.") }
        else if ownerOnly && !writable { row["refusal"] = .string(SettingsActions.ownerOnlyRefusal) }
        return .object(row)
    }
}
