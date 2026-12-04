//
//  NextZmanComplication.swift
//  Rabbi Ovadiah Yosef Calendar Watch Widget
//
//  The next-zman complication: the next zman and its time, moving on by itself as each one passes, from the list the watch
//  app last computed (NextZmanimSnapshot). The app refreshes it whenever it computes the zmanim (opening it, new settings
//  from the phone).
//

import WidgetKit
import SwiftUI

struct NextZmanEntry: TimelineEntry {
    let date: Date
    /// The next zmanim from `date` on (the first is the one shown); empty when the app hasn't computed any yet.
    let upcoming: [NextZmanimSnapshot.Zman]
}

struct NextZmanProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextZmanEntry {
        NextZmanEntry(date: Date(), upcoming: [.init(title: "שקיעה", time: "4:29 PM", at: Date().addingTimeInterval(3600))])
    }

    func getSnapshot(in context: Context, completion: @escaping (NextZmanEntry) -> Void) {
        let now = Date()
        let upcoming = NextZmanimSnapshot.load()?.upcoming(at: now) ?? []
        completion(context.isPreview && upcoming.isEmpty ? placeholder(in: context) : NextZmanEntry(date: now, upcoming: upcoming))
    }

    /// One entry now, then one at each zman, showing the zmanim after it. When the list runs out the complication says to
    /// open the app.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NextZmanEntry>) -> Void) {
        let now = Date()
        let upcoming = NextZmanimSnapshot.load()?.upcoming(at: now) ?? []
        var entries = [NextZmanEntry(date: now, upcoming: upcoming)]
        for (i, zman) in upcoming.enumerated() {
            entries.append(NextZmanEntry(date: zman.at, upcoming: Array(upcoming.dropFirst(i + 1))))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct NextZmanComplicationView: View {
    let entry: NextZmanEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let next = entry.upcoming.first {
            switch family {
            case .accessoryInline:
                Text("\(next.title) \(next.time)")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text(next.title)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(next.at, format: .dateTime.hour().minute())
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .widgetAccentable()
                    }
                    .padding(4)
                }
            case .accessoryCorner:
                Text(next.at, format: .dateTime.hour().minute())
                    .widgetAccentable()
                    .widgetLabel(next.title)
            default: // .accessoryRectangular
                VStack(alignment: .leading, spacing: 0) {
                    Text(next.title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .widgetAccentable()
                    Text(next.time)
                        .lineLimit(1)
                    if entry.upcoming.count > 1 {
                        Text("\(entry.upcoming[1].title) \(entry.upcoming[1].time)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            // nothing computed yet (or the list ran out): opening the app fills it
            Image(systemName: "clock")
        }
    }
}

@main
struct NextZmanComplication: Widget {
    let kind = "NextZmanComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NextZmanProvider()) { entry in
            NextZmanComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Next Zman")
        .description("The next zman and its time.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
