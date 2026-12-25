// Blueprint: | `ReceiptAct.swift` | `ReceiptAct`: one numbered operation of a batch or script, as its saved row's evidence keeps it when the whole receipt was too long to keep: the action, how it ended, whether it changed anything, the ids it returned and the receipt its undo goes by |

public struct ReceiptAct: Decodable, Hashable, Sendable {
    public let n: Int?
    public let did: String?
    public let came: String?
    public let execution: String?
    public let readOnly: Bool?
    public let call: String
    public let status: String?
    public let effects: String?
    public let changed: Bool?
    public let reason: String?
    public let ids: [String: String]
    public let receipt: String?

    public struct SendFacts: Decodable, Hashable, Sendable {
        public let id: String
        public let standing: String
    }
    public let messageFacts: SendFacts?

    private enum CodingKeys: String, CodingKey {
        case readOnly = "read_only"
        case n, did, came, execution, call, status, effects, changed, reason, ids, undo
        case messageFacts = "message_facts"
    }

    private struct Undo: Decodable {
        struct Args: Decodable { let receipt: String? }
        let args: Args?
    }

    private struct ID: Decodable {
        let text: String
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let text = try? value.decode(String.self) { self.text = text } else { text = String(try value.decode(Int64.self)) }
        }
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        messageFacts = try? fields.decode(SendFacts.self, forKey: .messageFacts)
        n = try? fields.decode(Int.self, forKey: .n)
        did = try? fields.decode(String.self, forKey: .did)
        came = try? fields.decode(String.self, forKey: .came)
        execution = try? fields.decode(String.self, forKey: .execution)
        readOnly = try? fields.decode(Bool.self, forKey: .readOnly)
        call = (try? fields.decode(String.self, forKey: .call)) ?? "call"
        status = try? fields.decode(String.self, forKey: .status)
        effects = try? fields.decode(String.self, forKey: .effects)
        changed = try? fields.decode(Bool.self, forKey: .changed)
        reason = try? fields.decode(String.self, forKey: .reason)
        ids = (try? fields.decode([String: ID].self, forKey: .ids))?.mapValues(\.text) ?? [:]
        receipt = (try? fields.decode(Undo.self, forKey: .undo))?.args?.receipt
    }
}
