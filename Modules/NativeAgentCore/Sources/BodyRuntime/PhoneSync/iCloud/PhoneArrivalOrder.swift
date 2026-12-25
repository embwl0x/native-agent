import Foundation
// Blueprint: | `PhoneArrivalOrder.swift` | Phone messages of one conversation start in the order they were pressed; no conversation waits for another |

@MainActor
final class PhoneArrivalOrder {
    private struct Place {
        let id: String
        var reached: CheckedContinuation<Void, Never>?
    }
    private var lines: [String: [Place]] = [:]

    func join(_ id: String, in line: String) {
        guard lines[line]?.contains(where: { $0.id == id }) != true else { return }
        lines[line, default: []].append(Place(id: id))
    }

    func reach(_ id: String, in line: String) async {
        guard let places = lines[line], let index = places.firstIndex(where: { $0.id == id }), index > 0 else { return }
        await withCheckedContinuation { lines[line]?[index].reached = $0 }
    }

    func leave(_ id: String, in line: String) {
        guard let index = lines[line]?.firstIndex(where: { $0.id == id }) else { return }
        lines[line]?.remove(at: index).reached?.resume()
        guard var places = lines[line], !places.isEmpty else { lines[line] = nil; return }
        let next = places[0].reached
        places[0].reached = nil
        lines[line] = places
        next?.resume()
    }
}
