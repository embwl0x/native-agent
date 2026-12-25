import BodyRuntime
import AppIntents
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
import DeskCore
// Blueprint: | `NativeAgentIntents.swift` | Named resident-agent Shortcuts: Ask takes files by the tray's rules (type and size before the bytes), a new Desk task comes back as its id and title, Review Approvals lands on what waits on the user and returns the count, and an action that opens nothing starts the app quietly; NativeAgentDoctorIntent admits and settles runs through the live DoctorFacade |

struct ResidentAgentEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = ResidentAgentQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    @MainActor
    static func current() async throws -> ResidentAgentEntity {
        let profile = try await NativeAgentEngine.live.persona.loadProfile()
        return ResidentAgentEntity(id: "resident", name: NativeAgentIdentity.displayName(profile.name))
    }
}

struct ResidentAgentQuery: EntityStringQuery {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    func entities(for identifiers: [String]) async throws -> [ResidentAgentEntity] {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        let agent = try await ResidentAgentEntity.current()
        return identifiers.contains(agent.id) ? [agent] : []
    }

    func entities(matching string: String) async throws -> [ResidentAgentEntity] {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        let agent = try await ResidentAgentEntity.current()
        return agent.name.localizedCaseInsensitiveContains(string) ? [agent] : []
    }

    func suggestedEntities() async throws -> [ResidentAgentEntity] {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        return [try await ResidentAgentEntity.current()]
    }

    func defaultResult() async -> ResidentAgentEntity? {
        do { try await ApplicationLifetime.shared.prepare(quietly: true); return try await ResidentAgentEntity.current() }
        catch { return nil }
    }
}

struct AskResidentAgentIntent: AppIntent {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static let title: LocalizedStringResource = "Ask Your Agent"
    static let description = IntentDescription("Ask the resident agent by name in the conversation you're in.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Agent")
    var agent: ResidentAgentEntity

    @Parameter(title: "Message")
    var message: String

    @Parameter(title: "Files")
    var files: [IntentFile]?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$agent) \(\.$message)") {
            \.$files
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        guard agent.id == (try await ResidentAgentEntity.current()).id else {
            throw $agent.needsValueError("Choose the resident agent.")
        }
        let reply: String
        if #available(macOS 27, *) {
            reply = try await performBackgroundTask {
                try await Self.reply(to: message, with: files ?? [])
            }
        } else {
            reply = try await Self.reply(to: message, with: files ?? [])
        }
        return .result(value: reply, dialog: IntentDialog(stringLiteral: reply))
    }
    static func reply(to message: String, with files: [IntentFile] = []) async throws -> String {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        var attachments: [NativeAgentShared.MultimodalAttachment] = []
        for file in files { attachments.append(try await attachment(file)) }
        return try await NativeAgentEngine.live.replyToIntent(message, attachments: attachments)
    }

    private static func attachment(_ file: IntentFile) async throws -> NativeAgentShared.MultimodalAttachment {
        do {
            if let url = file.fileURL {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let kind = try ChatAttachmentTypeResolver.attachmentKind(url, resolveType: ChatAttachmentTypeResolver.typeAndMime(forExtension:)).get()
                return try await ChatAttachmentTypeResolver.readAttachment(url, kind: kind).get()
            }
            let named = URL(fileURLWithPath: file.filename)
            let kind = try ChatAttachmentTypeResolver.attachmentKind(named, resolveType: ChatAttachmentTypeResolver.typeAndMime(forExtension:)).get()
            let bytes = file.data
            guard bytes.count <= ChatAttachmentTypeResolver.fileByteLimit else {
                throw ChatAttachmentTypeResolver.AttachmentRefusal(message: "File too large (limit: 10 MB): \(file.filename)")
            }
            return .init(type: kind.type, base64: bytes.base64EncodedString(), mime: kind.mime, name: file.filename, byteSize: bytes.count)
        } catch let refusal as ChatAttachmentTypeResolver.AttachmentRefusal {
            throw ToolFailureError(refusal.message, effects: .none)
        }
    }
}

struct NativeAgentStatusIntent: AppIntent {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static let title: LocalizedStringResource = "Get NativeAgent Status"
    static let description = IntentDescription("Checks the local NativeAgent runtime and returns the current health state.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        let health = try await NativeAgentEngine.live.doctor.readHealth()
        let state = health.reachable.map { $0 ? "online" : "unavailable" } ?? "of unknown reachability"
        if #available(macOS 27, *), systemContext.isVoiceOnly {
            return .result(dialog: "NativeAgent is \(state).")
        }
        return .result(dialog: "NativeAgent is \(state). Version \(health.version).")
    }
}

@available(macOS 27, *)
extension AskResidentAgentIntent: LongRunningIntent {}

struct NativeAgentDoctorIntent: AppIntent {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static let title: LocalizedStringResource = "Run NativeAgent Doctor"
    static let description = IntentDescription("Runs the local Doctor check without unsafe repairs.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ApplicationLifetime.shared.prepare()
        let doctor = NativeAgentEngine.live.doctor
        let result = try await doctor.run(measure: {
            try await AppDoctorPort(dataRoot: doctor.dataRoot).runtime.runDoctor()
        })
        let report = result.report
        return .result(dialog: "Doctor finished with status \(report.status). \(report.checks.count) checks ran.")
    }
}

struct DeskTaskEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Desk Task"

    @Property(title: "ID")
    var handle: String

    @Property(title: "Title")
    var title: String

    init() {
        handle = ""
        title = ""
    }

    init(_ item: DeskItem) {
        handle = item.handle
        title = item.title
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(handle)")
    }
}

struct NativeAgentWorkshopTaskIntent: AppIntent {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static let title: LocalizedStringResource = "Create NativeAgent Desk Task"
    static let description = IntentDescription("Creates a directed task on the configured agent's Desk and returns it, with its ID and title.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Title")
    var title: String

    @Parameter(title: "Objective")
    var objective: String

    static var parameterSummary: some ParameterSummary {
        Summary("Create Desk task \(\.$title) for \(\.$objective)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<DeskTaskEntity> & ProvidesDialog {
        try await ApplicationLifetime.shared.prepare(quietly: true)
        let start = try await NativeAgentEngine.live.submitDeskTask(title: title, objective: objective)
        return .result(value: DeskTaskEntity(start.deskItem), dialog: "Desk task started: \(start.deskItem.title).")
    }
}

struct NativeAgentApprovalsIntent: AppIntent {
    @available(macOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    static let title: LocalizedStringResource = "Review NativeAgent Approvals"
    static let description = IntentDescription("Opens what waits on you and returns how many approvals are pending.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try await ApplicationLifetime.shared.prepare()
        let waiting = await NativeAgentEngine.live.waiting.refresh()
        _ = try waiting.approvals.get()
        let pending = waiting.face.refs(.approval).count
        try await AppDelegate.waitForInitialFaceWindow()
        try await AppDelegate.showWaiting()
        return .result(value: pending, dialog: "\(pending) NativeAgent approval\(pending == 1 ? "" : "s") pending.")
    }
}

struct NativeAgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskResidentAgentIntent(),
            phrases: [
                "Ask \(\.$agent) in \(.applicationName)",
                "Tell \(.applicationName)'s \(\.$agent)",
                "Ask my agent in \(.applicationName)",
            ],
            shortTitle: "Ask Your Agent",
            systemImageName: "person.bubble"
        )
        AppShortcut(
            intent: NativeAgentStatusIntent(),
            phrases: ["Check \(.applicationName) status", "Ask \(.applicationName) status"],
            shortTitle: "Status",
            systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: NativeAgentDoctorIntent(),
            phrases: ["Run \(.applicationName) Doctor"],
            shortTitle: "Doctor",
            systemImageName: "stethoscope"
        )
        AppShortcut(
            intent: NativeAgentApprovalsIntent(),
            phrases: ["Review \(.applicationName) approvals"],
            shortTitle: "Approvals",
            systemImageName: "checkmark.shield"
        )
        AppShortcut(
            intent: QueryMemoryIntent(),
            phrases: [
                "Query \(.applicationName) memory",
                "Ask \(.applicationName) about memory",
            ],
            shortTitle: "Query Memory",
            systemImageName: "brain"
        )
        AppShortcut(
            intent: StoreMemoryIntent(),
            phrases: [
                "Save a memory in \(.applicationName)",
                "Tell \(.applicationName) to remember something",
            ],
            shortTitle: "Remember",
            systemImageName: "pencil.and.list.clipboard"
        )
        AppShortcut(
            intent: ListPendingMemoryProposalsIntent(),
            phrases: [
                "List pending memory proposals in \(.applicationName)",
                "Review \(.applicationName) memory proposals",
            ],
            shortTitle: "Pending Proposals",
            systemImageName: "tray.full"
        )
    }
}
