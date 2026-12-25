import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MacNerves
// Blueprint: | `ToolDispatcher+MadePictures.swift` | What an image run made goes on the Make shelf through `make-generated`, a stopped or partly failed run's too, each picture with what it was made from; the answer says of each one asked for, when none was made too, whether it is on the shelf, kept only as its file, or not made |

extension ToolDispatcher {
    func dispatchImageGenerate(turn: Turn, invocation: ChatToolInvocation, input: ImageGenerateArgs, makeReference: String?, surface: String) async throws -> JSONValue {
        let (generated, sources) = await impl_image_generate(turn: turn, invocation: invocation, input: input, surface: surface)
        guard case .object(let generation) = generated, let images = generation["images"]?.arrayValue else {
            return ToolResult(generated).payload
        }
        return try await settle { [self] in
            try await keepMadePictures(generation, images: images, sources: sources, turn: turn, invocation: invocation,
                                       input: input, makeReference: makeReference, surface: surface)
        }
    }

    private func keepMadePictures(_ generation: [String: JSONValue], images: [JSONValue], sources: [MakeStudio.Making.Source], turn: Turn,
                                  invocation: ChatToolInvocation, input: ImageGenerateArgs, makeReference: String?, surface: String) async throws -> JSONValue {
        let studio = MakeStudio(dataRoot: dataRoot)
        let making = Self.making(images: images, input: input, sources: sources)
        let round = input.action == "edit" && sources.count == 1 ? sources[0].ref.flatMap { try? studio.readMeta($0) }?.ref : nil
        let kept = await Parts(root: dataRoot).call(id: "make-generated", input: .object([
                "generated": .object(generation), "prompt": .string(input.prompt),
                "ref": (makeReference ?? round).map(JSONValue.string) ?? .null]),
                within: .init(actions: ["make.add"], capabilities: []),
                invocation: invocation.with(\.waitDeadline, nil)
                    .partInvocation(turn: turn.with(\.makeRegistration, .init(generated: making)), surface: surface),
                as: JSONValue.self)
        switch kept {
        case .success(let result): return try PicturesMade.answer(result.objectValue ?? generation)
        case .failure(let error):
            guard !images.isEmpty else { return try PicturesMade.answer(generation) }
            var response = generation
            response["status"] = .string("partial")
            response["reason"] = .string("make_registration_failed")
            response["detail"] = .string(error.message)
            response["message"] = .string("The pictures were made and are in the files images[].path names. I can't confirm they are in Make: " + error.message)
            response["effects"] = .string("unknown")
            return try PicturesMade.answer(response)
        }
    }

    private static func making(images: [JSONValue], input: ImageGenerateArgs, sources: [MakeStudio.Making.Source]) -> [String: MakeStudio.Making] {
        let asked = MakeStudio.Making.Settings(size: input.size, quality: input.quality, format: input.outputFormat,
                                               background: input.background, action: input.action)
        var found: [String: MakeStudio.Making] = [:]
        for case .object(let image) in images {
            guard let path = image["path"]?.stringValue else { continue }
            let size: String? = if let width = image["actualWidth"]?.exactIntegerValue, let height = image["actualHeight"]?.exactIntegerValue {
                "\(width)x\(height)"
            } else { nil }
            found[URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path] = MakeStudio.Making(
                sources: sources.isEmpty ? nil : sources, asked: asked == .init() ? nil : asked,
                came: .init(size: size, format: image["actualFormat"]?.stringValue, unmet: PicturesMade.unmet(in: [image])))
        }
        return found
    }
}
