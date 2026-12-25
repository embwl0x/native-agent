import CoreGraphics
import Foundation
// Blueprint: | `KGMapPlace.swift` | `KGMapPlace`: where everything stands on the knowledge map and what the user was looking at, on the map's own measure and never a window's, kept between visits and launches for the data it belongs to, with the open thing the map last went to; a thing not drawn now keeps its spot |

struct KGMapCamera: Codable, Equatable {
    var middle: CGPoint
    var zoom: CGFloat
}

@MainActor enum KGMapPlace {
    private static let root = ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"] ?? ""
    private static let spotsKey = "knowledgeMapSpots:" + root
    private static let cameraKey = "knowledgeMapCamera:" + root
    private static func read<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
    private static func write(_ value: some Encodable, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    private(set) static var spots: [String: CGPoint] = read(spotsKey) ?? [:]
    private(set) static var camera: KGMapCamera? = read(cameraKey)
    static var sought: String?

    static func keep(_ moved: [String: CGPoint]) {
        let rounded = moved.mapValues { CGPoint(x: ($0.x * 10).rounded() / 10, y: ($0.y * 10).rounded() / 10) }
            .filter { $0.value.x.isFinite && $0.value.y.isFinite && spots[$0.key] != $0.value }
        guard !rounded.isEmpty else { return }
        spots.merge(rounded) { _, now in now }
        write(spots, spotsKey)
    }

    static func keep(_ seen: KGMapCamera) {
        guard camera != seen else { return }
        camera = seen
        write(seen, cameraKey)
    }
}
