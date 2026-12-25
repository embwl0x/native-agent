import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `BrowserActions.swift` | Register maps, web search and page reading actions |

enum BrowserActions {}

extension BrowserActions {
    static let webActions: [ActionDescriptor] = {
        [
            ActionDescriptor(MapsSearchArgs.self, name: "maps_search", answers: MapPlaces.self,
                run: { context, args in
                    try await context.client.impl_maps_search(args: args)
                },
                toolClass: .read, capabilities: [.networkRead, .safeRead, .toolCall], whose: .others("maps"),
                description: """
                    Find businesses or places near an address or place name with MapKit, nearest first by straight line. Results may not include every place. Does not open Maps or change the screen.
                    """
            ),
            ActionDescriptor(MapsRouteArgs.self, name: "maps_route", answers: MapRoute.self,
                run: { context, args in
                    try await context.client.impl_maps_route(args: args)
                },
                toolClass: .read, capabilities: [.networkRead, .safeRead, .toolCall], whose: .others("maps"),
                description: """
                    Read a MapKit route between two addresses or place names, in ideal conditions, without traffic. Check the resolved endpoints. \
                    Optional fraction names a point along route distance (0.5 is \
                    halfway), reverse-geocoded to a nearby place. Automobile by default; walking is also supported. Does not open Maps or change \
                    the screen.
                    """
            ),
            ActionDescriptor(WebSearchArgs.self, name: "web_search", answers: WebFindings.self,
                run: { context, args in
                    try await context.client.dispatchWebSearch(turn: context.turn, invocation: context.invocation, args: args)
                }, toolClass: .read, whose: .others("web search"),
                description: """
                    Search via SearXNG (categories, time_range) or Chrome (one background page, text and links, then close). \
                    route names the reader. Check gaps and walls. On a Mac with neither use mac.act in its browser.
                    """
            ),
            ActionDescriptor(ReadPageArgs.self, name: "read_page", answers: WebPageRead.self,
                run: { context, args in
                    try await context.client.dispatchReadPage(turn: context.turn, invocation: context.invocation, args: args,
                        transportMetadata: context.transportMetadata)
                }, toolClass: .read,
                description: """
                    Read web text or PDF (32 MiB). \
                    \(DoorActionArguments.choices(ReadPageArgs.ways)). url is fresh. find takes words or a list. \
                    selection counts hits and omissions per question and tags shared passages in page order. full:true requests all text. \
                    Reuse HTTP source_receipt.source_id this turn without fetching. The path needs file access. \
                    Thin URLs may open in gated background Chrome, possibly signed in. Consent stays untouched. \
                    One question favors a match, then more text. Several search only HTTP. Chrome cites a separate snapshot. \
                    text_reader names the source. If Chrome supplies text, http_read holds the HTTP receipt. \
                    not_covered names gaps and next reads on. HTTP failures stay failures.
                    """
            ),
        ]
    }()
}
