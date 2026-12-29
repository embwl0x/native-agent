import Foundation
import MindCore
import NativeAgentShared
// Blueprint: | `CountsFeedProjection.swift` | `CountsFeedProjection`: off-main assembly of the waiting list, Today's newest news, what is still out, panel freshness and statuses, comparison and feed publication |

public actor CountsFeedProjection {
    private let feed: FaceFeedSource
    private var value = CountsFace()
    private var sent: CountsFace?
    private var publication: Task<Void, Never>?

    public init(feed: FaceFeedSource) { self.feed = feed }

    public func updateWaiting(_ waiting: WaitingFace) async {
        value.waiting = waiting
        await publish()
    }

    public func updateStatuses(_ statuses: CountStatusValues) async {
        value.statuses = statuses
        await publish()
    }

    func updatePresence(_ presence: PresenceFace) async {
        value.presence = presence
        await publish()
    }

    func updateNews(_ news: NewsFace?) async {
        value.news = news
        await publish()
    }

    public func updatePanels(_ panels: PanelFreshnessFace) async {
        value.panels = panels
        await publish()
    }

    private func publish() async {
        if let publication { await publication.value; return }
        guard sent != value else { return }
        let task = Task { await drain() }
        publication = task
        await task.value
    }

    private func drain() async {
        while sent != value {
            let finished = value
            sent = finished
            await feed.post(finished, at: .counts)
        }
        publication = nil
    }
}
