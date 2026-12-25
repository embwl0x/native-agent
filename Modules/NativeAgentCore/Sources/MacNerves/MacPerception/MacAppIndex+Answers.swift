import AppKit
import UniformTypeIdentifiers
import NativeAgentShared
import PersistenceCore
import Foundation
// Blueprint: | `MacAppIndex+Answers.swift` | `InstalledApps`: installed apps and current link and file handlers, two apps of one name told apart; `AppAnatomy`: what one app declares about itself |

package struct InstalledApp: DoorAnswer {
    package var name: String
    package var shownName: String?
    package let bundleId: String?
    package let version: String
    package let path: String
    package let scriptable: Bool?
    package let agentDoor: String?
    package let platform: String
    package let kind: String
    package var nameCollision: Bool?
    package var bundleIdShared: Bool?
    package let classificationFailures: [String]?

    package init(_ app: MacAppIndex.App) {
        name = app.name
        bundleId = app.bundleID
        version = app.version
        path = app.url.path
        scriptable = app.scriptable
        agentDoor = app.agentDoor
        platform = app.platform
        kind = app.kind
        classificationFailures = app.classificationFailures.isEmpty ? nil : app.classificationFailures
    }
}

package struct InstalledApps: DoorAnswer {
    package let defaults: [String: String]?
    package let apps: [InstalledApp]
    package let count: Int
    package let otherCopiesAndIos: Int
    package let note: String
    package let classificationUnavailable: [InstalledApp]?
    package let directoryGaps: [String]?
    package var isComplete: Bool { classificationUnavailable == nil && directoryGaps == nil }

    @MainActor package init(_ inventory: MacAppIndex.Inventory, named name: String, all: Bool) {
        var handlers: [String: String] = [:]
        let workspace = NSWorkspace.shared
        for scheme in ["mailto", "webcal"] {
            if let url = URL(string: scheme + ":"), let app = workspace.urlForApplication(toOpen: url) {
                handlers[scheme] = app.deletingPathExtension().lastPathComponent
            }
        }
        for suffix in ["ics", "vcf", "docx", "xlsx", "pptx"] {
            if let type = UTType(filenameExtension: suffix), let app = workspace.urlForApplication(toOpen: type) {
                handlers[suffix] = app.deletingPathExtension().lastPathComponent
            }
        }
        defaults = handlers.isEmpty ? nil : handlers
        let every = inventory.apps.filter { name.isEmpty || $0.name.localizedCaseInsensitiveContains(name) }
        let listed = all ? every : MacAppIndex.installed(every)
        let twice = MacAppIndex.collisions(listed)
        var fileNames: [String: Int] = [:], ids: [String: Int] = [:]
        for app in listed {
            ids[app.bundleID ?? "", default: 0] += 1
            guard twice.contains(app.name.lowercased()) else { continue }
            fileNames[app.url.deletingPathExtension().lastPathComponent.lowercased(), default: 0] += 1
        }
        apps = listed.map { app in
            var row = InstalledApp(app)
            if ids[app.bundleID ?? "", default: 0] > 1 { row.bundleIdShared = true }
            guard twice.contains(app.name.lowercased()) else { return row }
            let file = app.url.deletingPathExtension().lastPathComponent
            let folder = UserDisplayFormatters.tildifyPath(app.url.deletingLastPathComponent().standardizedFileURL.path)
            row.shownName = row.name
            row.name = fileNames[file.lowercased(), default: 0] > 1 ? "\(file) (\(folder))" : file
            row.nameCollision = true
            return row
        }
        count = listed.count
        otherCopiesAndIos = every.filter { $0.kind == "copy" || $0.platform == "ios" }.count
        let unclassified = every.filter { !$0.classificationFailures.isEmpty }
        classificationUnavailable = unclassified.isEmpty ? nil : unclassified.map { InstalledApp($0) }
        directoryGaps = inventory.directoryGaps.isEmpty ? nil : inventory.directoryGaps
        note = "Spotlight list. " + (all ? "Includes copies and iOS." : "Unclassified separate. all:true adds copies and iOS.")
            + " Defaults open links or files. Verify the account in the app or site with mac.look."
    }
}

package struct AppAnatomy: DoorAnswer {
    let bundle: JSONValue?
    let documentTypes: JSONValue?
    let urlSchemes: JSONValue?
    let scripting: JSONValue?
    let appIntents: JSONValue?
    let controls: JSONValue?
    let permissions: JSONValue?
    let truncated: Bool
    let truncationReason: String?
}
