import Observation
import SwiftUI
// Blueprint: | `FaceChartLinks.swift` | `FaceChartLinks`: one face's shared inspection cursor, held by the face and handed to its charts: the one x pointed at under each link name (a number on a numeric axis, resolved once by the chart pointed at to the nearest x it holds; a label on a labelled one), so every chart in that face naming the same link draws its rule and reading at that x while the pointer is on any of them, and none once it leaves; a chart with no link, or drawn where no face holds one, keeps its own |

@MainActor @Observable final class FaceChartLinks {
    var numbers: [String: Double] = [:]
    var labels: [String: String] = [:]

    func number(_ link: String) -> Binding<Double?> {
        Binding(get: { self.numbers[link] }, set: { self.numbers[link] = $0 })
    }

    func label(_ link: String) -> Binding<String?> {
        Binding(get: { self.labels[link] }, set: { self.labels[link] = $0 })
    }
}
