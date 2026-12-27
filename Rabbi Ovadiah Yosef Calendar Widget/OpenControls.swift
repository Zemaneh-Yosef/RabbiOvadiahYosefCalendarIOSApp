//
//  OpenControls.swift
//  Rabbi Ovadiah Yosef Calendar Widget
//
//  Buttons for Control Center, the Lock Screen and the Action button, each opening a page of the app or a prayer.
//

import AppIntents
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 18.0, *)
struct OpenControls: WidgetBundle {
    var body: some Widget {
        SiddurControl()
        PrayerControl()
        LimudimControl()
        JerusalemControl()
        NetzControl()
    }
}

@available(iOSApplicationExtension 18.0, *)
private func pageControl(_ page: SiriPage, title: LocalizedStringResource, icon: String, description: LocalizedStringResource) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "open.\(page.rawValue)") {
        ControlWidgetButton(action: OpenPageControlIntent(page)) {
            Label { Text(title) } icon: { Image(systemName: icon) }
        }
    }
    .displayName(title)
    .description(description)
}

@available(iOSApplicationExtension 18.0, *)
struct SiddurControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        pageControl(.siddur, title: "Siddur", icon: "book.fill", description: "Opens the siddur.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct LimudimControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        pageControl(.limudim, title: "Limudim", icon: "text.book.closed.fill", description: "Opens the day's limudim and hillulot.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct JerusalemControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        pageControl(.jerusalem, title: "Jerusalem Direction", icon: "location.north.line.fill", description: "Opens the compass that points to Jerusalem.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct NetzControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        pageControl(.netz, title: "Netz Countdown", icon: "sunrise.fill", description: "Opens the countdown to sunrise.")
    }
}

/// The prayer is chosen when the button is added.
@available(iOSApplicationExtension 18.0, *)
struct PrayerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "open.prayer", intent: PrayerControlIntent.self) { configuration in
            ControlWidgetButton(action: OpenPrayerControlIntent(configuration.prayer)) {
                Label {
                    Text(SiriPrayer.caseDisplayRepresentations[configuration.prayer]?.title ?? "Prayer")
                } icon: {
                    Image(systemName: "book.pages.fill")
                }
            }
        }
        .displayName("Prayer")
        .description("Opens a prayer you choose in the siddur.")
        .promptsForUserConfiguration()
    }
}

@available(iOSApplicationExtension 18.0, *)
struct PrayerControlIntent: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Prayer"

    @Parameter(title: "Prayer", default: .birkatHamazon)
    var prayer: SiriPrayer
}
