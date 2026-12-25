import Accessibility
import AppKit
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `Aloud.swift` | What VoiceOver is told once, queued behind the current reading, from the place each settles: an answer or a message of the agent's when the body has filed it whole (`SessionNavigationFace.Arrival`), with its conversation's name when that one is not in view; what comes to wait on the user, as the waiting list takes it in; a notice as it is pushed. Chat goes to each announced answer in order. A direct entry waits for the body to confirm it, across arrivals and reconnection. Nothing older than this window is said, so one that takes over repeats nothing |

@MainActor
@Observable final class Aloud {
    static let answers = Aloud()
    private var waiting: [String: [String]] = [:]
    fileprivate struct Entry: Hashable {
        let session: String
        let message: String
    }

    private var reached: Set<Entry> = []
    private var pending: [Entry: UUID] = [:]
    private var reporting: Task<Void, Never>?

    func next(in session: String) -> String? { waiting[session]?.first }

    fileprivate func arrived(_ entry: Entry, saying words: @autoclosure () -> String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, !reached.contains(entry), pending[entry] == nil else { return }
        waiting[entry.session, default: []].append(entry.message)
        Self.say(words())
    }

    func entered(_ message: String, in session: String, reader: UUID, model: AppModel?) {
        let entry = Entry(session: session, message: message)
        guard !reached.contains(entry) else { return dismiss(message, in: session) }
        pending[entry] = reader
        if let model { report([entry], to: model) }
    }

    func reconcile(_ arrivals: [SessionNavigationFace.Arrival], connected: Bool, model: AppModel) {
        guard !pending.isEmpty else { return }
        let entries = connected ? Array(pending.keys) : arrivals.map { Entry(session: $0.session, message: $0.message) }
        report(entries.filter { pending[$0] != nil }, to: model)
    }

    private func report(_ entries: [Entry], to model: AppModel) {
        guard !entries.isEmpty, model.client.isConnected else { return }
        let before = reporting
        reporting = Task {
            await before?.value
            for entry in entries {
                guard let reader = pending[entry] else { continue }
                var receipt = VisibleReplyReceipt(reader: reader, session: entry.session, messages: [], visible: false)
                receipt.entered = entry.message
                do {
                    let reply = try await model.client.act(.visibleReplies(receipt))
                    if case .result(.bool(false)) = reply { continue }
                    try TranscriptFaceReply.acknowledged(reply)
                    pending[entry] = nil
                    reached.insert(entry)
                    dismiss(entry.message, in: entry.session)
                } catch { model.setFailureStatus(error, action: "mark that answer as read") }
            }
        }
    }

    func dismiss(_ message: String, in session: String) {
        waiting[session]?.removeAll { $0 == message }
    }

    func dismissRead(_ readings: [String: ReplyReading]) {
        for (session, messages) in waiting where !messages.isEmpty {
            guard let reading = readings[session] else { continue }
            for message in messages where reading.replies[message].map({ $0 != .waiting }) == true {
                dismiss(message, in: session)
            }
        }
    }

    static func say(_ words: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        var line = AttributedString(words)
        line.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(line).post()
    }
}

extension AppModel {
    func sayArrivals() {
        let came = Date()
        let arrivals = Observations { [weak self] in
            let connection = self?.client.isConnected == true ? self?.client.connectionID : nil
            let navigation = self?.face.slot(.sessionNavigation).value(as: SessionNavigationFace.self)
            return (connection, navigation)
        }
        Task { [weak self] in
            var said: Set<Aloud.Entry> = []
            var previous: UUID?
            for await (connection, navigation) in arrivals {
                guard let self else { return }
                let newest = navigation?.arrivals ?? [], readings = navigation?.readings ?? [:]
                Aloud.answers.dismissRead(readings)
                Aloud.answers.reconcile(newest, connected: connection != nil && previous != connection, model: self)
                previous = connection
                for arrival in newest.reversed() where arrival.at >= came {
                    let entry = Aloud.Entry(session: arrival.session, message: arrival.message)
                    guard said.insert(entry).inserted else { continue }
                    if let state = readings[entry.session]?.replies[entry.message], state != .waiting { continue }
                    Aloud.answers.arrived(entry, saying: words(of: arrival))
                }
            }
        }
        let lists = Observations { [weak self] in self?.waitingList }
        Task { [weak self] in
            var known: Set<String> = [], isKnown = false
            for await list in lists {
                guard self != nil, let list else { return }
                guard list.isRead else { continue }
                for matter in list.matters where !known.contains(matter.id) {
                    guard isKnown || UserDisplayFormatters.parseISOTimestamp(matter.since).map({ $0 >= came }) == true else { continue }
                    Aloud.say("Waiting on you: " + matter.title)
                }
                let ids = Set(list.matters.map(\.id))
                known = list.isWhole ? ids : known.union(ids)
                isKnown = isKnown || list.isWhole
            }
        }
        let notices = systemToasts.updates()
        Task {
            var said: [UUID: String] = [:]
            for await queue in notices {
                for notice in queue where notice.createdAt >= came && said.updateValue(notice.text, forKey: notice.id) != notice.text { Aloud.say(notice.text) }
            }
        }
    }

    private func words(of arrival: SessionNavigationFace.Arrival) -> String {
        let said = agentDisplayName + (arrival.answers ? " answered" : " wrote to you")
        guard !TranscriptTextView.shows(arrival.session), case .available(let title)? = chatTitle(arrival.session) else { return said }
        return said + " in " + title
    }
}
