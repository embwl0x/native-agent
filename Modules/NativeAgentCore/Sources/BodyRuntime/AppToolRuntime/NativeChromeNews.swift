import Foundation
import MacNerves
import PersistenceCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `NativeChromeNews.swift` | Chrome watch lifecycle and sense news |

actor NativeChromeNews {
    static let shared = NativeChromeNews()
    private struct Watch {
        let id: UUID
        let task: Task<Void, Never>
        var version: String
        var url: String
        var view: String
        var snapshot: [String: JSONValue]
        var pendingNews: (news: SenseNews, snapshot: [String: JSONValue], version: String)?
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
            // Register at ownership, before any read can fail. The first successful capture is the new page; an unavailable agent is only status.
            await begin(tab: tab, fields: [:], chrome: chrome, context: context)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    func read(_ snapshot: JSONValue, chrome: ChromeControlRuntime, context: MacOperationContext) async {
        guard !stopped, case .object(let fields) = snapshot, case .int(let tab)? = fields["tabId"],
              case .string(let url)? = fields["url"], let host = URL(string: url)?.host else { return }
        do {
            guard let record = try await SenseDoor.selectedRecord(for: .site(host: host)), record.id == "builtin-chrome", record.status == .on,
                  let version = Self.version(snapshot) else { return }
            if watches[tab] != nil {
                // Continuations must not replace the canonical page baseline; navigation still reaches news when readback wins the race.
                if watches[tab]?.url == url, !Self.newDocument(watches[tab]?.snapshot ?? [:], fields),
                   case .object(let reading)? = fields["reading"],
                   reading["cursor"] == nil || reading["cursor"] == .null {
                    watches[tab]?.version = version
                    watches[tab]?.view = Self.view(fields)
                    watches[tab]?.snapshot = fields
                }
                return
            }
            await begin(tab: tab, fields: fields, chrome: chrome, context: context)
        } catch { await chrome.recordCaptureError(error.localizedDescription, tabID: tab) }
    }

    private func begin(tab: Int64, fields: [String: JSONValue], chrome: ChromeControlRuntime, context: MacOperationContext) async {
        guard !stopped, watches[tab] == nil, starting.insert(tab).inserted else { return }
        observeCatalog() // Register before the canonical read, including the subscription await.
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

    private static func newDocument(_ before: [String: JSONValue], _ after: [String: JSONValue]) -> Bool {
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
            // A rejected delivery remains the exact source change, even if the next source edge has moved to a different viewport.
            if let pending = watches[tab]?.pendingNews {
                guard await accept(pending.news, snapshot: pending.snapshot, version: pending.version, tab: tab, id: id) else { return }
            }
            guard let version = Self.version(snapshot) else { return }
            let moved = watches[tab]?.url != url || Self.newDocument(watches[tab]?.snapshot ?? [:], fields)
            let sameView = watches[tab]?.view == Self.view(fields)
            let changed = watches[tab]?.version != version
            let previousVersion = watches[tab]?.version ?? ""
            let previous = watches[tab]?.snapshot ?? [:]
            guard moved || (sameView && changed) else {
                watches[tab]?.version = version
                watches[tab]?.url = url
                watches[tab]?.view = Self.view(fields)
                watches[tab]?.snapshot = fields
                return
            }
            let address = SenseNativePages.chromeAddress(host: ContextSecretContentPolicy.redactedFragment(host),
                url: ContextSecretContentPolicy.redactedFragment(url))
            let summary = try Self.delta(previous, fields)
            let news = SenseNews(senseID: record.id, version: record.version, address: address,
                summary: summary, at: Date(), observationID: String(tab), changeID: previousVersion + "→" + version, watch: id.uuidString)
            _ = await accept(news, snapshot: fields, version: version, tab: tab, id: id)
        } catch { await unavailable(error.localizedDescription, tab: tab) }
    }

    private func accept(_ news: SenseNews, snapshot: [String: JSONValue], version: String, tab: Int64, id: UUID) async -> Bool {
        guard watches[tab]?.id == id else { return false }
        watches[tab]?.pendingNews = (news, snapshot, version)
        guard await SenseNewsBoard.shared.post(news) else {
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

    private static func delta(_ before: [String: JSONValue], _ after: [String: JSONValue]) throws -> String {
        func text(_ value: JSONValue?) -> String {
            if case .string(let text)? = value { return ChromePageText.safe(ContextSecretContentPolicy.redactedFragment(text)) }
            return ""
        }
        if before["url"] != after["url"] || Self.newDocument(before, after) {
            func endpoint(_ value: JSONValue?) -> String {
                let url = text(value)
                return String(url.prefix(300)) + (url.count > 300 ? "…" : "")
            }
            let sections: [String] = if case .object(let reading)? = after["reading"], case .array(let values)? = reading["sections"] {
                Array(values.compactMap { value -> String? in
                    let name = text(value); return name.isEmpty ? nil : String(name.prefix(32))
                }.prefix(3))
            } else { [] }
            return ContextSecretContentPolicy.redactedFragment("Navigation: now \(String(text(after["title"]).prefix(60)))"
                + (sections.isEmpty ? "" : "; top sections: " + sections.joined(separator: ", "))
                + (before["url"] == nil ? "; \(endpoint(after["url"]))" : "; \(endpoint(before["url"])) → \(endpoint(after["url"]))"))
        }
        func rows(_ fields: [String: JSONValue]) -> [String: [String: JSONValue]] {
            guard case .array(let nodes)? = fields["nodes"] else { return [:] }
            var result: [String: [String: JSONValue]] = [:]
            for case .object(let node) in nodes {
                guard case .string(let path)? = node["elementPath"] else { continue }
                result[path] = node.filter { ["role", "name", "text", "value", "url", "actions", "states", "select"].contains($0.key) }
            }
            return result
        }
        let old = rows(before), new = rows(after)
        let added = new.keys.filter { old[$0] == nil }.sorted()
        let removed = old.keys.filter { new[$0] == nil }.sorted()
        let changed = new.keys.filter { old[$0] != nil && old[$0] != new[$0] }.sorted()
        func label(_ row: [String: JSONValue]) -> String {
            String((text(row["role"]) + " “" + text(row["name"]) + "” " + text(row["text"]) + " " + text(row["value"])).prefix(120))
        }
        func stateChanges(_ old: [String: JSONValue], _ new: [String: JSONValue]) throws -> String {
            let before: [String: JSONValue] = if case .object(let flags)? = old["states"] { flags } else { [:] }
            let after: [String: JSONValue] = if case .object(let flags)? = new["states"] { flags } else { [:] }
            func value(_ raw: JSONValue?) throws -> String {
                guard let raw else { return "absent" }
                // Redact each string before JSON adds its own prefix/quotes.
                return try raw.mapStrings(ContextSecretContentPolicy.redactedFragment).serialize(pretty: false)
            }
            let changes = try Set(before.keys).union(after.keys).sorted().filter { before[$0] != after[$0] }.map {
                try ContextSecretContentPolicy.redactedFragment($0) + ": " + value(before[$0]) + " → " + value(after[$0])
            }
            return changes.isEmpty ? "" : "; states: " + changes.joined(separator: ", ")
        }
        var details: [String] = []
        for row in added.prefix(3).compactMap({ new[$0] }) { details.append("added " + label(row)) }
        for row in removed.prefix(max(0, 3 - details.count)).compactMap({ old[$0] }) { details.append("removed " + label(row)) }
        for key in changed.prefix(max(0, 3 - details.count)) {
            if let before = old[key], let after = new[key] {
                details.append(try "changed " + label(before) + " → " + label(after) + stateChanges(before, after))
            }
        }
        func lines(_ fields: [String: JSONValue]) -> [String] {
            guard case .object(let summary)? = fields["summary"] else { return [] }
            // Preserve real line boundaries and multiplicity. The display sanitizer folds whitespace, so it cannot be the diff input.
            guard case .string(let raw)? = summary["text"] else { return [] }
            return ContextSecretContentPolicy.redactedFragment(raw).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n",
                omittingEmptySubsequences: false).map(String.init)
        }
        let oldText = lines(before), newText = lines(after)
        let difference = newText.difference(from: oldText)
        let addedText = difference.compactMap { change -> String? in if case .insert(_, let line, _) = change { return line }; return nil }
        let removedText = difference.compactMap { change -> String? in if case .remove(_, let line, _) = change { return line }; return nil }
        if details.isEmpty {
            details += addedText.prefix(2).map { "added text: " + String(text(.string($0)).prefix(120)) }
            details += removedText.prefix(1).map { "removed text: " + String(text(.string($0)).prefix(120)) }
            if before["title"] != after["title"] { details.append("title: \(text(before["title"])) → \(text(after["title"]))") }
        }
        return ContextSecretContentPolicy.redactedFragment(
            "Page: \(added.count) added, \(removed.count) removed, \(changed.count) changed elements; text +\(addedText.count)/−\(removedText.count) lines"
            + (details.isEmpty ? "" : "; " + details.joined(separator: "; ")))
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
