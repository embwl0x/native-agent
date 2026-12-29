import Foundation
import MacNerves
import PersistenceCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeChromeNews.swift` | Chrome watch lifecycle, dispatched arrivals and exact readbacks, and news from later changes |

actor NativeChromeNews {
    static let shared = NativeChromeNews()
    private struct Watch {
        let id: UUID
        let task: Task<Void, Never>
        var version: String
        var url: String
        var view: String
        var snapshot: [String: JSONValue]
        var interest: Interest?
        var pendingNews: (news: SenseNews, content: String, snapshot: [String: JSONValue], version: String)?
        let chrome: ChromeControlRuntime
        let senseVersion: Int
    }
    private var watches: [Int64: Watch] = [:]
    private var starting: Set<Int64> = []
    private var catalogObserver: NSObjectProtocol?
    private var stopped = false

    func shutdown() async {
        stopped = true
        if let observer = catalogObserver {
            catalogObserver = nil
            NotificationCenter.default.removeObserver(observer)
        }
        while !watches.isEmpty {
            let running = Array(watches.values)
            watches.removeAll()
            for watch in running { watch.task.cancel() }
            for watch in running { await watch.task.value }
        }
    }

    func liveWatches() -> [SenseLiveWatch] {
        watches.map { tab, watch in
            SenseLiveWatch(address: "Chrome tab \(tab)" + (watch.url.isEmpty ? "" : " · " + watch.url),
                senseID: "builtin-chrome", version: watch.senseVersion,
                corner: .site(host: URL(string: watch.url)?.host ?? "*"))
        }
    }

    private func observeCatalog() {
        guard !stopped, catalogObserver == nil else { return }
        catalogObserver = NotificationCenter.default.observeSynchronously(for: AbilityStore.DidChange.self) { [weak self] in
            Task { await self?.reconcile() }
        }
    }

    private func reconcile() async {
        defer { NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange()) }
        for (tab, watch) in watches {
            let host = URL(string: watch.url)?.host ?? "*"
            let current: SenseRecord?
            do { current = try await SenseDoor.selectedRecord(for: .site(host: host)) }
            catch {
                await watch.chrome.recordCaptureError(error.localizedDescription, tabID: tab)
                continue
            }
            guard watches[tab]?.id == watch.id else { continue }
            if current?.id != "builtin-chrome" || current?.status != .on || current?.version != watch.senseVersion {
                watches.removeValue(forKey: tab)?.task.cancel()
            }
        }
        retireObserverIfIdle()
    }

    private func retireObserverIfIdle() {
        guard watches.isEmpty, starting.isEmpty, let observer = catalogObserver else { return }
        catalogObserver = nil
        NotificationCenter.default.removeObserver(observer)
    }

    private static func change(_ fields: [String: JSONValue], content: String? = nil) -> ActConsequences.Change? {
        guard case .int(let tab)? = fields["tabId"], tab >= 0, case .int(let sequence)? = fields["userSequence"], sequence >= 0,
              let document = fields["documentId"]?.nonemptyString, let url = fields["url"]?.nonemptyString else { return nil }
        return .init(content == nil ? "navigation" : "page", object: "\(tab):\(sequence):" + document, version: content ?? url)
    }

    func opened(_ receipt: JSONValue, navigating: Bool, origin: ActConsequences?, chrome: ChromeControlRuntime, context: MacOperationContext) async {
        guard !stopped, case .object(let fields) = receipt, case .int(let tab)? = fields["tabId"],
              fields["outcome"] == .string("succeeded") else { return }
        let arrival: ChromePageWatches.Receipt? = Self.change(fields).flatMap { change in
            guard let document = fields["documentId"]?.nonemptyString, let origin else { return nil }
            return (document, origin.mark(change))
        }
        if let arrival { chrome.pages.marked(tab: tab, arrival: arrival) }
        guard navigating, watches[tab] == nil else { return }
        do {
            guard let record = try await SenseDoor.selectedRecord(for: .site(host: "*")), record.id == "builtin-chrome", record.status == .on else { return }
            await begin(tab: tab, fields: [:], chrome: chrome, context: context, arrival: arrival)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    static func readBack(_ snapshot: JSONValue?, after action: [String: JSONValue], page: ChromePageMirror.Page?,
                         hold: String? = nil, turn: Turn, chrome: ChromeControlRuntime) {
        guard let origin = turn[ActConsequences.self], let snapshot, let fields = snapshot.objectValue,
              action["outcome"] == .string("succeeded"), action["verification"] == .string("verified"),
              action["consequence"] != .string("tab_opened"), let receipt = action["receipt"]?.objectValue,
              case .int(let tab)? = receipt["tabId"], fields["tabId"] == .int(tab), fields["userSequence"] == receipt["userSequence"],
              let document = fields["documentId"]?.nonemptyString, ChromePageView.isWhole(fields) else { return }
        if let hold, receipt["snapshotId"] != .string(hold) { return }
        if let arrived = action["documentId"]?.nonemptyString {
            guard document == arrived, fields["url"] == action["url"] else { return }
        } else {
            guard let page, page.tab == tab, page.document == document,
                  hold != nil || receipt["snapshotId"] == .string(page.snapshotID) else { return }
        }
        guard let version = Self.version(snapshot), let change = Self.change(fields, content: version) else { return }
        chrome.pages.marked(tab: tab, readback: (document, origin.mark(change)))
    }

    static func consequence(_ fields: [String: JSONValue], version: String? = nil, id: UUID, chrome: ChromeControlRuntime) -> Bool {
        func readback() -> ActConsequences.Change? {
            guard let content = version ?? Self.version(.object(fields)) else { return nil }
            return change(fields, content: content)
        }
        return chrome.pages.consequence(id: id, arrival: change(fields), readback: readback())
    }

    func read(_ snapshot: JSONValue, digest: String, input: [String: JSONValue], target: ChromePageMirror.Row?,
              chrome: ChromeControlRuntime, context: MacOperationContext, opensWatch: Bool) async {
        guard !stopped, case .object(let fields) = snapshot, case .int(let tab)? = fields["tabId"],
              case .string(let url)? = fields["url"], let host = URL(string: url)?.host else { return }
        do {
            guard let record = try await SenseDoor.selectedRecord(for: .site(host: host)), record.id == "builtin-chrome", record.status == .on,
                  let version = Self.version(snapshot, digest: digest) else { return }
            let interest = Interest(fields, input: input, target: target)
            if let watch = watches[tab] {
                if opensWatch { watches[tab]?.interest = interest }
                guard ChromePageView.isWhole(fields), watch.pendingNews == nil else { return }
                let moved = watch.url != url || Self.newDocument(watch.snapshot, fields)
                guard watch.chrome.pages.read(id: watch.id, snapshot: snapshot, moved: moved,
                    arrival: Self.change(fields), readback: Self.change(fields, content: version)) else { return }
                watches[tab]?.url = url
                watches[tab]?.version = version
                watches[tab]?.view = Self.view(fields)
                watches[tab]?.snapshot = fields
                return
            }
            guard opensWatch else { return }
            let whole = ChromePageView.isWhole(fields)
            await begin(tab: tab, fields: whole ? fields : fields.filter { ["url", "documentId"].contains($0.key) },
                chrome: chrome, context: context, version: whole ? version : "", interest: interest)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    private func begin(tab: Int64, fields: [String: JSONValue], chrome: ChromeControlRuntime, context: MacOperationContext,
                       version: String = "", arrival: ChromePageWatches.Receipt? = nil, interest: Interest? = nil) async {
        guard !stopped, watches[tab] == nil, starting.insert(tab).inserted else { return }
        observeCatalog()
        defer { starting.remove(tab); retireObserverIfIdle() }
        let id = UUID()
        do {
            let changes = try await chrome.pageChanges(host: "*", tabID: tab, context: context, id: id)
            let host = URL(string: fields["url"]?.nonemptyString ?? "")?.host ?? "*"
            let record = try await SenseDoor.selectedRecord(for: .site(host: host))
            guard !stopped, let record,
                  record.id == "builtin-chrome", record.status == .on, !Task.isCancelled else {
                return
            }
            if let arrival { chrome.pages.marked(tab: tab, arrival: arrival, only: id) }
            let task = Task { [weak self] in
                do {
                    for try await changed in changes {
                        guard !Task.isCancelled else { return }
                        await self?.changed(changed, tab: tab, id: id)
                    }
                } catch {
                    if !Task.isCancelled { await self?.unavailable(error.localizedDescription, tab: tab) }
                }
                await self?.ended(tab, id: id)
            }
            watches[tab] = Watch(id: id, task: task, version: version,
                url: fields["url"]?.nonemptyString ?? "", view: Self.view(fields), snapshot: fields, interest: interest, chrome: chrome, senseVersion: record
                    .version)
            NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    private static func version(_ snapshot: JSONValue, digest: String? = nil) -> String? {
        guard case .object(let fields) = snapshot, case .string? = fields["snapshotId"],
              case .array? = fields["nodes"], let version = digest ?? (try? ChromePageText.contentVersion(fields)) else { return nil }
        let document = fields["documentId"]?.nonemptyString ?? ""
        return document + ":" + version
    }

    static func newDocument(_ before: [String: JSONValue], _ after: [String: JSONValue]) -> Bool {
        after["documentId"] != nil && before["documentId"] != after["documentId"]
    }

    private static func view(_ fields: [String: JSONValue]) -> String {
        guard case .object(let reading)? = fields["reading"] else { return "" }
        var view = reading.filter { ["scope", "maxNodes", "maxTextChars", "cursor", "transportByteLimit"].contains($0.key) }
        view["url"] = fields["url"]
        return (try? JSONValue.object(view).serialize(pretty: false)) ?? ""
    }

    private func changed(_ snapshot: JSONValue, tab: Int64, id: UUID) async {
        guard watches[tab]?.id == id, case .object(let fields) = snapshot else { return }
        if case .string(let reason)? = fields["__sense_change_failure"] { await unavailable(reason, tab: tab); return }
        do {
            guard case .string(let url)? = fields["url"], let host = URL(string: url)?.host else { return }
            let selected = try await SenseDoor.selectedRecord(for: .site(host: host))
            guard watches[tab]?.id == id else { return }
            guard let record = selected, record.id == "builtin-chrome", record.status == .on,
                  record.version == watches[tab]?.senseVersion else {
                watches.removeValue(forKey: tab)?.task.cancel()
                retireObserverIfIdle()
                NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
                return
            }
            await watches[tab]?.chrome.pages.awaitReceipt(id: id)
            guard watches[tab]?.id == id, !Task.isCancelled else { return }
            if let pending = watches[tab]?.pendingNews {
                guard await accept(pending.news, content: pending.content, snapshot: pending.snapshot, version: pending.version, tab: tab, id: id) else { return }
            }
            guard let watch = watches[tab], watch.id == id, ChromePageView.isWhole(fields),
                  watch.chrome.pages.isLatest(id: id, snapshot: snapshot), let version = Self.version(snapshot) else { return }
            let previous = watch.snapshot, previousVersion = watch.version
            let moved = watch.url != url || Self.newDocument(previous, fields)
            let sameView = watch.view == Self.view(fields)
            let changed = previousVersion != version
            let own = Self.consequence(fields, version: version, id: watch.id, chrome: watch.chrome)
            let settled = Self.arrived(fields)
            let expected = watch.interest?.navigation == true && !Self.arrived(previous) && settled
            let difference = try !own && (moved || expected || changed && (sameView || watch.interest?.waiting != nil))
                ? Self.delta(previous, fields, interest: watch.interest) : nil
            if moved, watch.interest?.matches(fields) != true, settled || watch.interest?.navigation != true { watches[tab]?.interest = nil }
            if difference != nil, watch.interest?.waiting != nil || expected { watches[tab]?.interest = nil }
            guard let (summary, content) = difference else {
                if own || settled || watches[tab]?.interest == nil {
                    watches[tab]?.version = version
                    watches[tab]?.url = url
                    watches[tab]?.view = Self.view(fields)
                    watches[tab]?.snapshot = fields
                }
                watch.chrome.pages.received(id: id, snapshot: snapshot)
                return
            }
            let address = SenseNativePages.chromeAddress(host: ContextSecretContentPolicy.redactedFragment(host),
                url: ContextSecretContentPolicy.redactedFragment(url))
            let news = SenseNews(senseID: record.id, version: record.version, address: address,
                summary: summary, at: Date(), observationID: String(tab), changeID: previousVersion + "→" + version, watch: id.uuidString,
                whose: [WhoseWords.named("page", url)])
            _ = await accept(news, content: content, snapshot: fields, version: version, tab: tab, id: id)
        } catch { await unavailable(error.localizedDescription, tab: tab) }
    }

    private func accept(_ news: SenseNews, content: String, snapshot: [String: JSONValue], version: String, tab: Int64, id: UUID) async -> Bool {
        guard watches[tab]?.id == id else { return false }
        watches[tab]?.pendingNews = (news, content, snapshot, version)
        guard await SenseNewsBoard.shared.post(news, content: content) else {
            guard !Task.isCancelled else { return false }
            await unavailable("The page change was not accepted by private news storage; its delivery baseline and pending change are retained.", tab: tab)
            return false
        }
        guard watches[tab]?.id == id else { return false }
        watches[tab]?.version = version
        watches[tab]?.url = snapshot["url"]?.nonemptyString ?? ""
        watches[tab]?.view = Self.view(snapshot)
        watches[tab]?.snapshot = snapshot
        watches[tab]?.pendingNews = nil
        watches[tab]?.chrome.pages.received(id: id, snapshot: .object(snapshot))
        return true
    }

    private func unavailable(_ reason: String, tab: Int64) async {
        await watches[tab]?.chrome.recordCaptureError(reason, tabID: tab)
    }

    private func ended(_ tab: Int64, id: UUID) {
        if watches[tab]?.id == id { watches.removeValue(forKey: tab) }
        retireObserverIfIdle()
        NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
    }
}
