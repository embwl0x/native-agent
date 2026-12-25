import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import NativeAgentCore
import DeskCore
// Blueprint: | `InlineCards.swift` | Inline card projection from canonical state, controls and outcomes. |

public enum InlineCards {


    public static func kind(_ kind: InlineInteraction.Kind) -> InlineCardKind {
        switch kind {
        case .connector: return .needsConnector
        case .permission: return .needsPermission
        case .modelChoice: return .needsModelChoice
        case .apiKey: return .needsAPIKey
        case .capability: return .needsCapability
        case .choose, .unknown: return .choose
        }
    }

    public static func state(_ state: InlineInteraction.State) -> InlineCardState {
        switch state {
        case .pending: return .pending
        case .running: return .running
        case .settled: return .settled
        case .declined: return .declined
        case .failed: return .failed
        case .stopped: return .stopped
        case .unknown: return .unknown
        case .superseded: return .superseded
        }
    }


    public static func model(
        _ interaction: InlineInteraction,
        descriptor: InlineInteractionDescriptor,
        repeatCount: Int = 1
    ) -> InlineCardModel {
        let deadControl = !descriptor.isActionable && interaction.state.isOpen
        let continuationFailed = interaction.continuationFailure != nil
        let cardState: InlineCardState = continuationFailed ? .failed : deadControl ? .unknown : state(interaction.state)
        let standing = !continuationFailed && (interaction.state.isOpen || interaction.state.isRetryable)
        let receipt = outcome(interaction, descriptor, deadControl: deadControl, repeatCount: repeatCount)

        return InlineCardModel(
            id: interaction.id,
            kind: kind(interaction.kind),
            target: descriptor.displayName,
            title: title(interaction, descriptor),
            why: interaction.why,
            primaryLabel: primaryLabel(interaction, descriptor),
            secondaryLabel: "Not now",
            state: cardState,
            fields: continuationFailed ? [] : fields(interaction, descriptor),
            signInLabel: InlineInteractionRegistry.providerSignIn(for: descriptor.target)
                .flatMap { descriptor.control == .providerAPIKey ? "Sign in with \($0.displayShort)" : nil }
                ?? (interaction.secret?.signIn == nil ? nil : "Sign in"),
            fullSetupLabel: !continuationFailed && descriptor.control == .connectorManualToken ? "Open full setup" : nil,
            choices: interaction.pairingPhone != nil ? [] : interaction.options.map {
                InlineCardChoice(id: $0.id, title: $0.label, note: $0.detail)
            },
            takes: standing ? scope(interaction, descriptor) + steps(interaction, descriptor) : [],
            lasts: standing && descriptor.control != .chromeSetup ? lasts(interaction) : nil,
            busyNote: busyNote(interaction, descriptor.control),
            restartNote: restartNote(interaction),
            outcome: interaction.continuationFailure.map {
                let reason = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return "Failed to continue: " + (reason.isEmpty ? "no cause was recorded." : reason)
            } ?? receipt.text,
            outcomeMeta: continuationFailed
                ? [receipt.text, receipt.meta].compactMap { $0 }.joined(separator: "\n\n")
                : receipt.meta ?? (deadControl ? descriptor.unavailableReason : nil),
            canRetry: continuationFailed || (descriptor.isActionable && interaction.state.isRetryable)
        )
    }


    private static func title(_ interaction: InlineInteraction, _ descriptor: InlineInteractionDescriptor) -> String {
        guard descriptor.control == .trustPostureRequired, interaction.state.isOpen else { return interaction.title }
        let names = interaction.allTargets.map(InlineInteractionRegistry.macCapabilityDisplayName)
        return names.formatted(.list(type: .and)) + (names.count == 1 ? " needs Full Mac" : " need Full Mac")
    }

    private static func primaryLabel(
        _ interaction: InlineInteraction,
        _ descriptor: InlineInteractionDescriptor
    ) -> String {
        if interaction.kind == .modelChoice, interaction.options.isEmpty {
            return "Choose in Providers"
        }
        if descriptor.control == .trustPostureRequired {
            return "Open Trust"
        }
        switch interaction.kind {
        case .connector where interaction.pairingPhone != nil: return "Pair"
        case .apiKey where interaction.secret?.remove == true:
            return interaction.primaryActionLabel
        case .connector where descriptor.control == .chromeSetup: return interaction.primaryActionLabel
        case .connector, .apiKey:
            return "Connect \(descriptor.displayName)"
        case .permission:
            if case .running = interaction.state {
                return restartNote(interaction) != nil ? "Restart NativeAgent" : "Continue"
            }
            let names = interaction.allTargets.map(InlineInteractionRegistry.macCapabilityDisplayName)
            if names.isEmpty { return interaction.primaryActionLabel }
            return names.count == 1 ? "Allow \(names[0])" : "Allow all"
        case .capability:
            return "Turn on \(descriptor.displayName.lowercased())"
        case .modelChoice, .choose, .unknown:
            return interaction.primaryActionLabel
        }
    }

    private static func fields(_ interaction: InlineInteraction, _ descriptor: InlineInteractionDescriptor) -> [InlineCardField] {
        switch descriptor.control {
        case .keyring:
            if interaction.secret?.remove == true { return [] }
            guard interaction.secret?.signIn == nil else {
                let basic = interaction.secret?.signIn?.clientAuth == "basic"
                return [InlineCardField(label: "Client secret", placeholder: basic ? "The secret the service issued" : "Only if the service issued one",
                                        helper: "Kept in this Mac's Keychain with the sign-in. The chat and the agent never see it.",
                                        isSecret: true, isOptional: !basic)]
            }
            return [InlineCardField(label: "\(descriptor.displayName) key", placeholder: "Paste the key",
                                    helper: "Kept in this Mac's Keychain. The chat and the agent never see it.", isSecret: true)]
        case .connectorManualToken:
            return descriptor.connectorFields
        case .providerAPIKey:
            return []
        default:
            return []
        }
    }

    private static func lasts(_ interaction: InlineInteraction) -> String {
        let consequence = InlineInteraction.lowercasedLead(interaction.declineConsequence.trimmingCharacters(in: .whitespacesAndNewlines))
        return SentenceEnd.joined([interaction.persistenceNote, consequence.isEmpty ? nil : "If you say not now, " + consequence])
    }

    private static func scope(_ interaction: InlineInteraction, _ descriptor: InlineInteractionDescriptor,
                              granted: InlineInteraction.Outcome? = nil) -> [String] {
        var scope: [String] = []
        if interaction.kind == .permission {
            scope += interaction.allTargets.map { allows($0, mode: interaction.mode, granted: granted != nil) }
        }
        if let ask = interaction.secret, ask.remove != true {
            scope.append("It goes only to \(ask.line).")
            if let stops = ask.stops { scope.append("It \(granted == nil ? "stops going" : "no longer goes") to \(stops.joined(separator: ", ")).") }
            if let signIn = ask.signIn {
                let host = { (address: String?) in address.flatMap(URL.init(string:))?.host ?? "" }
                scope.append("You \(granted == nil ? "sign" : "signed") in at \(host(signIn.authorize ?? signIn.device)), "
                    + "and its token comes from \(host(signIn.token)).")
            }
        }
        if interaction.kind == .modelChoice {
            scope.append(!interaction.options.isEmpty && (granted?.scope ?? interaction.primaryScope) == .thisRequestOnly
                ? "Your pick is for this request only; nothing is saved." : "Your pick is saved for every \(descriptor.displayName) task.")
        } else if granted?.scope == .thisRequestOnly {
            scope.append("This request only.")
        }
        return scope
    }

    private static func steps(_ interaction: InlineInteraction, _ descriptor: InlineInteractionDescriptor) -> [String] {
        var steps: [String] = []
        if interaction.kind == .permission, descriptor.control == .trustPostureRequired {
            steps.append("First choose Full Mac in Trust; nothing changes until you do.")
        }
        if [.permission, .capability].contains(interaction.kind) {
            steps += SystemPermissionPreflight.cardSettingsInstructions(interaction.allTargets)
        }
        if descriptor.control == .providerAPIKey {
            steps.append("You enter the key or sign in on the Mac, in the protected entry, and this waits until the connection is checked.")
        }
        return steps
    }

    private static func allows(_ capability: String, mode: InlineInteraction.AccessMode?, granted: Bool) -> String {
        let name = InlineInteractionRegistry.macCapabilityDisplayName(capability)
        if capability.hasPrefix("applescript:"), let bundleID = AppleScriptExecution.automationTarget(capability) {
            return "\(name) lets me \(SystemPermissionSense.named(capability)?.purpose ?? "work in " + bundleID + " when you ask")."
        }
        if let category = MacControlCategory(rawValue: capability) {
            let need = switch mode {
            case .read: "; I need it for reading, and its one switch in Trust covers changing too."
            case .write: "; I need it for changing, and its one switch in Trust covers reading too."
            case .readWrite, nil: "."
            }
            return "\(name) lets me \(category.letsMe)\(need)"
        }
        if !MacIntegrationID.all.contains(capability), let gate = SystemPermissionPreflight.cardSettingsCapability(capability) {
            return "\(name) lets me \(gate.purpose)."
        }
        let read = MacIntegrationID.supportsRead(capability) && (mode?.wantsRead ?? true)
        let write = MacIntegrationID.supportsWrite(capability) && (mode?.wantsWrite ?? true)
        let on = granted ? "is on" : "would be on"
        return switch (read, write) {
        case (true, true): "\(name) \(on) for reading and changing."
        case (true, false): "\(name) \(on) for reading only."
        case (false, true): MacIntegrationID.supportsRead(capability) ? "\(name) \(on) for changing only." : "\(name) \(on)."
        case (false, false): "\(name) has no access on this build."
        }
    }

    public static let mailRoute = "I’ll turn on reading and check Apple Mail. If macOS asks, allow me to control Mail. "
        + "I’ll open Internet Accounts if Apple Mail needs setup."

    public static let chromeSteps = "I'm opening Chrome and checking my extension there. Allow Mac access if asked."

    private static func busyNote(_ interaction: InlineInteraction, _ control: InlineInteractionDescriptor.Control) -> String? {
        switch control {
        case .keyring: return Keyring.signInNote(String(interaction.target.dropFirst("secret:".count)))
        case .internetAccounts: return mailRoute
        case .chromeSetup: return chromeSteps
        case .pairDevice where interaction.pairingPhone == nil: return NAPairingConfirmation.start
        case .macPermissionGrant:
            return waitingLine(interaction) ?? "If System Settings opened, turn NativeAgent on there."
        case .capabilityFlag:
            return "If System Settings opened, turn NativeAgent on there."
        default: return nil
        }
    }

    static let restartWords = "I need one restart to use the new access. Your chat stays here."

    private static func waitingLine(_ interaction: InlineInteraction) -> String? {
        switch interaction.waitingOn {
        case nil: return nil
        case .restart: return restartWords
        case .target(let id):
            guard let gate = SystemPermissionPreflight.cardSettingsCapability(id) else { return nil }
            let path = SystemPermissionPreflight.settingsPath(gate)
            if gate == .automation { return "Allow " + InlineInteractionRegistry.macCapabilityDisplayName(id) + " in " + path + "." }
            if gate == .fullDiskAccess { return "Drag NativeAgent into the list in \(path), then turn it on." }
            return "Turn on NativeAgent in \(path)."
        }
    }

    private static func restartNote(_ interaction: InlineInteraction) -> String? {
        guard interaction.kind == .permission, interaction.state == .running, interaction.waitingOn == .restart else { return nil }
        return waitingLine(interaction)
    }

    private static func outcome(
        _ interaction: InlineInteraction,
        _ descriptor: InlineInteractionDescriptor,
        deadControl: Bool,
        repeatCount: Int = 1
    ) -> (text: String?, meta: String?) {
        func counted(_ text: String) -> String {
            repeatCount > 1 ? text + " (×\(repeatCount))" : text
        }
        if deadControl { return (counted(interaction.title), nil) }
        switch interaction.state {
        case .stopped(let reason):
            let cause = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return (counted("Stopped: " + (cause.isEmpty ? "no reason was recorded." : cause)), nil)
        case .settled(let settled):
            let summary = settled.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let granted = interaction.kind == .permission && (interaction.allTargets.count > 1 || settled.selection == nil || settled.limited == true) ? ""
                : SentenceEnd.joined(scope(interaction, descriptor, granted: settled))
            return (counted("Done: " + (summary.isEmpty ? "no change summary was recorded." : summary)), granted.isEmpty ? nil : granted)
        case .declined:
            let consequence = InlineInteraction.lowercasedLead(
                interaction.declineConsequence.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return (counted(consequence.isEmpty ? "Not now" : "Not now \u{2014} " + consequence), nil)
        case .superseded:
            return (counted("I asked this again, and the newer card took this one's place."), nil)
        case .failed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return (counted("Failed: " + (trimmed.isEmpty ? "no cause was recorded." : trimmed)), nil)
        case .unknown(let savedState):
            return (counted("Unknown: this build cannot interpret the saved state “\(savedState)”."),
                    interaction.kind == .unknown ? interaction.why : nil)
        case .pending, .running:
            return (nil, nil)
        }
    }

}
