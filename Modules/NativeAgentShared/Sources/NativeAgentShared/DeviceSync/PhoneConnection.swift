import Foundation

// Blueprint: | `PhoneConnection.swift` | `NAPhoneConnection`: pairing steps shared by the phone and Mac, transport and exchange assessment; `NAPhoneStanding`: connected and can-approve |

public enum NAPairingConfirmation {
    public static let messageKind = "pairing_confirmed"
    public static let deviceField = "deviceId"
    public static let acceptanceField = "acceptance"
    public static let acknowledgement = "pairingConfirmed"

    public static func code(for deviceID: String) -> String {
        "\(deviceID.prefix(4)) \(deviceID.dropFirst(4).prefix(4))"
    }

    public static let status = "pairingStatus"
    public static let purpose = "Pair this \(PhoneDevice.name) to answer requests"
    public static let start = "Open Pair with Mac on your iPhone or iPad using the same Apple Account. Tap Connect if it isn’t already asking."
    public static let noAnswer = "If there’s no reply, keep both devices online and choose NativeAgent → \(SoftwareUpdateSettingsFace.checkTitle) on your Mac."
    public static let setup = start + " " + noAnswer
    public static let compare = "Choose Pair only if both codes match."
    public static let pending = "Open Connectors → iPhone on your Mac. " + compare
}

public struct NAPhoneConnection: Equatable, Sendable, Codable {
    public enum State: String, Sendable, Codable {
        case holds
        case waiting
        case broken
    }

    public enum Owner: String, Sendable, Codable {
        case nobody
        case personOnMac
        case personOnPhone
        case iCloudAccount
        case network
        case builder
    }

    public struct Fact: Equatable, Sendable, Codable {
        public var state: State
        public var line: String
        public var owner: Owner
        public var lever: String?

        public init(_ state: State, _ line: String, owner: Owner = .nobody, lever: String? = nil) {
            self.state = state
            self.line = line
            self.owner = owner
            self.lever = lever
        }
    }

    public var pairing: Fact
    public var transport: Fact
    public var exchange: Fact

    public init(pairing: Fact, transport: Fact, exchange: Fact) {
        self.pairing = pairing
        self.transport = transport
        self.exchange = exchange
    }

    public var facts: [(label: String, fact: Fact)] {
        [("Pairing", pairing), ("iCloud", transport), ("Last exchange", exchange)]
    }

    public var headline: Fact {
        [transport, pairing, exchange].first { $0.state == .broken }
            ?? [pairing, transport, exchange].first { $0.state == .waiting }
            ?? exchange
    }

    public var holds: Bool { headline.state == .holds }
}

public struct NAPhoneStanding: Equatable, Sendable, Codable {
    public var connected: Bool?
    public var waiting: Int
    public var approvers: Int
    public var confirming: Int
    public var pairedElsewhere: Bool?

    public init(connected: Bool?, waiting: Int, approvers: Int, confirming: Int = 0) {
        self.connected = connected
        self.waiting = waiting
        self.approvers = approvers
        self.confirming = confirming
    }

    private enum CodingKeys: String, CodingKey { case connected, waiting, approvers, confirming, pairedElsewhere }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        connected = try values.decodeIfPresent(Bool.self, forKey: .connected)
        waiting = try values.decode(Int.self, forKey: .waiting)
        approvers = try values.decode(Int.self, forKey: .approvers)
        pairedElsewhere = try values.decodeIfPresent(Bool.self, forKey: .pairedElsewhere)
        confirming = try values.decodeIfPresent(Int.self, forKey: .confirming) ?? 0
    }

    public static let elsewhere = "Your iPhone connection is on another Mac or an earlier installation."

    public var canApprove: Bool { pairedElsewhere != true && approvers > 0 }

    public var waitingLine: String? {
        waiting == 0 ? nil : waiting == 1 ? "An iPhone is waiting for you to choose Pair." : "\(waiting) iPhones are waiting for you to choose Pair."
    }

    public var confirmingLine: String? {
        confirming == 0 ? nil : confirming == 1 ? "An iPhone is paired on this Mac; waiting for the iPhone to confirm."
            : "\(confirming) iPhones are paired on this Mac; waiting for them to confirm."
    }

    public var line: String {
        if pairedElsewhere == true { return Self.elsewhere }
        let pending = [confirmingLine, waitingLine].compactMap { $0 }
        if approvers > 0 {
            let paired = approvers == 1 ? "Your iPhone is paired: it can chat and approve actions."
                : "\(approvers) iPhones are paired: they can chat and approve actions."
            return ([paired] + pending).joined(separator: " ")
        }
        if !pending.isEmpty { return pending.joined(separator: " ") }
        switch connected {
        case true?: return "Your iPhone chats here through this Apple Account, but it isn't paired, so it can't approve actions."
        case false?: return "No iPhone is paired with this Mac."
        case nil: return "No iPhone is paired with this Mac; whether one chats here is not known."
        }
    }
}
