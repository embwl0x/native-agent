import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileSystemActions+LineSearch.swift` | Lines, PDF pages and Word paragraphs holding every word asked, the first omitted position, and the nearest by meaning when no line does |

extension FileSystemActions {
    package typealias HeldLines = (MeaningSearch.Reading<FileReading.Line>) -> Void

    struct LineSearch {
        let limit: Int
        let room: Int
        private(set) var reading: MeaningSearch.Reading<FileReading.Line>
        private(set) var records: [FileReading.Line] = []
        private(set) var resume: (record: FileReading.Line, byte: Int)?
        private(set) var matches = 0
        private var used = 0

        init(_ query: String, limit: Int, room: Int) {
            self.limit = limit
            self.room = room
            reading = .init([query])
        }

        mutating func read(_ record: FileReading.Line, byte: Int = 0) throws {
            guard !reading.answers(record.text, at: record).isEmpty else { return }
            matches += 1
            guard resume == nil else { return }
            let size = excerptRecordSize(record.text)
            if records.count >= limit || used + size > room {
                guard !records.isEmpty else {
                    throw FileReadFailure(message: "Matching line \(record.line) exceeds one search page. Read the source directly.",
                                          code: "excerpt_too_large")
                }
                resume = (record, byte)
            } else {
                records.append(record)
                used += size
            }
        }

        func suggest(in answer: inout FileReading, _ prepare: MeaningSearch.Prepare?, held: HeldLines?) async throws {
            guard matches == 0 else { return }
            if let held { return held(reading) }
            let found = try await FileSystemActions.nearest(reading, prepare, room: room) { $0.text }
            answer.nearest = found.places.isEmpty ? nil : found.places
            answer.note = found.note
        }
    }

    static func nearest<Place: Sendable>(_ reading: MeaningSearch.Reading<Place>, _ prepare: MeaningSearch.Prepare?,
        room: Int, text: (Place) -> String) async throws -> (places: [Place], note: String) {
        let missing = "No line in the text searched holds all those words."
        guard let prepare else { return ([], missing) }
        do {
            var used = 0
            let places = (try await reading.closest(prepare).first ?? []).filter { place in
                let size = excerptRecordSize(text(place))
                guard used + size <= room else { return false }
                used += size
                return true
            }
            return (places, places.isEmpty ? missing : missing + " nearest holds the closest by meaning, best first.")
        } catch is CancellationError { throw CancellationError() }
        catch { return ([], missing + " I couldn't compare by meaning: " + error.localizedDescription) }
    }
}
