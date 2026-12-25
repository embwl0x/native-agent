import Foundation

// Blueprint: | `TelegramThings.swift` | `TelegramThings`: the pictures, sounds and files of one Telegram saying, each fetched and heard once, from the moment its message is claimed |

actor TelegramThings {
    struct Reading: Sendable {
        let attachment: TelegramMediaAttachment
        var unheard: String? = nil
    }

    private let read: @Sendable (TelegramSaying.Thing) async throws -> Reading
    private var readings: [String: Task<Reading, any Error>] = [:]

    init(read: @escaping @Sendable (TelegramSaying.Thing) async throws -> Reading) { self.read = read }

    func start(_ things: [TelegramSaying.Thing]) {
        for thing in things { _ = reading(thing) }
    }

    func value(_ thing: TelegramSaying.Thing) async throws -> Reading {
        let reading = self.reading(thing)
        return try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
    }

    func cancel() {
        for reading in readings.values { reading.cancel() }
    }

    private func reading(_ thing: TelegramSaying.Thing) -> Task<Reading, any Error> {
        if let reading = readings[thing.media.fileId] { return reading }
        let task = Task(priority: .userInitiated) { [read] in try await read(thing) }
        readings[thing.media.fileId] = task
        return task
    }
}
