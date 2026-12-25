// Blueprint: | `JobPermissionRequest.swift` | Job request identity, words and which of them the other side wrote, who can answer it, how, the card it stands on, and the run that carries on from its answer. |

public struct JobPermissionRequest: Codable, Sendable, Equatable {
    public enum Asks: String, Codable, Sendable { case agent, user, elsewhere }
    public var id: String
    public var title: String
    public var subject: String?
    public var asks: Asks?
    public var how: String?
    public var card: String?
    var resumes: String?
    var theirs: [AgentJob.Words]?
    init(id: String, title: String, subject: String? = nil, asks: Asks? = nil, how: String? = nil, card: String? = nil, resumes: String? = nil,
         theirs: [AgentJob.Words]) {
        self.id = id; self.title = title; self.subject = subject; self.asks = asks; self.how = how; self.card = card
        self.resumes = resumes; self.theirs = theirs
    }
}
