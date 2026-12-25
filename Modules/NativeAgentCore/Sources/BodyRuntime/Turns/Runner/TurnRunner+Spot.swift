import CoreGraphics
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
// Blueprint: | `TurnRunner+Spot.swift` | The area the user holds on a picture or a movie as the model sees it: the outlined whole and its detail from the same frame; not looked at when Image understanding is off, and said so, as it is when the file can't be drawn |

extension TurnRunner {
    struct PictureSpot: Codable, Sendable {
        let path: String
        let spot: InHand.Spot

        init?(_ held: InHand?) {
            guard let path = held?.path, let spot = held?.spot else { return nil }
            self.path = path
            self.spot = spot
        }
    }

    @concurrent nonisolated static func spotBlocks(_ held: PictureSpot?, limit: PictureLimit?, allowed: Bool) async throws
        -> (blocks: [LLMContentBlock], note: String?) {
        guard let held else { return ([], nil) }
        let spot = held.spot, path = held.path
        guard allowed else {
            return ([], "The area the user points at was not looked at because Image understanding is off in Settings (settings.image_understanding).")
        }
        guard let rendition = spot.rendition else { return ([], "I couldn’t open the marked copy.") }
        guard let limit else { return ([.unseenPicture(path)], nil) }
        let file = URL(fileURLWithPath: path), type = Sight.isSeen(type: file.pathExtension) ? file.pathExtension : "png"
        do {
            let takes = MakeStudio.takes(of: file)
            let matches: Bool
            if case .reel(let stamp) = rendition { matches = try MakeStudio.reelRevision(file, takes: takes) == stamp }
            else { matches = rendition.matches(file) }
            guard matches else { return ([], "I couldn’t open the marked copy.") }
            let views = try await Sight.look(file, type: type, takes: takes, holding: spot, side: limit.side)
            guard let marked = LocalToolImage.picture(views.frame, points: 1024, within: limit, outlining: spot.area),
                  let cropped = LocalToolImage.picture(views.detail, points: .infinity, within: limit) else {
                return ([], "The area the user points at could not be drawn. files.read {path, crop} may still show it.")
            }
            return ([marked.block(name: "outlined selection"), cropped.block(name: "selection detail")],
                    "The last two pictures show the user's outlined area in context and alone.")
        } catch is CancellationError { throw CancellationError() } catch {
            return ([], "The area the user points at could not be drawn: \(error.localizedDescription)")
        }
    }
}
