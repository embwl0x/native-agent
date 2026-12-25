import Foundation
import NativeAgentShared
// Blueprint: | `PictureCost.swift` | `LLMMessage.pictureTokens`: what a request's pictures cost the model it goes to, each by its own size in that model's patches; one whose size cannot be read costs the most a picture can; `Turn.pictureLimit`: the largest picture this turn's model takes in whole |

extension Turn {
    public var pictureLimit: PictureLimit { PictureLimit(model: admission?.model) }
}

extension LLMMessage {
    public static func pictureTokens(_ messages: [LLMMessage], model: String?) -> Int {
        let limit = PictureLimit(model: model)
        return messages.reduce(0) { total, message in
            message.content.reduce(total) { total, block in
                guard case .image(_, let base64, _, _) = block else { return total }
                return total + (PictureSize.read(base64).map { limit.tokens(width: $0.width, height: $0.height) } ?? limit.patches)
            }
        }
    }
}

private enum PictureSize {
    static func read(_ base64: String) -> (width: Int, height: Int)? {
        let characters = base64.utf8
        var length = 4_096
        while true {
            guard let head = Data(base64Encoded: Data(characters.prefix(length))) else { return nil }
            switch reading([UInt8](head)) {
            case .size(let width, let height)?:
                return width > 0 && height > 0 ? (width, height) : nil
            case .further? where length < characters.count: length *= 16
            default: return nil
            }
        }
    }

    private enum Reading {
        case size(Int, Int)
        case further
    }

    private static func reading(_ bytes: [UInt8]) -> Reading? {
        func number(_ at: Int, _ count: Int) -> Int { bytes[at..<(at + count)].reduce(0) { $0 * 256 + Int($1) } }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return bytes.count >= 24 ? .size(number(16, 4), number(20, 4)) : nil
        }
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var at = 2
        while at + 9 <= bytes.count {
            guard bytes[at] == 0xFF else { return nil }
            let marker = bytes[at + 1]
            if marker == 0xFF { at += 1; continue }
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                return .size(number(at + 7, 2), number(at + 5, 2))
            }
            at += 2 + number(at + 2, 2)
        }
        return .further
    }
}
