import Foundation
import WidgetKit
// Blueprint: | `StatusEntry.swift` | Status snapshot and its timeline presentation state |

@available(macOS 27, *)
struct StatusEntry: TimelineEntry {
    let date: Date
    enum Content: Sendable {
        case placeholder
        case snapshot(NativeAgentWidgetSnapshot)
        case unavailable(String)
    }
    let content: Content
    var snapshot: NativeAgentWidgetSnapshot? {
        if case .snapshot(let snapshot) = content { return snapshot }
        return nil
    }
    var status: String {
        switch content {
        case .placeholder: "Agent status"
        case .snapshot(let snapshot): snapshot.status(at: date)
        case .unavailable(let cause): "Status unavailable: \(cause). Open NativeAgent to repair or republish its widget snapshot."
        }
    }
    static func read(at date: Date = .now) -> Self {
        do { return Self(date: date, content: .snapshot(try NativeAgentWidgetSnapshot.read())) }
        catch { return Self(date: date, content: .unavailable(error.localizedDescription)) }
    }
}
