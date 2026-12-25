import Foundation
// Blueprint: | `MacControlWays.swift` | One search from enabled controls and menu paths for exact and nearby names. Each hidden place keeps one predecessor, preferring a path entirely through openers. Only requested directions are unwound. |

struct MacControlWays: Sendable {
    typealias Place = MacKnownControl.Place

    struct Way: Sendable {
        let goal: Place
        let steps: [MacKnownControl]
        let available: Bool
    }

    let known: [MacKnownControl]
    let version: String?
    private let standing: MacKnownControl.Standing?
    private(set) var places: [Place] = []
    private var via: [Place: (control: MacKnownControl, available: Bool)] = [:]

    init(known: [MacKnownControl], visible: Set<Place>, enabled: Set<Place>, thing: MacWindowThing?) {
        self.known = known
        version = thing?.version
        standing = thing?.standing
        var hidden: [Place: MacKnownControl] = [:]
        var openers: [MacKnownControl] = []
        var others: [MacKnownControl] = []
        for control in known {
            if control.menuPath != nil || enabled.contains(control.place) {
                if control.onlyOpens(as: standing) { openers.append(control) } else { others.append(control) }
            } else if !visible.contains(control.place) {
                hidden[control.place] = control
            }
            for goal in control.appeared where !visible.contains(goal) && via[goal] == nil {
                places.append(goal)
                via[goal] = (control, false)
            }
        }
        var next = 0
        while next < openers.count + others.count {
            let opening = next < openers.count
            let step = opening ? openers[next] : others[next - openers.count]
            next += 1
            for goal in step.appeared where via[goal]?.available == false {
                via[goal] = (step, true)
                guard let onward = hidden[goal] else { continue }
                if opening && onward.onlyOpens(as: standing) { openers.append(onward) } else { others.append(onward) }
            }
        }
    }

    func way(to goal: Place) -> Way {
        var steps: [MacKnownControl] = []
        var place = goal
        while let link = via[place] {
            if !link.available { return Way(goal: goal, steps: [link.control], available: false) }
            steps.append(link.control)
            if link.control.menuPath != nil { break }
            place = link.control.place
        }
        return Way(goal: goal, steps: Array(steps.reversed()), available: true)
    }

    func doubt(on way: Way) -> MacKnownControl? {
        way.steps.first { !$0.onlyOpens(as: standing) }
    }

    func direction(_ way: Way) -> String {
        let path = way.steps.map { step in
            let name = "\"\(step.place.name)\""
            return step.onlyOpens(as: standing) ? name : name + ", " + step.nature(as: standing, in: version)
        }.joined(separator: " → ")
        let route = way.available ? "via " + path : "last seen after " + path + ", no path in view"
        return "\(way.goal.kind) \"\(way.goal.name)\" \(route)"
    }
}
