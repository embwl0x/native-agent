import Foundation
// Blueprint: | `PictureLimit.swift` | `PictureLimit`: the largest picture a model takes in without shrinking it first, by its longest side and its patches (Claude before 4.7 and GPT before 5.5 take smaller ones), the size a picture is drawn to fit it and the tokens that size costs; none is sent larger, so a point the model names is a point in the picture it was sent |

public struct PictureLimit: Sendable, Equatable {
    public let side: Int
    let patch: Int
    public let patches: Int

    public init(model: String? = nil) {
        let words = (model ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
        let numbers = words.compactMap { Int($0) }.filter { $0 < 100 } + [0, 0]
        let version = (numbers[0], numbers[1])
        let small = words.contains("claude") && version < (4, 7), middle = words.contains("gpt") && version < (5, 5)
        side = small ? 1568 : middle ? 2048 : 2576
        patch = middle ? 32 : 28
        patches = small ? 1568 : middle ? 2500 : 4784
    }

    public func tokens(width: Int, height: Int) -> Int {
        let size = fitted(width: width, height: height)
        return ((size.width + patch - 1) / patch) * ((size.height + patch - 1) / patch)
    }

    public func fitted(width: Int, height: Int, side wanted: Double = .infinity) -> (width: Int, height: Int) {
        var scale = min(1, min(Double(side), wanted) / Double(max(width, height, 1)))
        while true {
            let size = (width: max(1, Int((Double(width) * scale).rounded())), height: max(1, Int((Double(height) * scale).rounded())))
            if ((size.width + patch - 1) / patch) * ((size.height + patch - 1) / patch) <= patches { return size }
            scale *= 0.995
        }
    }
}
