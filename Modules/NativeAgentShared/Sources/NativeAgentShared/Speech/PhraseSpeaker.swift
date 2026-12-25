import Foundation
// Blueprint: | `PhraseSpeaker.swift` | What says one phrase at a time for `TalkPlayback`, silent at once when told, and what it reports of the phrase it is saying |

public enum PhraseSound: Sendable {
    case began, ended, silenced
    case pulse(Float)
    case failed(any Error)
}

@MainActor
public protocol PhraseSpeaker: AnyObject {
    var onSound: (PhraseSound) -> Void { get set }
    func speak(_ phrase: String)
    func expect(_ phrases: [String])
    func silence()
}
