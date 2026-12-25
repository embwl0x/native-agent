import AppKit
import BodyRuntime
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AskService.swift` | `AskService`: "Ask NativeAgent" in every app's Services menu; files go to the tray, selected words into the hand with the app and window they came from, else a selected picture to the tray, read only from what that app put on the service's own pasteboard and handed over once (`AppDelegate.handOver`) |

@MainActor
final class AskService: NSObject {
    static let shared = AskService()

    static func register() { NSApp.servicesProvider = shared }

    @objc func askNativeAgent(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let words = files.isEmpty ? board.string(forType: .string).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } : nil
        let picture = files.isEmpty && words == nil ? Self.picture(on: board) : nil
        guard !files.isEmpty || words != nil || picture != nil else {
            unsafe error.pointee = "I found no words, picture or file in what was selected."
            return
        }
        guard picture.map({ $0.byteCount <= ChatAttachmentTypeResolver.fileByteLimit }) != false else {
            unsafe error.pointee = "That picture is over 10 MB, more than I can take."
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        let source = PersonOnlyWindows.isOwnProcess(front?.processIdentifier) ? MacBodyNerve.lastWorkApp : front
        let app = source.map { (name: $0.localizedName, bundle: $0.bundleIdentifier, pid: $0.processIdentifier) }
        Task {
            let window: String? = if words != nil, let app { await MacPointerSight.window(of: app.pid, dataRoot: defaultDataRoot()) } else { nil }
            do { try await ApplicationLifetime.shared.prepare(quietly: true) } catch { return }
            var thing: InHand?
            if let words {
                thing = InHand(.words, line: words, message: "", words: words,
                               from: .init(app: app?.name ?? "another app", bundle: app?.bundle, window: window))
            }
            AppDelegate.handOver(HandOver(thing: thing, files: files, pictures: [picture].compactMap { $0 }))
        }
    }

    private static func picture(on board: NSPasteboard) -> FaceAttachment? {
        guard let type = ChatAttachmentTypeResolver.imageType(in: (board.types ?? []).map(\.rawValue)),
              let mime = ChatAttachmentTypeResolver.imageMIME(type),
              let bytes = board.data(forType: .init(type)), !bytes.isEmpty else { return nil }
        return FaceAttachment(id: UUID().uuidString, name: "Selected picture", mimeType: mime, byteCount: bytes.count, resource: nil, bytes: bytes)
    }
}
