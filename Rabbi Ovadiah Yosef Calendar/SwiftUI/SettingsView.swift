//
//  SettingsView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/24/25.
//

import SwiftUI
import MessageUI

struct SettingsView: View {
    
    private static let defaults = UserDefaults.getMyUserDefaults()

    @AppStorage("zmanim_notifications", store: defaults) private var zmanimNotifications: Bool = false
    @AppStorage("omerNotifications", store: defaults) private var omerNotifications: Bool = true
    @AppStorage("birkat_halevana_notifications", store: defaults) private var birkatHalevanaNotifications: Bool = false
    @AppStorage("showSeconds", store: defaults) private var showSeconds: Bool = false
    @AppStorage("alwaysShowRT", store: defaults) private var alwaysShowRT: Bool = false
    @AppStorage("showZmanDialogs", store: defaults) private var showZmanDialogs: Bool = true
    @AppStorage("keepMainScreenOn", store: defaults) private var keepMainScreenOn: Bool = false
    @AppStorage("keepSiddurScreenOn", store: defaults) private var keepSiddurScreenOn: Bool = false
    @AppStorage("showWhenShabbatChagEnds", store: defaults) private var showWhenShabbatChagEnds: Bool = false
    @AppStorage("showRegularWhenShabbatChagEnds", store: defaults) private var showRegularWhenShabbatChagEnds: Bool = false
    @AppStorage("showRTWhenShabbatChagEnds", store: defaults) private var showRTWhenShabbatChagEnds: Bool = false
    @AppStorage("alwaysShowMishorSunrise", store: defaults) private var alwaysShowMishorSunrise: Bool = false
    @AppStorage("showShmita", store: defaults) private var showShmita: Bool = false
    @AppStorage("showShabbatMevarchim", store: defaults) private var showShabbatMevarchim: Bool = false
    @AppStorage("setElevationToLastKnownLocation", store: defaults) private var setElevationToLastKnownLocation: Bool = false
    @AppStorage("fontName", store: defaults) private var siddurFont: String = "Guttman Keren"
    @AppStorage("inIsrael", store: defaults) private var inIsrael: Bool = false
    @AppStorage("ShowElevation", store: defaults) private var showElevation: Bool = false
    @AppStorage("ShowElevatedSunrise", store: defaults) private var showElevatedSunrise: Bool = false
    @AppStorage("ShowLeapYear", store: defaults) private var showLeapYear: Bool = false
    @AppStorage("ShowDST", store: defaults) private var showDST: Bool = false
    // The weather / terrain / haze switches: same keys and defaults (on) as Android, read through ZmanimDataSwitch
    @AppStorage(ZmanimDataSwitch.useRefractionData, store: defaults) private var useRefractionData: Bool = ZmanimDataSwitch.defaultValue
    @AppStorage(ZmanimDataSwitch.useTerrainData, store: defaults) private var useTerrainData: Bool = ZmanimDataSwitch.defaultValue
    @AppStorage(ZmanimDataSwitch.useHazeTzet, store: defaults) private var useHazeTzet: Bool = ZmanimDataSwitch.defaultValue
    // The effective elevation setting; the user's own choice is kept apart from it (see ElevationSetting)
    @AppStorage(ElevationSetting.effectiveKey, store: defaults) private var useElevation: Bool = false
    @State private var hasElevationChoice = defaults.useElevationUserChoice != nil
    /// Whether the place shown has a base level (from the weather / terrain data loaded; see ElevationSetting).
    @State private var baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()

    @State private var showSecondsAlert = false
    @State private var showHaskamotAlert = false
    @State private var showMailView = false
    @State private var showCantSendAlert = false
    @Environment(\.openURL) var openURL

    var body: some View {
        List {
            Section {
                NavigationLink("Change Zemanim Settings", destination: ZmanimSettingsView())
            } header: {
                VStack {
                    Text("Zemanim Settings").textCase(nil)
                }
            }
            Section {
                Toggle(isOn: $useRefractionData) {
                    Label("Weather", systemImage: "cloud.sun")
                }
                .onChange(of: useRefractionData) { _ in
                    dataSwitchChanged()
                }
            } header: {
                Text("Weather, Terrain & Haze").textCase(nil)
            } footer: {
                Text("Compute sunrise and sunset through the actual air of the day (Open-Meteo and the ROYZmanim refraction server). Weather data by Open-Meteo.com.")
            }
            Section {
                Toggle(isOn: $useTerrainData) {
                    Label("Terrain (visible sunrise)", systemImage: "sunrise")
                }
                .onChange(of: useTerrainData) { _ in
                    dataSwitchChanged()
                }
            } footer: {
                Text("Compute the visible sunrise over the terrain around you (the ROYZmanim refraction server). Off: the sea-level sunrise.")
            }
            Section {
                Toggle(isOn: $useHazeTzet) {
                    Label("Haze for Shabbat Ends", systemImage: "sun.haze")
                }
                .onChange(of: useHazeTzet) { _ in
                    dataSwitchChanged()
                }
            } footer: {
                Text("Move the time Shabbat ends by degrees (Luach Amudei Horaah) by the haze of the evening: later on hazy evenings, earlier on clear ones, by at most 15 minutes. Haze data by Open-Meteo.com.")
            }
            Section {
                Toggle(isOn: Binding(get: { useElevation }, set: { newValue in
                    Self.defaults.setUseElevationByUser(newValue)
                    elevationSettingChanged()
                })) {
                    Label("Use Elevation", systemImage: "arrow.up.and.down")
                }
                if hasElevationChoice {
                    Button("Use the Default") {
                        Self.defaults.resetUseElevationToDefault()
                        elevationSettingChanged()
                    }
                }
            } footer: {
                Text("By default, elevation is on wherever the base level (the height of the land the horizon lies on) can be loaded; otherwise it is on in Israel and off outside it. Your own choice is always kept, even in Israel.")
                    + Text(" ")
                    + (hasElevationChoice ? Text("You chose this setting.") : Text("Now following the default."))
                    + Text(" ")
                    + (baseLevelAvailable ? Text("A base level was found for this place.") : Text("No base level was found for this place (yet)."))
            }
            .onAppear {
                baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
            }
            Section {
                NavigationLink {
                    DataSourcesView()
                } label: {
                    Label("Data Sources", systemImage: "info.circle")
                }
            }
            Section {
                Toggle("Receive daily zemanim notifications", isOn: $zmanimNotifications)
                if zmanimNotifications {
                    NavigationLink("Zemanim Notifications Settings", destination: ZmanimNotificationsSettingsView())
                        .onAppear {
                            NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                        }
                        .onDisappear {
                            NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                        }
                }
                Toggle("Receive omer notifications", isOn: $omerNotifications)
                    .onChange(of: omerNotifications) { newValue in
                        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                    }
                Toggle("Receive Birkat Halevana notifications", isOn: $birkatHalevanaNotifications)
                    .onChange(of: birkatHalevanaNotifications) { newValue in
                        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                    }
            } header: {
                VStack {
                    Text("Notifications").textCase(nil)
                }
            }
            Section {
                Toggle("Show seconds?", isOn: $showSeconds)
                    .onChange(of: showSeconds) { value in
                        if value { showSecondsAlert = true }
                    }
                Toggle("Show Rabbenu Tam everyday?", isOn: $alwaysShowRT)
                Toggle("Show zman dialogs?", isOn: $showZmanDialogs)
            } header: {
                VStack {
                    Text("Zemanim Display").textCase(nil)
                }
            }
            Section {
                Toggle("Show when Shabbat/Chag ends the day before?", isOn: $showWhenShabbatChagEnds)
                if showWhenShabbatChagEnds {
                    Toggle("Show Regular Minutes", isOn: $showRegularWhenShabbatChagEnds)
                    Toggle("Show Rabbenu Tam", isOn: $showRTWhenShabbatChagEnds)
                }
            } header: {
                VStack {
                    Text("Shabbat/Chag Settings").textCase(nil)
                }
            }
            Section {
                Toggle("Always show mishor sunrise?", isOn: $alwaysShowMishorSunrise)
                Toggle("Show year of Shemita cycle?", isOn: $showShmita)
                Toggle("Show Shabbat Mevarchim?", isOn: $showShabbatMevarchim)
                Toggle("Set elevation to last known location?", isOn: $setElevationToLastKnownLocation)
                Toggle("Keep Screen On (Main)", isOn: $keepMainScreenOn)
                Toggle("Keep Screen On (Siddur)", isOn: $keepSiddurScreenOn)
            } header: {
                VStack {
                    Text("Other Settings").textCase(nil)
                }
            }
            Section {
                Picker("Siddur Font", selection: $siddurFont) {
                    Text("Guttman Keren").tag("Guttman Keren")
                    Text("Taamey D").tag("Taamey D")
                    Text("System Default").tag("System Default")
                }
                .pickerStyle(.segmented) // or .menu or .segmented, depending on your UI style
            } header: {
                VStack {
                    Text("Siddur Font").textCase(nil)
                }
            }
            Section {
                Button("Contact Developer") { sendEmail() }
                Button("Haskamot") { showHaskamotAlert = true }
                //Button("Watch Video Guide") { openURL(URL(string: "https://youtu.be/NP1_4kMA-Vs")!) }
            } header: {
                VStack {
                    Text("Help & Support").textCase(nil)
                }
            }
            Section {
                Toggle("Are you in Israel?", isOn: $inIsrael)
                    .onChange(of: inIsrael) { newValue in
                        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
                    }
                Toggle("Show elevation?", isOn: $showElevation)
                Toggle("Add elevated sunrise zman?", isOn: $showElevatedSunrise)
                Toggle("Show if it is a leap year?", isOn: $showLeapYear)
                Toggle("Show DST?", isOn: $showDST)
            } header: {
                VStack {
                    Text("Debug").textCase(nil)
                }
            }
        }
        .navigationTitle("Settings")
        
        .alert("Choose a haskama to view", isPresented: $showHaskamotAlert) {
            Button("Rabbi Yitzchak Yosef (Hebrew)", action: { openURL(URL(string: "https://royzmanim.com/assets/haskamah-rishon-letzion.pdf")!) })
            Button("Rabbi Eliyahu Ben Chaim", action: { openURL(URL(string: "https://royzmanim.com/assets/RBH_Recommendation_Final.pdf")!) })
            Button("Rabbi Elbaz (English)", action: { openURL(URL(string: "https://royzmanim.com/assets/Haskamah.pdf")!) })
            Button("Rabbi Dahan (Hebrew)", action: { openURL(URL(string: "https://royzmanim.com/assets/%D7%94%D7%A1%D7%9B%D7%9E%D7%94.pdf")!) })
            Button("Dismiss", role: .cancel, action: {})
        } message: {
            Text("Multiple rabbanim have given their haskama/approval to this app. Choose which one you would like to view.")
        }
        .textCase(nil)
        
        .alert("Do not rely on these seconds!".localized(), isPresented: $showSecondsAlert) {
            Button("Dismiss", role: .cancel) { }
        } message: {
            Text("DO NOT RELY ON THESE SECONDS. The only zman that can be relied on to the second is the visible sunrise time based on chaitables.com. Otherwise, these zemanim are NOT accurate to the second! You should always round up or down a minute or two just in case.".localized())
        }
        .textCase(nil)
        
        .alert("Cannot Send Email".localized(), isPresented: $showCantSendAlert) {
            Button("Dismiss", role: .cancel) { }
        } message: {
            Text("Your device is not configured to send emails. Please send an email from another device to ElyahuJacobi@gmail.com")
        }
        .textCase(nil)
        
        .sheet(isPresented: $showMailView) {
            MailView(recipient: "elyahujacobi@gmail.com", cc: "neimmaor@gmail.com")
        }
    }
    
    /// After the user changes elevation here: refresh the switch, the app's copy and the notifications.
    private func elevationSettingChanged() {
        hasElevationChoice = Self.defaults.useElevationUserChoice != nil
        useElevation = Self.defaults.bool(forKey: ElevationSetting.effectiveKey)
        GlobalStruct.useElevation = useElevation
        baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
        ROYZmanim.dataSettingsChanged() // the zmanim screen makes a new calendar with the new setting
    }

    /// After the user turns weather, terrain or haze on or off: the zmanim screen loads the data now in use (or drops it) and
    /// then refreshes the list, the widgets, the notifications and the watch.
    private func dataSwitchChanged() {
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications() // the switches move the zmanim the notifications use
        ROYZmanim.dataSettingsChanged()
        baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
    }

    private func sendEmail() {
        if MFMailComposeViewController.canSendMail() {
            showMailView = true
        } else {
            showCantSendAlert = true
        }
    }
    
    private func openURL(_ urlString: String) {
        if let url = URL(string: urlString) {
            UIApplication.shared.open(url)
        }
    }
}

struct MailView: UIViewControllerRepresentable {
    @Environment(\.presentationMode) var presentation
    let recipient: String
    let cc: String

    class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        var parent: MailView

        init(_ parent: MailView) {
            self.parent = parent
        }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            controller.dismiss(animated: true) {
                self.parent.presentation.wrappedValue.dismiss()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mailComposer = MFMailComposeViewController()
        mailComposer.mailComposeDelegate = context.coordinator
        mailComposer.setSubject("Zemaneh Yosef (iOS)".localized())
        mailComposer.setToRecipients([recipient])
        mailComposer.setCcRecipients([cc])
        return mailComposer
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}
}

#Preview {
    SettingsView()
}
