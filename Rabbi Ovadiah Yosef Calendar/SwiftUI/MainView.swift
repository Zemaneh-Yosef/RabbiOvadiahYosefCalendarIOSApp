//
//  MainView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 10/7/24.
//

import SwiftUI
import CoreSpotlight
import KosherSwift

@main
struct MainView: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    if let page = AppPage(widgetURL: url) { TabRouter.shared.open(page) }
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in // a prayer found in the iPhone's search
                    if #available(iOS 17.0, *), let page = SiddurSearch.page(of: activity) { TabRouter.shared.open(page) }
                }
        }
        .onChange(of: scenePhase) { phase in
            // newer weather while the app is open (Android's refreshTick); stopped in the background
            if phase == .active { ROYZmanim.startRefreshing() } else if phase == .background { ROYZmanim.stopRefreshing() }
        }
    }
}

struct ContentView: View {
    
    @ObservedObject private var router = TabRouter.shared
    /// The first frame is only the splash, so that its tree grows from the start; the tabs are built under it (see AppLaunch).
    @State private var showsTabs = SplashView.hasPlayed
    /// The splash can fade into them.
    @State private var tabsAreThere = false
    /// The tabs show a shimmer at first instead of the zemanim, which take far longer to build.
    @State private var showsZmanim = false
    @State private var showsSplash = !SplashView.hasPlayed
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Set up (a place chosen): before that the zmanim tab shows the welcome screens and there is no day to summarize.
    @AppStorage("isSetup", store: UserDefaults.getMyUserDefaults()) private var isSetup = false
    @ObservedObject private var summary = DailySummary.shared
    
    @ViewBuilder
    private func tabContent(title: String) -> some View {
        if #available(iOS 16.0, *) {
            switch title {
            case "Limudim/Hillulot".localized():
                NavigationStack {
                    LimudimView()
                        .shrinkingNavigationTitle(title)
                }
            case "Rabbi Ovadia Yosef Calendar".localized():
                NavigationStack {
                    zmanimTab
                        .shrinkingNavigationTitle(title)
                }
            case "Siddur".localized():
                NavigationStack {
                    SiddurChooserView()
                        .shrinkingNavigationTitle(title)
                }
            default:
                EmptyView()
            }
        } else {
            switch title {
            case "Limudim/Hillulot".localized():
                NavigationView {
                    LimudimView()
                        .shrinkingNavigationTitle(title)
                }
            case "Rabbi Ovadia Yosef Calendar".localized():
                NavigationView {
                    zmanimTab
                        .shrinkingNavigationTitle(title)
                }
            case "Siddur".localized():
                NavigationView {
                    SiddurChooserView()
                        .shrinkingNavigationTitle(title)
                }
            default:
                EmptyView()
            }
        }
    }
    
    @ViewBuilder
    private var zmanimTab: some View {
        if showsZmanim || !isSetup { // not set up: straight to the welcome screens
            ZmanimView()
                .onAppear { showsZmanim = true } // stays when the setup it is showing finishes
        } else {
            ZmanimPlaceholder(isWeekly: UserDefaults.getMyUserDefaults().bool(forKey: "useWeeklyView"))
                .onAppear {
                    // onAppear comes before the frame is on screen: let it be drawn first
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { showsZmanim = true }
                }
        }
    }

    var body: some View {
        ZStack {
            if showsTabs || router.openedByShortcut { // a shortcut has no splash to wait for
                content
                    .onAppear {
                        tabsAreThere = true
                        if router.selectedTab != TabRouter.zmanim { AppLaunch.openedOnAnotherTab() }
                    }
            } else {
                Color(.systemBackground).ignoresSafeArea()
                    .onAppear {
                        // onAppear comes before the frame is on screen: let it be drawn first
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { showsTabs = true }
                    }
            }
        }
        .overlay {
            if showsSplash && !router.openedByShortcut {
                SplashView(isAppThere: tabsAreThere, isCutShort: router.zmanimAreReady) { showsSplash = false }.ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isSetup && DailySummary.isShown(horizontalSizeClass) {
            // a wide iPad: the day's summary beside every tab (the Android app's wide-screen sidebar)
            // it slides away while a full-screen view (the siddur, the netz countdown, settings, ...) is open
            HStack(spacing: 0) {
                // opened on another tab: the summary is empty until the zemanim tab has been opened
                if !summary.isCovered(tab: router.selectedTab) && (router.selectedTab == TabRouter.zmanim || !summary.weekday.isEmpty) {
                    DailySummaryView(showZmanim: { router.selectedTab = TabRouter.zmanim })
                        .frame(width: 320)
                        .transition(.move(edge: .leading))
                    Divider()
                }
                tabs
            }
            .animation(.easeInOut(duration: 0.3), value: summary.isCovered(tab: router.selectedTab))
        } else {
            tabs
        }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $router.selectedTab) {
                Tab("Limudim/Hillulot", systemImage: "text.justify", value: TabRouter.limudim) {
                    tabContent(title: "Limudim/Hillulot".localized())
                }
                .badge(hasNissanLimudYomi() ? Text(getNissanTitle()) : nil)
                
                Tab("Zemanim", systemImage: "alarm", value: TabRouter.zmanim) {
                    tabContent(title: "Rabbi Ovadia Yosef Calendar".localized())
                }
                
                Tab("Siddur", systemImage: "book", value: TabRouter.siddur) {
                    tabContent(title: "Siddur".localized())
                }
                .badge(hasSpecialPrayer() ? Text(getSpecialPrayerTitle()) : nil)
            }
        } else {
            TabView(selection: $router.selectedTab) {
                tabContent(title: "Limudim/Hillulot".localized())
                    .tabItem {
                        Label("Limudim/Hillulot", systemImage: "text.justify")
                    }
                    .tag(TabRouter.limudim)
                    .badge(hasNissanLimudYomi() ? Text(getNissanTitle()) : nil)

                tabContent(title: "Rabbi Ovadia Yosef Calendar".localized())
                    .tabItem {
                        Label("Zemanim", systemImage: "alarm")
                    }
                    .tag(TabRouter.zmanim)

                tabContent(title: "Siddur".localized())
                    .tabItem {
                        Label("Siddur", systemImage: "book")
                    }
                    .tag(TabRouter.siddur)
                    .badge(hasSpecialPrayer() ? Text(getSpecialPrayerTitle()) : nil)
            }
        }
    }
}

func hasSpecialPrayer() -> Bool {
    let jewishCalendar = JewishCalendar()
    return jewishCalendar.getYomTovIndex() == JewishCalendar.TU_BESHVAT ||
    (jewishCalendar.getUpcomingParshah() == JewishCalendar.Parshah.BESHALACH && jewishCalendar.getDayOfWeek() == 3) ||
    (jewishCalendar.isErevRoshChodesh() && jewishCalendar.getJewishMonth() == JewishCalendar.IYAR)
}

func getSpecialPrayerTitle() -> String {
    let jewishCalendar = JewishCalendar()
    if jewishCalendar.getYomTovIndex() == JewishCalendar.TU_BESHVAT {
        return "Prayer for Etrog".localized()
    }
    if jewishCalendar.getUpcomingParshah() == JewishCalendar.Parshah.BESHALACH && jewishCalendar.getDayOfWeek() == 3 {
        return "Parshat Haman".localized()
    }
    if jewishCalendar.isErevRoshChodesh() && jewishCalendar.getJewishMonth() == JewishCalendar.IYAR {
        return "Tefilat HaShelah".localized()
    }
    return ""
}

func hasNissanLimudYomi() -> Bool {
    return JewishCalendar().getJewishMonth() == JewishCalendar.NISSAN
    && !NisanLimudYomi.getNisanLimudYomiTitle(day: JewishCalendar().getJewishDayOfMonth()).isEmpty
}

func getNissanTitle() -> String {
    return NisanLimudYomi.getNisanLimudYomiTitle(day: JewishCalendar().getJewishDayOfMonth())
}

struct AutoShrinkingNavigationTitle: ViewModifier {
    let title: String
    let minimumScaleFactor: CGFloat
    
    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(minimumScaleFactor)
                }
            }
    }
}

extension View {
    @ViewBuilder
    func shrinkingNavigationTitle(_ title: String, minimumScaleFactor: CGFloat = 0.5) -> some View {
        if title.count <= 16 {// This is really specific to this app as Limudim/Hillulot is 16 characters long, but the main title is longer. You could add more or less characters depending on the title used.
            self.navigationTitle(title)
        } else {
            self.modifier(AutoShrinkingNavigationTitle(title: title, minimumScaleFactor: minimumScaleFactor))
        }
    }
}



#Preview {
    ContentView()
}
