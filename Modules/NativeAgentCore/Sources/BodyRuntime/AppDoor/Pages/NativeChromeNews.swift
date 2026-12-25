import Foundation
import MacNerves
import PersistenceCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeChromeNews.swift` | Chrome watch lifecycle and sense news, heard by every line that changed |

actor NativeChromeNews {
    static let shared = NativeChromeNews()
    private struct Watch {
        let id: UUID
        let task: Task<Void, Never>
        var version: String
        var url: String
        var view: String
        var snapshot: [String: JSONValue]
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

    func opened(_ receipt: JSONValue, chrome: ChromeControlRuntime, context: MacOperationContext) async {
        guard !stopped, case .object(let fields) = receipt, case .int(let tab)? = fields["tabId"], watches[tab] == nil else { return }
        do {
            guard let record = try await SenseDoor.selectedRecord(for: .site(host: "*")), record.id == "builtin-chrome", record.status == .on else { return }
            await begin(tab: tab, fields: [:], chrome: chrome, context: context)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    func read(_ snapshot: JSONValue, chrome: ChromeControlRuntime, context: MacOperationContext, opensWatch: Bool) async {
        guard !stopped, case .object(let fields) = snapshot, case .int(let tab)? = fields["tabId"],
              case .string(let url)? = fields["url"], let host = URL(string: url)?.host else { return }
        do {
            guard let record = try await SenseDoor.selectedRecord(for: .site(host: host)), record.id == "builtin-chrome", record.status == .on,
                  let version = Self.version(snapshot) else { return }
            if watches[tab] != nil {
                let unread = watches[tab]?.url.isEmpty ?? false
                if ChromePageView.isWhole(fields),
                   unread || (watches[tab]?.url == url && !Self.newDocument(watches[tab]?.snapshot ?? [:], fields)) {
                    watches[tab]?.url = url
                    watches[tab]?.version = version
                    watches[tab]?.view = Self.view(fields)
                    watches[tab]?.snapshot = fields
                }
                return
            }
            guard opensWatch else { return }
            await begin(tab: tab, fields: ChromePageView.isWhole(fields) ? fields : fields.filter { ["url", "documentId"].contains($0.key) },
                chrome: chrome, context: context)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    private func begin(tab: Int64, fields: [String: JSONValue], chrome: ChromeControlRuntime, context: MacOperationContext) async {
        guard !stopped, watches[tab] == nil, starting.insert(tab).inserted else { return }
        observeCatalog()
        defer { starting.remove(tab); retireObserverIfIdle() }
        let id = UUID()
        do {
            let changes = try await chrome.pageChanges(host: "*", tabID: tab, context: context)
            let host = URL(string: fields["url"]?.nonemptyString ?? "")?.host ?? "*"
            let record = try await SenseDoor.selectedRecord(for: .site(host: host))
            guard !stopped, let record,
                  record.id == "builtin-chrome", record.status == .on, !Task.isCancelled else {
                return
            }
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
            watches[tab] = Watch(id: id, task: task, version: Self.version(.object(fields)) ?? "",
                url: fields["url"]?.nonemptyString ?? "", view: Self.view(fields), snapshot: fields, chrome: chrome, senseVersion: record
                    .version)
            NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    private static func version(_ snapshot: JSONValue) -> String? {
        guard case .object(let fields) = snapshot, case .string? = fields["snapshotId"],
              case .array? = fields["nodes"], let version = try? ChromePageText.contentVersion(fields) else { return nil }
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
            if let pending = watches[tab]?.pendingNews {
                guard await accept(pending.news, content: pending.content, snapshot: pending.snapshot, version: pending.version, tab: tab, id: id) else { return }
            }
            guard let version = Self.version(snapshot) else { return }
            let moved = watches[tab]?.url != url || Self.newDocument(watches[tab]?.snapshot ?? [:], fields)
            let sameView = watches[tab]?.view == Self.view(fields)
            let changed = watches[tab]?.version != version
            let previousVersion = watches[tab]?.version ?? ""
            let previous = watches[tab]?.snapshot ?? [:]
            let difference = try moved || (sameView && changed) ? Self.delta(previous, fields) : nil
            guard let (summary, content) = difference else {
                watches[tab]?.version = version
                watches[tab]?.url = url
                watches[tab]?.view = Self.view(fields)
                watches[tab]?.snapshot = fields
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
