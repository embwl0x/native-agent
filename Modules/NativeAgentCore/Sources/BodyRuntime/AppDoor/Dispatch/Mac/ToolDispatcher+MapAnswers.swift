import MapKit
import PersistenceCore
// Blueprint: | `ToolDispatcher+MapAnswers.swift` | A place in Maps, the places near one and a route between two, as the maps actions answer them |

struct MapPlace: Codable, Sendable {
    let name: String?
    let address: String?
    let latitude: Double
    let longitude: Double
    let timeZone: String?
    var phone: String?
    var url: String?
    var category: String?
    var distance: Double?

    @MainActor
    init(_ item: MKMapItem, distance: Double? = nil) {
        name = item.name
        address = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true)
        latitude = item.location.coordinate.latitude
        longitude = item.location.coordinate.longitude
        timeZone = item.timeZone?.identifier
        guard let distance else { return }
        self.distance = distance
        phone = item.phoneNumber
        url = item.url?.absoluteString
        category = item.pointOfInterestCategory?.rawValue
    }
}

struct MapPlaces: DoorAnswer {
    struct Split: Codable, Sendable {
        let originalQuery: String
        let query: String
        let near: String
        let separator: String
        let note: String
    }

    let places: [MapPlace]
    let near: MapPlace
    let distanceUnit: String
    let distanceBasis: String
    let radiusMiles: Double
    let querySplit: Split?
    let message: String
}

struct MapRoute: DoorAnswer {
    struct Step: Codable, Sendable {
        let index: Int
        let instruction: String
        let distanceMeters: Double
    }

    struct Point: Codable, Sendable {
        let fraction: Double
        let latitude: Double
        let longitude: Double
        let place: MapPlace
        let basis: String
    }

    let routeName: String
    let distanceMeters: Double
    let expectedTravelTimeSeconds: Double
    let transport: String
    let origin: MapPlace
    let destination: MapPlace
    let steps: [Step]
    let traffic: String
    let travelTimeBasis: String
    let stepDistanceBasis: String
    var point: Point?
}
