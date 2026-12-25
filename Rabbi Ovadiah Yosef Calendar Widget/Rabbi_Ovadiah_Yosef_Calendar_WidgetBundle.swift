//
//  Rabbi_Ovadiah_Yosef_Calendar_WidgetBundle.swift
//  Rabbi Ovadiah Yosef Calendar Widget
//
//  Created by Elyahu Jacobi on 8/27/23.
//

import WidgetKit
import SwiftUI

@main
struct Rabbi_Ovadiah_Yosef_Calendar_WidgetBundle: WidgetBundle {
    var body: some Widget {
        Rabbi_Ovadiah_Yosef_Calendar_Widget()
        UpcomingZmanim()
        DetailedZmanim()
        //UpcomingShabbatZmanim()
        ShabbatTimesWidget()
        LimudimWidget()
        OmerWidget()
        if #available(iOSApplicationExtension 18.0, *) {
            OpenControls().body
        }
        if #available(iOSApplicationExtension 16.2, *) {
            Rabbi_Ovadiah_Yosef_Calendar_WidgetLiveActivity()
        }
    }
}

/// What a tap opens (AppPage.init(widgetURL:)).
enum WidgetPage {
    static let zmanim = URL(string: "zemanehyosef://zmanim")!
    static let limudim = URL(string: "zemanehyosef://limudim")!
    static let omer = URL(string: "zemanehyosef://omer")!
}

extension View {
    func widgetBackground(backgroundView: some View) -> some View {
        if #available(iOSApplicationExtension 17.0, *) {
            return containerBackground(for: .widget) {
                backgroundView
            }
        } else {
            return background(backgroundView)
        }
    }
}

// MARK: - Lock-screen (accessory) widgets

/// The home-screen families given, plus the lock-screen ones on iOS 16 and later.
func familiesWithLockScreen(_ home: [WidgetFamily], circular: Bool = true) -> [WidgetFamily] {
    var families = home
    if #available(iOSApplicationExtension 16.0, *) {
        if circular { families.append(.accessoryCircular) }
        families += [.accessoryRectangular, .accessoryInline]
    }
    return families
}

extension WidgetFamily {
    /// A lock-screen (accessory) family.
    var isLockScreen: Bool {
        if #available(iOSApplicationExtension 16.0, *) {
            return self == .accessoryCircular || self == .accessoryRectangular || self == .accessoryInline
        }
        return false
    }
}
