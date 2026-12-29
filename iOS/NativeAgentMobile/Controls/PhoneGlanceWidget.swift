import SwiftUI
import WidgetKit
// Blueprint: | `PhoneGlanceWidget.swift` | The one widget, on the Home Screen, the Lock Screen and in StandBy: what kind of thing waits for the user, how old it is, or the agent at rest |

struct PhoneGlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PhoneGlance.widgetKind, provider: PhoneGlanceProvider()) { entry in
            PhoneGlanceView(glance: entry.glance)
                .widgetURL(entry.glance?.destination)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("What Waits for You")
        .description("A question, something I promised, or something you asked for. It never shows the words.")
        .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct PhoneGlanceEntry: TimelineEntry {
    let date: Date
    let glance: PhoneGlance?
}

struct PhoneGlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhoneGlanceEntry { PhoneGlanceEntry(date: .now, glance: PhoneGlance(kind: .rest, heardAt: .now)) }

    func getSnapshot(in context: Context, completion: @escaping (PhoneGlanceEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : PhoneGlanceEntry(date: .now, glance: PhoneGlance.kept()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhoneGlanceEntry>) -> Void) {
        completion(Timeline(entries: [PhoneGlanceEntry(date: .now, glance: PhoneGlance.kept())], policy: .never))
    }
}

private struct PhoneGlanceView: View {
    let glance: PhoneGlance?
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch family {
        case .accessoryInline: Label(title, systemImage: symbol)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol).font(.title2).widgetAccentable()
            }
            .accessibilityElement()
            .accessibilityLabel(title)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(title, systemImage: symbol).font(.headline).widgetAccentable().lineLimit(2)
                age.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(glance?.kind == .question ? AnyShapeStyle(needsYou) : AnyShapeStyle(.secondary))
                    .widgetAccentable()
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Text(title).font(.headline).minimumScaleFactor(0.8)
                age.font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var needsYou: Color {
        colorScheme == .dark ? Color(red: 0x65 / 255.0, green: 0xCC / 255.0, blue: 0xD2 / 255.0)
            : Color(red: 0, green: 0x6B / 255.0, blue: 0x73 / 255.0)
    }

    private var title: String {
        switch glance?.kind {
        case .question: "I have a question for you"
        case .promise: "Something I said I'd bring you"
        case .result: "What you asked for is ready"
        case .rest: "Nothing waits for you"
        case nil: "Open NativeAgent to get started"
        }
    }

    private var symbol: String {
        switch glance?.kind {
        case .question: "questionmark.bubble"
        case .promise: "bell"
        case .result: "tray.full"
        case .rest: "moon"
        case nil: "app"
        }
    }

    @ViewBuilder private var age: some View {
        if let glance {
            if glance.kind != .rest, let since = glance.since {
                Text("\(Text(since, style: .relative)) ago")
            } else if let heard = glance.heardAt {
                Text("Heard from your Mac \(Text(heard, style: .relative)) ago")
            } else {
                Text("Not heard from your Mac yet")
            }
        }
    }
}
