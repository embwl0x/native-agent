import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `ResearchView.swift` | Shared research form and result rows over the existing search owner |

struct ResearchView: View {
    @Environment(AppModel.self) private var appModel
    @State private var submittedQuery = ""
    @State private var response: ResearchReplyFace?
    private var session: FacePageSession { appModel.pageSessions.page("research") }

    var body: some View {
        FaceView(face: page, door: door, session: session)
            .padding(NativeAgentSpacing.lg).scrollsInPlace().navigationTitle("Research").sheetFaceStyle()
    }

    private var page: PartFace {
        var sections: [PartFace.Section] = [
            .init(id: "search", rows: [], block: .init(kind: "form", key: "research-query", fields: [
                .init(id: "query", label: "Research query", kind: "line", value: .string(submittedQuery), required: true),
            ], submit: [.init(id: "search", label: "Search", role: .primary, call: .init("research.search"))])),
        ]
        if let response {
            let gaps = response.gaps + response.unresponsiveEngines
            if !gaps.isEmpty {
                sections.append(.init(id: "gaps", title: "Some search engines didn't answer me",
                    footer: "Check the search service in Settings.", rows: gaps.enumerated().map { offset, gap in .init(id: "gap/\(offset)", title: gap, tone: .attention) }))
            }
            sections.append(.init(id: "results", title: "Research results",
                footer: response.results.isEmpty ? (gaps.isEmpty ? "I found no matches for \"" + submittedQuery + "\"."
                    : "I found no usable results; the search is incomplete: " + gaps.joined(separator: "; ")) : nil,
                rows: response.results.enumerated().map { offset, result in
                .init(id: "result/\(offset)", title: result.title, detail: result.snippet, value: result.url,
                      open: link(result.url))
            }))
        } else {
            sections.append(.init(id: "not-run", style: .note, rows: [
                .init(id: "not-run", title: "I haven't looked anything up yet.",
                      detail: "Type what to look up above and I'll search with the service set in Settings.", tone: .quiet),
            ]))
        }
        return PartFace(sections: sections)
    }

    private func link(_ value: String) -> String? {
        let link = "url:" + value
        return FaceLink(link) == nil ? nil : link
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { value in
            let touched = session.takeTouched()
            do {
                guard case .url(let url)? = FaceLink(value) else {
                    throw PartCallError(code: "bad_link", message: "This result has no web address I can open.")
                }
                try MacOpening.open(url)
            } catch { session.refuse(touched, error) }
        }, waitingOn: "research results", perform: { submission in
            guard !submission.checking else {
                return .interrupted(WireFailure(code: "research_reply_unconfirmed",
                    message: "I haven't confirmed that this search finished. The results shown are from my last completed search.",
                    cause: nil, effects: .unknown))
            }
            guard submission.action == "search", submission.expectedCall.matches(PartFace.Call("research.search")),
                  let values = submission.values, case .string(let query)? = values["query"] else {
                return .interrupted(WireFailure(code: "research_form_invalid",
                    message: "The research query is missing. Open Research again.", cause: nil, effects: .none))
            }
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .interrupted(WireFailure(code: "research_query_required", message: "Enter a research query.", cause: nil,
                                                effects: .none, fields: ["query": "Enter a research query."]))
            }
            switch await appModel.search(query) {
            case .success(let result):
                response = result
                submittedQuery = query
                let count = result.results.count
                return .init(words: "I found \(count) \(count == 1 ? "result" : "results").", effects: .none, accepted: true,
                             committed: [.init(id: "query", value: .string(query))])
            case .failure(let failure):
                return .interrupted(WireFailure(code: "research_failed", message: failure.message, cause: nil, effects: .none))
            }
        })
    }
}
