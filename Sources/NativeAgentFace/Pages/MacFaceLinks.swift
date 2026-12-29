import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MacFaceLinks.swift` | Links pressed in the window, with a local presenter for cards outside a conversation |

enum MacFaceLinks {
    @MainActor static func follow(_ destination: FaceDestination) async throws {
        _ = try await ApplicationLifetime.shared.navigate(.init(destination: destination, policy: .foreground), byPerson: true)
    }

    @MainActor static func goTo(_ held: InHand) -> Bool {
        guard held.kind == .item, let place = held.page, case .page(let page, let item)? = FaceLink(place) else { return false }
        show(.init(page: page, item: item, session: nil, message: nil))
        return true
    }

    @MainActor static func show(_ destination: FaceDestination) {
        Task {
            do { try await follow(destination) }
            catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
        }
    }

    @MainActor static func open(_ own: String, _ appModel: AppModel, card: Binding<WorkDetailTarget?>) {
        Task {
            do { try await followOwn(own, appModel) { card.wrappedValue = $0 } }
            catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
        }
    }

    @MainActor static func followOwn(_ own: String, _ appModel: AppModel, card: (WorkDetailTarget) -> Void) async throws {
        if own.hasPrefix("file:") { try MacOpening.open(path: String(own.dropFirst("file:".count))) }
        else { _ = try await follow(own, appModel: appModel) { card(WorkDetailTarget(reference: $0)) } }
    }

    @MainActor static func follow(_ link: String, appModel: AppModel, activity: ((ActivitySection) -> Void)? = nil,
                                  here: (String, String?) throws -> Bool = { _, _ in false },
                                  card: (WorkOverviewReference) -> Void) async throws -> String? {
        guard let link = try appModel.takingReply(link) else { return nil }
        guard let target = FaceLink(link) else { throw PartCallError(code: "bad_link", message: "This row has no supported destination.") }
        switch target {
        case .chat(let id):
            _ = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: "chat", item: nil, session: id, message: nil), policy: .foreground), byPerson: true)
        case .message(let id, let session):
            _ = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: "chat", item: nil, session: session, message: id), policy: .foreground), byPerson: true)
        case .dream(let date):
            ApplicationLifetime.shared.request(.savedThing(.dream(date)))
        case .page(let page, let item):
            if page == "work-file", let item {
                let reply = try await appModel.client.act(.deskCommand(.init(command: "work.file", handle: item, arguments: [:])))
                guard case .string(let path) = try reply.checkedValue() else {
                    throw PartCallError(code: "output_unavailable", message: "I couldn't find this file.")
                }
                try MacOpening.open(path: path)
                return nil
            }
            if page == "desk", let made = item.flatMap(PageFaceKey.madeRef) {
                MadeHand.show(made, version: item.flatMap(PageFaceKey.madeVersion).map(String.init), appModel)
                return nil
            }
            if page == "today", let item, let section = ActivitySection(rawValue: item) {
                if let activity, section != .memoryProposals { activity(section) }
                else { ApplicationLifetime.shared.request(.activity(section)) }
                return nil
            }
            if let thread = ShellPane(page: page, item: item) {
                ApplicationLifetime.shared.request(.thread(thread))
                return nil
            }
            if try here(page, item) { return nil }
            let reply = try await ApplicationLifetime.shared.navigate(
                .init(destination: .init(page: page, item: item, session: nil, message: nil), policy: .foreground), byPerson: true)
            if case .navigation(let receipt) = reply { return receipt.destination?.page }
            return nil
        case .approval(let id):
            let session = appModel.waitingList.matter(id)?.session
            if session == nil { card(.init(kind: .approval, id: id)) }
            else if try await !standsInConversation(id, appModel) { card(.init(kind: .approval, id: id)) }
        case .card(let id):
            let matter = appModel.waitingList.matter(id)
            if let matter, matter.session == nil { card(.init(kind: .inbox, id: matter.card ?? id)) }
            else if try await !standsInConversation(id, appModel) { card(.init(kind: .inbox, id: matter?.card ?? id)) }
        case .url(let url), .letter(let url):
            try MacOpening.open(url)
        case .internetAccounts:
            guard let pane = URL(string: FaceLink.internetAccountsPane) else { return nil }
            try MacOpening.open(pane)
        }
        return nil
    }

    @MainActor private static func standsInConversation(_ id: String, _ appModel: AppModel) async throws -> Bool {
        do {
            try await appModel.client.act(.openCard(id: id)).checkedAcknowledgement()
            return true
        } catch let failure as WireFailure where failure.code == "card_conversation_unavailable" { return false }
    }
}
