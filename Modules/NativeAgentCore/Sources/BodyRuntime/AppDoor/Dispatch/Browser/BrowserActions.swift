import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `BrowserActions.swift` | Register maps, web search and page reading actions |

enum BrowserActions {}

extension BrowserActions {
    static let webActions: [ActionDescriptor] = {
        [
            ActionDescriptor(MapsSearchArgs.self, name: "maps_search",
                run: { context, args in
                    try await context.client.impl_maps_search(args: args)
                },
                toolClass: .read, capabilities: [.networkRead, .safeRead, .toolCall],
                description: """
                    Find businesses or places near an address or place name with MapKit. Returns the resolved center and matching places within the \
                    radius, sorted by straight-line distance in locale miles/km, with name, full address, phone, URL, category and coordinates when \
                    available. Results may not include every place. Does not open Maps or change the screen.
                    """
            ),
            ActionDescriptor(MapsRouteArgs.self, name: "maps_route",
                run: { context, args in
                    try await context.client.impl_maps_route(args: args)
                },
                toolClass: .read, capabilities: [.networkRead, .safeRead, .toolCall],
                description: """
                    Read a MapKit route between two addresses or place names: distance, ideal-conditions expected travel time (traffic: \
                    not_included) and every step in route order. Step distances describe each associated path segment, not the turn/exit manoeuvre \
                    itself. Returns resolved endpoints so you can check locations. Optional fraction names a point along route distance (0.5 is \
                    halfway), reverse-geocoded to a nearby place. Automobile by default; walking is also supported. Does not open Maps or change \
                    the screen.
                    """
            ),
            ActionDescriptor(WebSearchArgs.self, name: "web_search",
                run: { context, args in
                    try await context.client.dispatchWebSearch(args: args)
                }, toolClass: .read,
                description: """
                    Search the web through SearXNG: its results, or its failure with setup or repair guidance. An unconfigured SearXNG returns \
                    search unavailable. categories=news (or it, science) searches that SearXNG category. time_range=day|week|month|year asks for \
                    recent pages. Returns titles, URLs and snippets, the route and its time.
                    """
            ),
            ActionDescriptor(ReadPageArgs.self, name: "read_page",
                run: { context, args in
                    try await context.client.dispatchReadPage(turn: context.turn, invocation: context.invocation, args: args,
                        transportMetadata: context.transportMetadata)
                }, toolClass: .read,
                description: """
                    Read public http(s) text. A thin JavaScript shell is read through Chrome in another NativeAgent background tab under the normal browser \
                    gates, retaining the HTTP receipt separately and saying used_browser:true. text_reader names browser only when it has more readable \
                    content; otherwise HTTP text stays at the top with the browser result and cause attached. \
                    Chrome may use the signed-in session; consent is never \
                    accepted or dismissed. HTTP failures remain failures. In an HTTP read, find returns up to eight matching paragraphs \
                    with surroundings; without find the whole extracted text is returned (paged when large). full:true with find returns the whole \
                    text instead; in Chrome it starts at the first observed matching element (around applies to HTTP passages only). Includes requested/final \
                    URL, extraction outcome and omissions from the 1 MB response bound (32 MB for a PDF). \
                    Other binary formats are unsupported. Every successful HTTP fetch writes a limited-retention source receipt (Chrome text is cited by its snapshot ID; the file covers HTTP only): source_receipt.path and \
                    purpose explain the retained text and coverage for inspection/citation without refetching; files.read requires normal \
                    permissions. A missing receipt proves neither an empty source nor a need to refetch. DNS, refused connections and timeouts \
                    return distinct reasons.
                    """
            ),
        ]
    }()
}
