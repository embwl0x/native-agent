import Foundation
import NativeAgentShared
// Blueprint: | `KeptReadings.swift` | `KeptReadings`: what an owner worked out of its files, kept for the next life under each file's stamp; another form, or a file that does not read, is worked out again |

package struct KeptReadings: Sendable {
    private struct Saved: Codable {
        var form: String
        var readings: [String: String]
    }

    private let file: URL
    private let form: String

    package init(_ file: URL, form: String) {
        self.file = file
        self.form = form
    }

    package func read() -> [String: String] {
        guard let bytes = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: bytes),
              saved.form == form else { return [:] }
        return saved.readings
    }

    package func keep(_ readings: [String: String]) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(form: form, readings: readings)).write(to: file, options: .atomic)
        } catch {
            nativeLog("[readings] %@ was not kept for the next launch: %@", file.lastPathComponent, error.localizedDescription)
        }
    }
}
