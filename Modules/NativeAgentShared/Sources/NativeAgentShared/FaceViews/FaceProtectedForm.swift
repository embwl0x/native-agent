import Foundation
import Observation
import SwiftUI
// Blueprint: | `FaceProtectedForm.swift` | Transient secret fields use named native receivers outside page edits and retained operations; a host may draw the form's actions and its close through a `FaceProtectedFormHandle` while the secret still travels only through the form, and that close waits while a write is in flight or unconfirmed |

public struct FaceProtectedSubmission {
    public let submission: FaceActSubmission
    public let secrets: [String: Data]
}

public enum FaceSecretRedaction {
    public static func text(_ value: String, secrets: [Data]) -> String {
        var result = value
        for bytes in secrets {
            let raw = String(decoding: bytes, as: UTF8.self)
            let candidates = [raw, raw.trimmingCharacters(in: .whitespacesAndNewlines), raw.filter { !$0.isWhitespace }]
            for secret in candidates where !secret.isEmpty { result = result.replacingOccurrences(of: secret, with: "[redacted]") }
            if raw.first(where: { !$0.isWhitespace }) == "{" {
                do {
                    let fields = try JSONDecoder().decode([String: String].self, from: bytes)
                    for field in ["url", "key"] {
                        if let secret = fields[field], !secret.isEmpty { result = result.replacingOccurrences(of: secret, with: "[redacted]") }
                    }
                } catch {
                    return "Protected feedback is unavailable because the credential envelope could not be decoded."
                }
            }
        }
        return TurnSecretRedactor.redactText(result)
    }
}

public enum FaceCredentialRead: Codable, Sendable {
    case provider(ProviderConnectionWrite)
    case providerRemoval(String)
    case anthropic(Data)
    case slack(ConnectorCredentialWrite)
    case grok(GrokCredentialWrite)
    case keyring(PageActRequest, secret: Data)

    public var secrets: [Data] {
        switch self {
        case .provider(let request): request.secret.map { [$0] } ?? []
        case .providerRemoval: []
        case .anthropic(let secret), .keyring(_, let secret): [secret]
        case .slack(let request): Array(request.fields.values)
        case .grok(let request): [request.secret]
        }
    }
}

extension FaceActOutcome {
    public static func protectedCommit(_ reply: FaceActReply, words: String, fields: [FaceCommittedField]) throws -> Self {
        guard case .committed(let result) = reply else {
            throw WireFailure(code: "credential_unconfirmed", message: "The credential owner did not confirm the save.",
                cause: nil, effects: .unknown)
        }
        if var issue = result.publicationFailure {
            issue.committed = fields
            throw issue
        }
        return .init(words: words, effects: result.effects, accepted: true, committed: fields)
    }
}

public enum FaceSecretReceiver: Equatable, Sendable {
    case saveProviderConnection, saveConnectorCredentials, importGrokCredentials, saveAnthropicSetupToken
    case answerCard
    case keyring(String)

    public var name: String {
        switch self {
        case .saveProviderConnection: "saveProviderConnection"
        case .saveConnectorCredentials: "saveConnectorCredentials"
        case .importGrokCredentials: "importGrokCredentials"
        case .saveAnthropicSetupToken: "saveAnthropicSetupToken"
        case .answerCard: "answerCard"
        case .keyring(let name): "keyring:" + name
        }
    }
}

@MainActor @Observable final class FaceSecretEntry {
    var values: [String: Data] = [:]
    var revisions: [String: UUID] = [:]
    var generation = UUID()
    var reads: [UUID: (FaceActSubmission) async -> FaceActOutcome] = [:]
    var mounted = true
    var lifetime = UUID()

    func binding(_ field: String) -> Binding<String> {
        Binding(get: { String(decoding: self.values[field] ?? Data(), as: UTF8.self) }, set: {
            self.values[field] = Data($0.utf8)
            self.revisions[field] = UUID()
            self.generation = UUID()
        })
    }
    func clear() { values.removeAll(); revisions.removeAll(); reads.removeAll(); generation = UUID(); lifetime = UUID() }
}

@MainActor @Observable public final class FaceProtectedFormHandle {
    public internal(set) var holdsEntry = false
    @ObservationIgnored var submit: (@MainActor (String) -> Void)?
    @ObservationIgnored var close: (@MainActor () -> Void)?

    public init() {}

    public var attached: Bool { submit != nil }
    public func run(_ action: String) { submit?(action) }
    public func requestClose() { close?() }
}

@MainActor struct FaceSecretFormContext {
    let receiver: FaceSecretReceiver
    let entry: FaceSecretEntry
    let perform: (FaceProtectedSubmission) async -> FaceActOutcome
    let validationFree: Set<String>
    var hostsActions = false

    func admits(_ block: PartFace.Block) -> Bool {
        block.protected == true && block.receiver == receiver.name && block.doors == ["mac"]
            && block.fields?.allSatisfy { $0.kind != "secret" || $0.value == nil } == true
    }

    func submit(_ block: PartFace.Block, section: String, action: PartFace.Action, session: FacePageSession) {
        let plain = block.withoutSecrets
        let values = session.formValues(plain, section: section)
        let validating = !validationFree.contains(action.id)
        var errors = validating ? plain.formIssues(values: values) : [:]
        for field in block.fields ?? [] where validating && field.kind == "secret" && field.required == true {
            if entry.values[field.id]?.isEmpty != false { errors[field.id] = field.label + " is required." }
        }
        session.editRow(block.key).formErrors = errors
        guard errors.isEmpty else { return }
        let secrets = entry.values, revisions = entry.revisions, generation = entry.generation, lifetime = entry.lifetime
        func clearCommitted(_ outcome: FaceActOutcome) {
            guard entry.mounted, entry.lifetime == lifetime else { return }
            for field in outcome.committed ?? [] where secrets[field.id] != nil && entry.revisions[field.id] == revisions[field.id] {
                entry.values[field.id] = nil
                entry.revisions[field.id] = nil
            }
        }
        let door = ClosureFaceDoor(open: { _ in }, waitingOn: "the key to be saved") { submission in
            let outcome = await perform(.init(submission: submission, secrets: secrets))
            var clean = Self.scrub(outcome, secrets: secrets)
            if clean.unresolved, entry.mounted, entry.lifetime == lifetime {
                entry.reads[submission.id] = { check in
                    let outcome = Self.scrub(await perform(.init(submission: check, secrets: secrets)), secrets: secrets)
                    clearCommitted(outcome)
                    return outcome
                }
            } else { entry.reads[submission.id] = nil }
            if receiver == .saveProviderConnection, action.id == "test",
               entry.generation != generation || session.formValues(plain, section: section) != values {
                clean.words = nil
            }
            clearCommitted(clean)
            return clean
        }
        session.submitForm(plain, section: section, action: action, door: door, validating: validating)
    }

    static func scrub(_ outcome: FaceActOutcome, secrets: [String: Data]) -> FaceActOutcome {
        func text(_ value: String) -> String {
            FaceSecretRedaction.text(value, secrets: Array(secrets.values))
        }
        func scrubValue(_ input: PartFace.Value) -> PartFace.Value {
            switch input {
            case .string(let words): .string(text(words))
            case .array(let values): .array(values.map { scrubValue($0) })
            case .object(let fields): .object(fields.mapValues { scrubValue($0) })
            case .int, .double, .bool, .null: input
            }
        }
        var result = outcome
        result.words = result.words.map(text)
        if var failure = result.failure {
            failure.message = text(failure.message)
            failure.cause = failure.cause.map(text)
            failure.fields = failure.fields?.mapValues(text)
            failure.committed = failure.committed?.map { .init(id: $0.id) }
            result.failure = failure
        }
        result.committed = result.committed?.map { field in
            secrets[field.id] == nil ? .init(id: field.id, value: field.value.map { scrubValue($0) }) : .init(id: field.id)
        }
        result.undo = nil
        return result
    }
}

private struct FaceSecretFormKey: EnvironmentKey {
    static let defaultValue: FaceSecretFormContext? = nil
}
private struct FaceProtectedPresentationKey: EnvironmentKey {
    static let defaultValue: (@MainActor (PartFace.Block) -> AnyView)? = nil
}
extension EnvironmentValues {
    public var faceProtectedEntry: (@MainActor (PartFace.Block) -> AnyView)? {
        get { self[FaceProtectedPresentationKey.self] }
        set { self[FaceProtectedPresentationKey.self] = newValue }
    }
    var faceSecretForm: FaceSecretFormContext? {
        get { self[FaceSecretFormKey.self] }
        set { self[FaceSecretFormKey.self] = newValue }
    }
}

public struct FaceProtectedForm: View {
    private let face: PartFace
    private let receiver: FaceSecretReceiver
    private let session: FacePageSession
    private let perform: (FaceProtectedSubmission) async -> FaceActOutcome
    private let validationFree: Set<String>
    private let opening: (String) -> Void
    private let closing: (() -> Void)?
    private let handle: FaceProtectedFormHandle?
    @State private var entry = FaceSecretEntry()
    @State private var discarding = false

    public init(face: PartFace, receiver: FaceSecretReceiver, session: FacePageSession,
                validationFree: Set<String> = [], close: (() -> Void)? = nil, open: @escaping (String) -> Void = { _ in },
                handle: FaceProtectedFormHandle? = nil,
                perform: @escaping (FaceProtectedSubmission) async -> FaceActOutcome) {
        self.face = face; self.receiver = receiver; self.session = session; self.validationFree = validationFree; self.perform = perform
        opening = open
        closing = close
        self.handle = handle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FaceView(face: face, door: readingDoor, session: session)
            if let closing, handle == nil {
                Button("Done") {
                    if hasSecret { discarding = true } else { closing() }
                }.disabled(pending)
            }
        }
            .environment(\.faceSecretForm, context)
            .interactiveDismissDisabled(closing != nil && (hasSecret || pending))
            .confirmationDialog("Close without saving the entry?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard entry", role: .destructive) { closing?() }.disabled(handle != nil && pending)
                Button("Keep editing", role: .cancel) {}
            }
            .onAppear { entry.mounted = true; attach() }
            .onDisappear {
                for block in face.sections.compactMap(\.block) { session.cancel(.init(section: "face:" + block.key, row: block.key, block: true)) }
                entry.mounted = false; entry.clear()
                handle?.submit = nil; handle?.close = nil; handle?.holdsEntry = false
            }
            .onChange(of: face) { attach() }
            .onChange(of: entry.values) { handle?.holdsEntry = hasSecret }
            .onChange(of: face.sections.compactMap { $0.block?.key }) { old, _ in
                for key in old { session.cancel(.init(section: "face:" + key, row: key, block: true)) }
                entry.clear()
            }
            .onChange(of: face.sections.flatMap { ($0.block?.fields ?? []).filter { $0.kind == "secret" }.map(\.id) }) { entry.clear() }
    }
    private var context: FaceSecretFormContext {
        FaceSecretFormContext(receiver: receiver, entry: entry, perform: perform, validationFree: validationFree, hostsActions: handle != nil)
    }
    private func attach() {
        guard let handle else { return }
        let context = self.context, face = self.face, session = self.session, closing = self.closing, entry = self.entry
        let discarding = $discarding
        handle.holdsEntry = hasSecret
        handle.submit = { id in
            for section in face.sections {
                guard let block = section.block, let action = block.submit?.first(where: { $0.id == id }) else { continue }
                guard FaceView.door == "mac", context.admits(block) else { return }
                context.submit(block, section: FaceView.drawnID(section, scope: "face"), action: action, session: session)
                return
            }
        }
        handle.close = {
            guard !session.operations.values.contains(where: { $0.outcome == nil || $0.checking || $0.outcome?.unresolved == true }) else { return }
            if entry.values.values.contains(where: { !$0.isEmpty }) { discarding.wrappedValue = true } else { closing?() }
        }
    }
    private var hasSecret: Bool { entry.values.values.contains { !$0.isEmpty } }
    private var pending: Bool { session.operations.values.contains { $0.outcome == nil || $0.checking } }
    private var readingDoor: ClosureFaceDoor {
        ClosureFaceDoor(open: opening, waitingOn: "the key to be saved") { submission in
            guard submission.checking, let read = entry.reads[submission.id] else {
                return .init(words: "The protected entry has closed. Reopen setup to read its saved status.", effects: .unknown)
            }
            let outcome = await read(submission)
            if !outcome.unresolved { entry.reads[submission.id] = nil }
            return outcome
        }
    }
}

extension PartFace.Block {
    var withoutSecrets: Self {
        .init(kind: kind, key: key, revision: revision, fields: fields?.filter { $0.kind != "secret" }, submit: submit, doors: doors)
    }
}
