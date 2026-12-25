import AppKit
import ApplicationServices
import Darwin
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileStanding.swift` | How a named file stands on this Mac, read once at an act: the windows that show it, found by the file itself and not its spelling, whether each holds unsaved changes, which other process has it open for writing, and after a write whether a window shows the new text, said only when what the window reads is what the file holds: any other reading is waited out, then the old text or not known. Every app that owns a window is asked at the same time, for as long as the look is worth; one that doesn't answer, or doesn't name its file, says nothing. A folder stands for the documents inside it. Plain folders, the app itself and files the agent may not read are never spoken of |

package struct FileStanding: Sendable {
    struct Window: Sendable {
        let app: String
        let pid: Int32
        let element: MacAXNativeElementIdentity
        let unsaved: Bool?
        let text: String?
    }

    private struct Open: Sendable {
        let path: String
        let window: Window
    }

    private enum Named: Sendable {
        case file(String, FileID)
        case folder(String)
    }

    private struct FileID: Hashable, Sendable {
        let device: dev_t
        let node: ino_t

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            node = info.st_ino
        }
    }

    private static let worth: TimeInterval = 0.3
    private static let settling: TimeInterval = 1
    private static let mostNodes = 200
    private static let mostCharacters = 400_000

    package let path: String
    package let revision: Int64?
    let windows: [Window]
    let writer: String?

    private var name: String { (path as NSString).abbreviatingWithTildeInPath }

    package var windowFacts: [String] {
        Dictionary(grouping: windows, by: \.app).sorted { $0.key < $1.key }.compactMap { app, shown -> String? in
            if shown.contains(where: { $0.unsaved == true }) { return "\(name) is open in \(app) with changes that aren't saved." }
            return shown.contains { $0.unsaved == nil } ? "\(name) is open in \(app); whether it is saved can't be told." : nil
        }
    }

    package var writerFact: String? { writer.map { "\($0) still has \(name) open for writing." } }

    package static func isPlainFolder(_ path: String) -> Bool {
        let facts = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return facts?.isDirectory == true && facts?.isPackage != true
    }

    @concurrent package static func look(at paths: [String], dataRoot: URL, turn: Turn?) async -> [FileStanding] {
        let named = paths.compactMap { path -> Named? in
            isPlainFolder(path) ? .folder(URL(fileURLWithPath: path).resolvingSymlinksInPath().path + "/") : FileID(path).map { .file(path, $0) }
        }
        let files = named.compactMap { thing -> String? in if case .file(let path, _) = thing { return path } else { return nil } }
        guard !named.isEmpty else { return [] }
        async let opened = shown(named)
        async let held = beside { ProcessDescriptors.writers(files).held }
        let windows = Dictionary(grouping: await opened, by: \.path), writing = await held
        var standings: [FileStanding] = []
        for path in Set(windows.keys).union(writing.keys).sorted() {
            guard await SecurityCenter.readRefusal(URL(fileURLWithPath: path), dataRoot: dataRoot, turn: turn) == nil else { continue }
            let shown = (windows[path] ?? []).map(\.window)
            let writer = writing[path].flatMap { pid in shown.contains { $0.pid == pid } ? nil : processName(pid) }
            standings.append(FileStanding(path: path, revision: DeskThing.file(URL(fileURLWithPath: path))?.revision, windows: shown, writer: writer))
        }
        return standings
    }

    package func isAbout(_ paths: Set<String>) -> Bool { paths.contains { path == $0 || path.hasPrefix($0 + "/") } }

    package func afterWrite() async -> [(words: String, shows: Bool)] {
        guard !windows.isEmpty, let now = DeskThing.file(URL(fileURLWithPath: path))?.revision, now != revision else { return [] }
        let written = Self.written(path)
        var lines: [(words: String, shows: Bool)] = []
        for window in windows {
            let unknown = "Whether \(window.app) shows the new text of \(name) can't be told."
            guard let written, let before = window.text else { lines.append((unknown, false)); continue }
            let signals = MacWaitSignals(effects: defaultMacAXEffectObserverSource(), activation: SystemMacAppActivationObserverSource(), pid: window.pid)
            defer { signals.stop() }
            var after: String?
            _ = await macSettle("file_shown", signals: signals, patience: Self.settling) {
                after = await Self.beside { Self.text(in: window.element.element, context: Self.passive(until: Date().addingTimeInterval(Self.worth))) }
                return after == written
            }
            if after == written {
                lines.append(("\(window.app) shows the new text of \(name).", true))
            } else if after == before {
                lines.append(("\(window.app) still shows the old text of \(name).", false))
            } else { lines.append((unknown, false)) }
        }
        return lines
    }

    private static func shown(_ named: [Named]) async -> [Open] {
        let pids = await beside { Set((MacOwnWindows.present() ?? [:]).values.map(\.pid)) }
        let until = Date().addingTimeInterval(worth)
        return await withTaskGroup(of: [Open].self) { group in
            for pid in pids { group.addTask { await beside { documents(of: pid, among: named, until: until) } } }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    private static func beside<Value: Sendable>(_ read: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: read()) }
        }
    }

    private static func passive(until: Date) -> MacOperationContext {
        MacOperationContext(observationMode: .passive).with(\.readDeadline, until)
    }

    private static func documents(of pid: Int32, among named: [Named], until: Date) -> [Open] {
        let context = passive(until: until)
        guard let listed = try? MacAXAttributeRead.checkedBatch(AXUIElementCreateApplication(pid), [kAXWindowsAttribute], context: context)[kAXWindowsAttribute],
              let members = listed as? [AnyObject] else { return [] }
        return members.compactMap { member -> Open? in
            guard CFGetTypeID(member) == AXUIElementGetTypeID() else { return nil }
            let window = member as! AXUIElement
            guard let document = try? MacAXWindowIdentity.file(of: window, context: context)?.path,
                  !isPlainFolder(document), let id = FileID(document),
                  let path = named.lazy.compactMap({ thing -> String? in
                      switch thing {
                      case .file(let path, let file): return file == id ? path : nil
                      case .folder(let folder): return URL(fileURLWithPath: document).resolvingSymlinksInPath().path.hasPrefix(folder) ? document : nil
                      }
                  }).first else { return nil }
            return Open(path: path, window: Window(app: processName(pid) ?? "another app", pid: pid, element: MacAXNativeElementIdentity(element: window),
                                                   unsaved: MacWindowThing.marksEdits(window, context: context), text: text(in: window, context: context)))
        }
    }

    private static func text(in window: AXUIElement, context: MacOperationContext) -> String? {
        var waiting = [window], seen = 0, widest: (count: Int, element: AXUIElement)?
        while seen < waiting.count, seen < mostNodes {
            let element = waiting[seen]
            seen += 1
            guard let values = try? MacAXAttributeRead.checkedBatch(
                element, [kAXRoleAttribute, kAXNumberOfCharactersAttribute, kAXChildrenAttribute], context: context) else { continue }
            if (try? values[kAXRoleAttribute] as? String) == kAXTextAreaRole {
                let count = (try? values[kAXNumberOfCharactersAttribute] as? Int) ?? 0
                if count >= widest?.count ?? 0 { widest = (count, element) }
            } else if let children = try? values[kAXChildrenAttribute] as? [AnyObject] {
                waiting += children.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map { $0 as! AXUIElement }
            }
        }
        guard let widest, widest.count <= mostCharacters,
              let value = try? MacAXAttributeRead.checkedBatch(widest.element, [kAXValueAttribute], context: context)[kAXValueAttribute] as? String else { return nil }
        return digest(value)
    }

    private static func written(_ path: String) -> String? {
        guard let size = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 4 * mostCharacters,
              let text = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else { return nil }
        return digest(text)
    }

    private static func digest(_ text: String) -> String {
        SHA256Hex.of(utf8: text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines))
    }

    private static func processName(_ pid: pid_t) -> String? {
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName, !name.isEmpty { return name }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = unsafe proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return (String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) as NSString).lastPathComponent
    }
}
