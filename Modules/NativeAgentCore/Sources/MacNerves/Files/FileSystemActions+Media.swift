import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+Media.swift` | One admitted recording, its size, frames, words and sound, or a close look and levels on the requested stretch |

extension FileSystemActions {
    static func media(_ file: Admitted, look: Look?, sink: LocalToolImage.Sink?) async throws -> [String: JSONValue] {
        let url = file.url
        let changed = FileReadFailure(message: "The file changed while I read it. Read it again.", code: "file_changed")
        guard file.stands else { throw changed }
        async let hearing = SoundHearing.hear(url, look: look)
        let movie: MovieSight?
        var pictureError: String?
        do { movie = try await MovieSight(url) }
        catch is CancellationError { throw CancellationError() }
        catch {
            movie = nil
            pictureError = error.localizedDescription
        }
        let (heard, wave) = try await hearing
        try Task.checkCancellation()
        guard file.stands else { throw changed }
        guard movie != nil || wave != nil || heard["content"] != nil || heard["sound"]?.objectValue?["hears"] != nil else {
            let issues = [pictureError, heard["sound"]?.stringValue, heard["speech"]?.stringValue]
            throw FileReadFailure(message: issues.compactMap { $0 }.joined(separator: " "), code: "read_failed")
        }

        var fields = heard
        fields["kind"] = .string(movie == nil ? "sound" : "movie")
        fields["seconds"] = (movie?.shape.seconds ?? wave?.fileSeconds).map(JSONValue.double)
        if let movie {
            fields["whole_width"] = .double(movie.shape.width.rounded())
            fields["whole_height"] = .double(movie.shape.height.rounded())
            fields["nominal_fps"] = movie.nominalFPS.map { .double(($0 * 1000).rounded() / 1000) }
        }
        if let pictureError {
            fields["look_error"] = .string("undrawn")
            fields["look"] = .string(pictureError)
        } else if movie != nil || look != nil {
            if let sink {
                let shown = try await seen(url, look, sink: sink) { at, area, side in
                    let sight: Sight
                    if let movie { sight = try await movie.look(at: at, area: area, side: side, interval: look?.interval) }
                    else if let wave { sight = try await wave.look(area: area, side: side) }
                    else { throw Sight.undrawn }
                    guard file.stands else { throw PartCallError(code: changed.code, message: changed.message) }
                    return sight
                }
                guard file.stands, shown["look_error"] != .string(changed.code) else { throw changed }
                fields.merge(shown) { original, _ in original }
            } else if look != nil && wave == nil {
                throw FileReadFailure(message: "I couldn't show this frame or measure sound there.", code: "read_failed")
            } else {
                fields["image_pixels"] = .bool(false)
            }
        }

        if look != nil { fields["read_mode"] = .string("look") }
        else if fields["content"] != nil { fields["read_mode"] = .string("speech") }
        else { fields["read_mode"] = .string(fields["sound"]?.objectValue == nil ? "movie" : "sound") }
        return fields
    }
}
