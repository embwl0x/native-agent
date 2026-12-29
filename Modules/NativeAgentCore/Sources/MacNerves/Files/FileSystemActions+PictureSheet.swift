import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+PictureSheet.swift` | The ordered set behind a sheet, its creation days, verified members and the exact drawn areas that lead back from a mark |

extension FileSystemActions {
    package struct PictureSheet: Sendable {
        package struct Member: Sendable {
            package let path: String
            package let original: Original?
            package let failure: String?
            let day: String
        }

        package struct Map: Codable, Sendable {
            struct Cell: Codable, Sendable {
                let number: Int
                let original: Original
                let area: CGRect
            }
            package let digest: String
            let cells: [Cell]

            package func selection(_ area: CGRect) -> (number: Int, original: Original, crop: CGRect)? {
                guard !area.isEmpty, Sight.whole.contains(area) else { return nil }
                let hits = cells.filter { $0.area.intersects(area) }
                guard hits.count == 1, let cell = hits.first, cell.number > 0, !cell.original.version.isEmpty,
                      Sight.whole.contains(cell.area), !cell.area.isEmpty, cell.area.contains(CGPoint(x: area.midX, y: area.midY)) else { return nil }
                let part = cell.area.intersection(area)
                let crop = CGRect(x: (part.minX - cell.area.minX) / cell.area.width, y: (part.minY - cell.area.minY) / cell.area.height,
                                  width: part.width / cell.area.width, height: part.height / cell.area.height)
                return (cell.number, cell.original, crop.intersection(Sight.whole))
            }
        }

        package let address: String
        package let members: [Member]
        let source: String
        let listing: String?
        let days: [String: Int]
        let end: Int
        package let map: Map?
        package var page: [(number: Int, original: Original)] { map?.cells.map { ($0.number, $0.original) } ?? [] }

        package func original(_ path: String) -> Original? {
            page.first { path == address + "/" + String($0.number) }?.original
        }

        static func days(of members: [Member]) -> [String: Int] {
            members.reduce(into: [:]) { $0[$1.day, default: 0] += 1 }
        }

        static func hold(_ paths: [String], resolve: @Sendable (String) async throws -> URL) async throws -> [Member] {
            let calendar = Calendar.current, now = Date()
            let today = calendar.startOfDay(for: now), yesterday = calendar.date(byAdding: .day, value: -1, to: today)
            let date = DateFormatter()
            date.calendar = calendar
            date.dateFormat = "yyyy-MM-dd"
            var held: [Member] = []
            for path in paths {
                try Task.checkCancellation()
                do {
                    let file = try await resolve(path)
                    guard VerifiedImageRead.isImagePath(file) else { throw PartCallError(code: "not_image", message: "Unsupported picture type.") }
                    guard let info = try VerifiedPath.entryMetadata(file), info.st_mode & S_IFMT == S_IFREG else {
                        throw FileReadFailure(message: "No regular picture file here.", code: "file_not_found")
                    }
                    let created = info.st_birthtimespec
                    let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(created.tv_sec)))
                    let label = created.tv_sec == 0 ? "Unknown" : day == today ? "Today" : day == yesterday ? "Yesterday" : date.string(from: day)
                    let original = Original(path: file.path, version: FileSystemActions.fileVersion(file, info))
                    held.append(Member(path: file.path, original: original, failure: nil, day: label))
                } catch is CancellationError { throw CancellationError() }
                catch { held.append(Member(path: path, original: nil, failure: error.localizedDescription, day: "Unknown")) }
            }
            return held
        }

        func describe(_ start: Int, in fields: inout [String: JSONValue]) {
            var line = ["\(page.count) shown"]
            let gaps = end - start - page.count
            if gaps > 0 { line.append("\(gaps) unreadable") }
            if end < members.count {
                let day = members[end].day
                let following = members[end...].prefix { $0.day == day }.count
                let earlier = day == "Yesterday" && members[end - 1].day == "Today"
                line.append(earlier ? "\(following) earlier in Yesterday" : "\(following) next (\(day))")
                fields["has_more"] = .bool(true)
                fields["next"] = .object(["path": .string(address + "/next")])
            } else if start == 0, listing == nil {
                for day in ["Today", "Yesterday"] {
                    if let count = days[day] { line.append("\(count) created \(day)") }
                }
            }
            line.append("\(members.count) in \(source)")
            line.append(end < members.count ? "next " + address + "/next" : address + " whole")
            if let listing { line.append(listing) }
            fields["note"] = .string(line.joined(separator: " · "))
            fields["created"] = .object(days.mapValues { .int(Int64($0)) })
        }
    }
}
