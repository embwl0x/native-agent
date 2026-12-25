import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Photos
import MacNerves
// Blueprint: | `AppToolExecutor+Photos.swift` | `AppToolExecutor`, `runPhotosRead`; Read-only PhotoKit metadata and permission remedies |

extension AppToolExecutor {
    @MainActor
    func runPhotosRead(verb: String, input: [String: JSONValue], reach: Reach) async throws -> JSONValue {
        var bounds: [String: Date] = [:]
        for key in ["start", "end"] {
            if let value = input[key] {
                guard case .string(let text) = value,
                      let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) else {
                    return Self.failure("invalid_date", "start and end must be ISO 8601 timestamps with a timezone; start is inclusive and end exclusive.")
                }
                bounds[key] = date
            }
        }
        if let start = bounds["start"], let end = bounds["end"], start >= end {
            return Self.failure("invalid_range", "start must be earlier than end.")
        }
        let media: String
        switch input["media_type"] {
        case nil: media = "all"
        case .string("all")?: media = "all"
        case .string("image")?, .string("photo")?, .string("photos")?: media = "image"
        case .string("video")?, .string("videos")?: media = "video"
        default: return Self.failure("invalid_media_type", "media_type must be all, image (photo or photos), or video (videos).")
        }
        let asked: Int?
        switch input["limit"] {
        case nil: asked = nil
        case .int(let value)? where value >= 1 && (value <= 100 || reach.isCode): asked = Int(value)
        default: return Self.failure("invalid_limit", "limit must be an integer from 1 to 100; default 10.")
        }
        let offset = input["offset"].map { $0.integerValue.map { Int($0) } ?? -1 } ?? 0
        guard offset >= 0 else {
            return Self.failure("invalid_offset", "offset must be a whole number, 0 or more; copy next_offset.")
        }
        let limit = reach.rows(asked, usual: 10, most: 100)
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else {
            return Self.failure("photos_access_off", """
                Photos access is off. Allow Photos on NativeAgent's permission card. If access is restricted by device management, the administrator must \
                allow it.
                """,
                extra: ["remedy": SystemPermissionPreflight.remedy("photos") ?? .null])
        }
        let limited = authorization == .limited
        let dates = bounds
        return try await Task.detached {
            let options = PHFetchOptions()
            var predicates: [NSPredicate] = []
            if let start = dates["start"] { predicates.append(NSPredicate(format: "creationDate >= %@", start as NSDate)) }
            if let end = dates["end"] { predicates.append(NSPredicate(format: "creationDate < %@", end as NSDate)) }
            if media != "all" {
                predicates.append(NSPredicate(format: "mediaType == %d", (media == "image" ? PHAssetMediaType.image : .video).rawValue))
            }
            if !predicates.isEmpty { options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates) }
            if verb == "recent" {
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            }
            let assets = PHAsset.fetchAssets(with: options)
            var result = PhotosAnswer(count: assets.count, limitedAccess: limited,
                coverage: limited ? "Only assets shared with NativeAgent; counts are not whole-library totals."
                    : "Accessible Photos library assets; dates are creation dates.")
            if verb == "recent" {
                result.total = assets.count
                let first = min(offset, assets.count)
                var spent = 0
                let shown = try reach.told(first..<min(first + limit, assets.count), spent: &spent) { index -> PhotoEntry in
                    let asset = assets.object(at: index)
                    let kind = switch asset.mediaType { case .image: "image"; case .video: "video"; case .audio: "audio"; default: "unknown" }
                    return PhotoEntry(id: asset.localIdentifier, date: asset.creationDate.map { NativeTimestampFormat.plainZulu($0) },
                        mediaType: kind, width: asset.pixelWidth, height: asset.pixelHeight, favorite: asset.isFavorite,
                        location: asset.location.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) })
                }
                let next = first + shown.count
                result.count = shown.count
                result.photos = shown
                result.hasMore = next < assets.count
                if next < assets.count { result.nextOffset = next }
            }
            return try result.answer(status: "ok")
        }.value
    }
}
