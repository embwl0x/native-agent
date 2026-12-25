#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import WebKit
// Blueprint: | `PageSight.swift` | `PageSight`: a page drawn with nobody looking, by the shelf's own rule (no scripts, no network), in a window that is never shown, one page at a time: its screens one below the other, a part of one drawn at its own full size, and the whole printed to a PDF |

struct PageSight: Paged {
    static let screen = CGSize(width: 1024, height: 768)
    private static let longest = 400

    let shape = ThingShape(.page, PageSight.screen)!
    let unit = "screen"
    let count: Int
    private let page: DrawnPage

    static func open(_ file: URL, folder: URL) async throws -> PageSight {
        let page = await DrawnPage()
        let tall = try await page.load(file, folder: folder)
        return PageSight(count: min(longest, max(1, Int(((tall - 8) / Double(screen.height)).rounded(.up)))), page: page)
    }

    private init(count: Int, page: DrawnPage) { (self.count, self.page) = (count, page) }

    @concurrent func pictures(at moments: [Double], area: CGRect, side: Int) async throws -> [CGImage] {
        var pictures: [CGImage] = []
        for at in moments { pictures.append(try await page.picture(screen: Int(at) - 1, area: area, side: side)) }
        return pictures
    }

    @MainActor private static var last: Task<Void, Never>?

    @MainActor static func alone<Seen: Sendable>(_ work: @escaping @Sendable () async throws -> Seen) async throws -> Seen {
        let before = last
        let drawing = Task { () async throws -> Seen in
            await before?.value
            try Task.checkCancellation()
            return try await work()
        }
        last = Task { _ = try? await drawing.value }
        return try await withTaskCancellationHandler { try await drawing.value } onCancel: { drawing.cancel() }
    }
}

@MainActor
final class DrawnPage: NSObject, WKNavigationDelegate {
    private let web = OfflinePage.view(CGRect(origin: .zero, size: PageSight.screen))
    private let room = NSWindow(contentRect: CGRect(origin: .zero, size: PageSight.screen), styleMask: [.borderless], backing: .buffered, defer: true)
    private var folder: URL?
    private var loading: CheckedContinuation<Void, any Error>?
    private var printing: CheckedContinuation<Bool, Never>?

    override init() {
        super.init()
        room.isReleasedWhenClosed = false
        room.contentView = web
        web.navigationDelegate = self
    }

    isolated deinit {
        web.stopLoading()
        web.navigationDelegate = nil
        room.contentView = nil
        room.close()
    }

    func load(_ file: URL, folder: URL) async throws -> Double {
        self.folder = folder
        try await withTaskCancellationHandler {
            try await OfflinePage.show(file, folder: folder, in: web)
            try await withCheckedThrowingContinuation { loading = $0 }
        } onCancel: { Task { @MainActor in self.settle(.failure(CancellationError())) } }
        try Task.checkCancellation()
        let tall = try await web.callAsyncJavaScript("""
            await document.fonts.ready;
            return Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        return (tall as? NSNumber)?.doubleValue ?? Double(PageSight.screen.height)
    }

    func picture(screen: Int, area: CGRect, side: Int) async throws -> CGImage {
        try Task.checkCancellation()
        _ = try await web.callAsyncJavaScript("window.scrollTo({left: 0, top: top, behavior: 'instant'})",
                                              arguments: ["top": Double(screen) * Double(PageSight.screen.height)], in: nil, contentWorld: .defaultClient)
        let shot = WKSnapshotConfiguration(), size = PageSight.screen
        shot.rect = CGRect(x: area.minX * size.width, y: area.minY * size.height, width: area.width * size.width, height: area.height * size.height)
        shot.afterScreenUpdates = true
        let wide = CGFloat(side) * min(1, shot.rect.width / shot.rect.height)
        shot.snapshotWidth = NSNumber(value: Double(wide / room.backingScaleFactor))
        guard let image = unsafe try await web.takeSnapshot(configuration: shot).cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Sight.undrawn }
        return image
    }

    func printed(on paper: CGSize, title: String) async throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("page-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("page.pdf"), margin: CGFloat = 36
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: file])
        info.paperSize = paper
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (margin, margin, margin, margin)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        web.configuration.preferences.shouldPrintBackgrounds = true
        let work = web.printOperation(with: info)
        work.showsPrintPanel = false
        work.showsProgressPanel = false
        work.jobTitle = title
        work.view?.frame = web.bounds
        let written = await withCheckedContinuation {
            printing = $0
            unsafe work.runModal(for: room, delegate: self, didRun: #selector(ran(_:success:context:)), contextInfo: nil)
        }
        guard written else { throw Sight.undrawn }
        return try Data(contentsOf: file)
    }

    @objc private nonisolated func ran(_ work: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        Task { @MainActor in
            printing?.resume(returning: success)
            printing = nil
        }
    }

    private func settle(_ result: Result<Void, any Error>) {
        loading?.resume(with: result)
        loading = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !OfflinePage.holds(action.request.url, in: folder) else { return .allow }
        if action.targetFrame?.isMainFrame == true {
            settle(.failure(PartCallError(code: "page_left", message: "This page sends itself somewhere else, and nothing outside its own folder opens here.")))
        }
        return .cancel
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { settle(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { settle(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { settle(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        settle(.failure(PartCallError(code: "page_stopped", message: "This page stopped: its drawing process ended.")))
    }
}
#endif
